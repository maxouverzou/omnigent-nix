#!/usr/bin/env python3
"""Reconcile enabled native CLI harness providers in the user's config."""

import json
import os
import pathlib
import tempfile

import yaml

HARNESS_PROVIDER = {"claude": "claude-subscription", "codex": "codex-subscription", "pi": "pi-subscription"}
MANAGED = {
    "claude-subscription": ({"kind": "subscription", "cli": "claude"}, {"anthropic"}),
    "codex-subscription": ({"kind": "subscription", "cli": "codex"}, {"openai"}),
    "pi-subscription": ({"kind": "subscription", "cli": "pi"}, {"pi"}),
}
ALIASES = {"google": "gemini"}


def atomic_write(path, content):
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix="." + path.name)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def default_scopes(name, entry):
    """Interpret provider_config's default grammar, restricted to known served families."""
    default = entry.get("default")
    # Match v0.25.0 provider_config._parse_provider: names are arbitrary, and
    # default:true claims served model families, never the explicit Pi surface.
    kind = entry.get("kind")
    if kind == "subscription":
        served = {"claude": {"anthropic"}, "codex": {"openai"}}.get(entry.get("cli"), set())
    elif kind == "cli-config":
        served = {"openai"} if entry.get("cli") == "codex" else set()
    elif kind == "databricks":
        served = {"gemini"} if entry.get("native_gemini") is True else {"anthropic", "openai"}
    else:
        served = {family for family in ("anthropic", "openai", "gemini") if isinstance(entry.get(family), dict)}
        if kind in {"gateway", "local"}:
            served.discard("gemini")
    if default is None or default is False:
        return set()
    if default is True:
        return served
    if isinstance(default, str):
        value = default.strip()
        if not value or value.lower() == "false":
            return set()
        if value.lower() == "true":
            return served
        scopes = {value}
    elif isinstance(default, list) and all(isinstance(value, str) for value in default):
        scopes = {value.strip() for value in default}
    else:
        return set()
    return scopes


def main():
    enabled = json.loads(os.environ.get("OMNIGENT_ENABLED_HARNESSES", "[]"))
    if not isinstance(enabled, list) or any(name not in HARNESS_PROVIDER for name in enabled):
        raise SystemExit("OMNIGENT_ENABLED_HARNESSES must be a list of pi, codex, claude")
    enabled = list(dict.fromkeys(HARNESS_PROVIDER[name] for name in enabled))
    config = pathlib.Path(os.environ.get("OMNIGENT_CONFIG_HOME", pathlib.Path.home() / ".omnigent")) / "config.yaml"
    state = config.parent / ".nix-managed-harness-providers.json"
    try:
        old = json.loads(state.read_text())
        if not isinstance(old, list):
            raise ValueError("state must contain a JSON list")
    except FileNotFoundError:
        old = []
    except Exception as error:
        raise SystemExit(f"Cannot read harness provider state: {error}")

    if not enabled and not old:
        return

    try:
        raw = config.read_text() if config.exists() else "{}\n"
        data = yaml.safe_load(raw)
        if data is None:
            data = {}
        if not isinstance(data, dict):
            raise ValueError("top-level YAML must be a mapping")
        providers = data.get("providers", {})
        if not isinstance(providers, dict):
            raise ValueError("providers must be a mapping")
        providers = dict(providers)

        # Remove only previously managed providers which are now disabled.
        for name in old:
            if name in MANAGED and name not in enabled:
                providers.pop(name, None)

        active_scopes = set().union(*(MANAGED[name][1] for name in enabled))
        for name, entry in list(providers.items()):
            if name in enabled and name in MANAGED:
                continue
            if not isinstance(entry, dict):
                continue
            scopes = default_scopes(name, entry)
            conflicts = {scope for scope in scopes if ALIASES.get(scope.lower(), scope.lower()) in active_scopes}
            if not conflicts:
                continue
            remaining = scopes - conflicts
            entry = dict(entry)
            if not remaining:
                entry.pop("default", None)
            elif len(remaining) == 1:
                entry["default"] = next(iter(remaining))
            else:
                entry["default"] = sorted(remaining)
            providers[name] = entry

        for name in enabled:
            definition, _scopes = MANAGED[name]
            providers[name] = dict(definition, default="pi" if name == "pi-subscription" else True)
        if providers:
            data["providers"] = providers
        else:
            data.pop("providers", None)
        rendered = yaml.safe_dump(data, sort_keys=False, allow_unicode=True)
    except Exception as error:
        raise SystemExit(f"Cannot reconcile {config}: {error}")

    if rendered != (raw if config.exists() else ""):
        config.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        atomic_write(config, rendered)
    config.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    atomic_write(state, json.dumps(enabled))


if __name__ == "__main__":
    main()
