#!/usr/bin/env python3
"""Bounded, non-interactive accounts login for the systemd host service."""
import fcntl
import json
import math
import os
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from contextlib import contextmanager
from pathlib import Path

REQUEST_TIMEOUT = 8
LOCK_TIMEOUT = 10
MIN_TOKEN_REMAINING = 90
RETRIES = 3


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


# Do not send credentials through ambient HTTP proxy configuration. In
# particular, host-local deployments must talk directly to the configured host.
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)


def request(url, method="GET", payload=None, token=None, form=False):
    data = None
    headers = {"Accept": "application/json"}
    if payload is not None:
        data = urllib.parse.urlencode(payload).encode() if form else json.dumps(payload).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
    if token is not None:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with OPENER.open(req, timeout=REQUEST_TIMEOUT) as response:
        return json.loads(response.read().decode("utf-8"))


def valid_base(url):
    try:
        p = urllib.parse.urlsplit(url)
        return (p.scheme in ("http", "https") and bool(p.hostname) and
                p.username is None and p.password is None and not p.query and
                not p.fragment and p.port != 0)
    except ValueError:
        return False


def endpoint(server, suffix):
    return server.rstrip("/") + "/" + suffix.lstrip("/")


def accounts_mode(server):
    manifest = request(endpoint(server, ".well-known/omnigent.json"))
    return (isinstance(manifest, dict) and isinstance(manifest.get("auth"), dict)
            and manifest["auth"].get("mode") == "accounts")


def identify(server, token, username):
    if not isinstance(token, str) or not token:
        return None
    me = request(endpoint(server, "/v1/me"), token=token)
    if (not isinstance(me, dict) or not isinstance(me.get("user_id"), str) or
            not me["user_id"] or type(me.get("is_admin")) is not bool):
        return None
    if me["user_id"].casefold() != username.casefold() or me["is_admin"] is not True:
        return None
    return me["user_id"]


def valid_expiry(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and value > 0


def lifetime(value):
    if not valid_expiry(value):
        raise ValueError("invalid token lifetime")
    return time.time() + value


@contextmanager
def token_lock(path, timeout=LOCK_TIMEOUT):
    """Use the CLI-compatible auth_tokens.lock advisory lock with a deadline."""
    lock_path = path.with_suffix(".lock")
    lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    deadline = time.monotonic() + timeout
    try:
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("token store lock deadline exhausted") from None
                time.sleep(min(0.05, remaining))
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def load_tokens(path):
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError, UnicodeError):
        return {}


def persist(path, tokens):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    fd, temp = tempfile.mkstemp(dir=path.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(tokens, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def valid_token_string(value):
    return isinstance(value, str) and bool(value.strip())


def main():
    if len(sys.argv) != 4:
        raise ValueError("expected server URL, username, and password file")
    server, username, password_file = sys.argv[1:]
    if not username.strip() or username != username.strip():
        raise ValueError("invalid configured username")
    if not valid_base(server):
        raise ValueError("invalid server URL")
    server = server.rstrip("/")
    # read_bytes avoids universal-newline conversion: preserve CR and spaces,
    # removing only the terminal LF conventionally added by secret files.
    password = Path(password_file).read_bytes().decode("utf-8").rstrip("\n")
    if not password:
        raise ValueError("empty password credential")

    path = Path(os.environ.get("OMNIGENT_DATA_DIR", str(Path.home() / ".omnigent"))) / "auth_tokens.json"
    with token_lock(path):
        tokens = load_tokens(path)
        # Keep unrelated, even non-dict, entries intact; only replace this URL.
        try:
            if not accounts_mode(server):
                raise ValueError("server is not in accounts authentication mode")
        except Exception as exc:
            raise RuntimeError("accounts authentication mode could not be verified") from exc

        entry = tokens.get(server)
        if not isinstance(entry, dict):
            entry = {}
        selected = None
        cached_token = entry.get("token")
        expires = entry.get("expires_at")
        if (valid_token_string(cached_token) and valid_expiry(expires) and
                expires - time.time() >= MIN_TOKEN_REMAINING):
            try:
                user_id = identify(server, cached_token, username)
                if user_id:
                    selected = dict(entry)
                    selected["user_id"] = user_id
            except Exception:
                pass

        refresh_token = entry.get("refresh_token")
        if selected is None and valid_token_string(refresh_token):
            try:
                refreshed = request(endpoint(server, "/oauth/token"), method="POST",
                                    payload={"grant_type": "refresh_token", "refresh_token": refresh_token}, form=True)
                if not isinstance(refreshed, dict):
                    raise ValueError("invalid refresh response")
                token = refreshed.get("access_token")
                new_refresh = refreshed.get("refresh_token", refresh_token)
                expiry = lifetime(refreshed.get("expires_in"))
                if not valid_token_string(token) or not valid_token_string(new_refresh):
                    raise ValueError("invalid refresh credentials")
                user_id = identify(server, token, username)
                if user_id:
                    selected = dict(entry)
                    selected.update(token=token, refresh_token=new_refresh, expires_at=expiry, user_id=user_id)
            except Exception:
                selected = None

        last_error = None
        for attempt in range(RETRIES) if selected is None else ():
            try:
                result = request(endpoint(server, "/auth/login"), method="POST",
                                 payload={"username": username, "password": password, "issue_refresh": True})
                if not isinstance(result, dict) or not isinstance(result.get("user"), dict):
                    raise ValueError("invalid login response")
                user = result["user"]
                user_id = user.get("id")
                token = result.get("token")
                if (not isinstance(user_id, str) or not user_id or user_id.casefold() != username.casefold()
                        or user.get("is_admin") is not True or not valid_token_string(token)):
                    raise ValueError("configured account failed identity/admin verification")
                expiry = lifetime(result.get("expires_in"))
                refresh = result.get("refresh_token")
                if refresh is not None and not valid_token_string(refresh):
                    raise ValueError("invalid refresh credential")
                verified_id = identify(server, token, username)
                if verified_id is None or verified_id.casefold() != user_id.casefold():
                    raise ValueError("configured account failed identity/admin verification")
                selected = {"token": token, "user_id": verified_id, "expires_at": expiry}
                if refresh is not None:
                    selected["refresh_token"] = refresh
                break
            except Exception as error:
                last_error = error
                if attempt + 1 < RETRIES:
                    time.sleep(2 ** attempt)
        if selected is None:
            raise RuntimeError("accounts authentication failed after bounded retries") from last_error
        tokens[server] = selected
        persist(path, tokens)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        print("Omnigent host accounts authentication failed", file=sys.stderr)
        sys.exit(1)
