# omnigent-nix

A Nix flake for [Omnigent](https://github.com/omnigent-ai/omnigent), with a package and NixOS modules for the server and agent host.
It packages Omnigent 0.25.0 with its web UI for `x86_64-linux`.

The server module runs with local SQLite storage. A separate host module runs
agents and connects to a local or remote server. Optional Python extras, including
PostgreSQL and cloud providers, are not included.

## Agent bundle helpers

The flake exports `lib.mkAgent`, `lib.mkOsSandbox`, `lib.sandboxPresets`, and
`lib.egress`, independently of the NixOS modules. `mkAgent` takes `pkgs`, a
`name`, and an `executor` with a direct `harness` field. It builds a native
Omnigent directory bundle with `config.yaml` and copied assets:

```nix
let
  helpers = inputs.omnigent.lib;
  agent = helpers.mkAgent {
    inherit pkgs;
    name = "repo-helper";
    executor = { harness = "codex"; model = "your-model"; };
    sandbox = helpers.mkOsSandbox (helpers.sandboxPresets.linuxBwrap // {
      cwd = "/workspace";
      writePaths = [ "/workspace" ];
      egressRules = helpers.egress.githubApiRead;
    });
    files = {
      "AGENTS.md" = "Repository-specific instructions go here.";
      "skills/review/SKILL.md" = ./skills/review/SKILL.md;
    };
    extraConfig.tool_groups.files = true;
  };
in {
  services.omnigent.agents = [ agent ];
}
```

Register generated bundles with `services.omnigent.agents`. `mkAgent` maps
`executor.harness` to native `executor.type = "omnigent"` and
`executor.config.harness`; other executor fields pass through. Its `sandbox`
argument is the complete native `os_env` mapping, so use `mkOsSandbox` explicitly
to get the caller-process wrapper and validated sandbox policy.

`files` maps bundle-relative paths to literal text or Nix paths/derivations.
Destination components may contain ASCII letters, digits, `.`, `_`, and `-`.
Empty components, `.` and `..`, absolute paths, whitespace, and quotes are rejected.
`config.yaml` and descendants are reserved, and overlapping paths are rejected.
Assets are copied into the bundle, preserving executable bits; source symlinks
are dereferenced. Sources must resolve to regular files/directories (not special
files), and all content becomes public in the Nix store. Use only public source
assets, never secrets or runtime-only references.

`mkOsSandbox` requires an explicit backend (for example `linux_bwrap`,
`darwin_seatbelt`, or `none`). Its optional `extraConfig` is scoped to native
`os_env` fields: `{ some_env_key = ...; sandbox = { some_sandbox_key = ...; }; }`.
Generated fields cannot be replaced, including `os_env.type`, `sandbox.type`,
or helper-translated fields. Egress rules, credential proxies, SSH, and TCP
policy require an enforcing backend; a nonempty credential proxy also requires
HTTP egress rules. This helper checks common structure and security conflicts,
not every upstream credential/provider or harness-specific schema. `mkAgent`
`extraConfig` adds advanced native top-level fields; generated `name`, `executor`,
and `spec_version` are reserved. Without `sandbox`, raw `os_env` may be supplied
there. Inline text and paths/derivations are realized into the world-readable
Nix store; keep runtime secrets in runtime mechanisms.

### Helper arguments

`mkAgent` requires `pkgs`, `name`, and `executor`. Names must match
`[a-zA-Z0-9_-]+`; upstream reserves `ui`. Its optional arguments are
`sandbox`, `files` (default `{}`), and `extraConfig` (default `{}`). The model is
optional. `executor.config` carries harness-specific settings, but cannot
redefine `harness`. `extraConfig.os_env` conflicts with a supplied `sandbox`.
The helper does not select a sandbox or grant workspace writes automatically.
Existing handwritten YAML files and agent-directory paths remain supported.

`mkOsSandbox` returns an ordinary attribute set and does not require `pkgs`.
Its arguments map to upstream fields as follows:

| Helper arguments | Upstream location |
| --- | --- |
| `backend` (required) | `os_env.sandbox.type` |
| `cwd`, `fork`, `startInScratch` | `os_env.cwd`, `.fork`, `.start_in_scratch` |
| `readPaths`, `writePaths`, `writeFiles` | `os_env.sandbox.read_paths`, `.write_paths`, `.write_files` |
| `cwdAllowHidden`, `maskPaths`, `envPassthrough` | Corresponding snake-case fields under `os_env.sandbox` |
| `cwdHiddenScanMaxEntries`, `cwdHiddenScanOverflow`, `cwdHiddenScanRecursive` | Corresponding snake-case fields under `os_env.sandbox` |
| `allowNetwork`, `egressRules`, `egressAllowPrivateDestinations` | Corresponding snake-case fields under `os_env.sandbox` |
| `credentialProxy`, `gitSsh`, `tcpEgress` | Corresponding snake-case fields under `os_env.sandbox` |
| `extraConfig` | Additional native `os_env` fields, with nested sandbox extras under `sandbox` |

Only explicitly supplied policy fields are generated. Other defaults come from
Omnigent. Nested credential, SSH, TCP, and structured write-grant entries use
upstream field names, such as `{ path = "/workspace"; copy_on_write = true; }`.
The helper does not expand credential references or validate their full schemas.

### Reuse policies across agents

Presets are ordinary Nix values. `sandboxPresets.linuxBwrap` supplies
`backend = "linux_bwrap"` and `allowNetwork = false`, without filesystem grants.
`egress.githubApiRead` supplies `[ "GET api.github.com/**" ]`. It does not grant
Git cloning, POST requests, or access to arbitrary GitHub domains.

Combine rule lists explicitly with `++`. Exact duplicates are removed, but the
result grants the union of permissions. Attribute-set overrides use normal Nix
semantics. No separate profile inheritance or merge engine is involved.

For example, define a project wrapper inside the same configuration's `let`:

```nix
mkProjectAgent = { name, instructions, egressRules ? [] }:
  helpers.mkAgent {
    inherit pkgs name;
    executor.harness = "codex";
    sandbox = helpers.mkOsSandbox (helpers.sandboxPresets.linuxBwrap // {
      cwd = "/workspace";
      writePaths = [ "/workspace" ];
      inherit egressRules;
    });
    files."AGENTS.md" = instructions;
  };

reviewer = mkProjectAgent {
  name = "reviewer";
  instructions = ./reviewer.md;
  egressRules = helpers.egress.githubApiRead ++ [ "GET docs.example.com/**" ];
};
```

Use `services.omnigent.agents = [ reviewer ];` to register the generated bundle.
The execution host must provide the selected sandbox backend and harness.

### Host CLI harnesses

The host can install native-auth CLI harnesses with `services.omnigent-host.setup.harnesses`:

```nix
services.omnigent-host.setup.harnesses = {
  pi.enable = true;
  codex.enable = true;
  claude-code.enable = true;
  # Override a package when needed:
  # codex.package = pkgs.codex;
};
```

Enabled CLIs are added ahead of `services.omnigent-host.packages` in the host
PATH; Pi also adds Node.js. Before startup, the service reconciles provider
definitions in the account's mutable `$OMNIGENT_CONFIG_HOME/config.yaml`
(default `~/.omnigent/config.yaml`), preserving unrelated settings and
credentials. Existing vendor authentication is used: enabling a CLI does not
automatically log in, and `omnigent-host-login` authenticates to the Omnigent
server, not the vendor CLI. Claude Code's package is unfree in nixpkgs; enable
`nixpkgs.config.allowUnfree = true` (or an appropriate unfree predicate) to use
it. Reconciliation overwrites managed provider entries and clears competing
default assignments, retaining other provider settings and credentials.
Disabling an option removes its managed provider but does not restore previous
defaults or blacklist ambient binaries. `harness.default` is not changed.

## Run without NixOS

The package runs directly through the flake:

```sh
nix run github:maxouverzou/omnigent-nix#omnigent -- server --no-open
```

The web UI is available at <http://127.0.0.1:6767>. Omnigent stores its state in
your home directory. The command runs in the foreground.

## NixOS server

Both modules use the package from this flake. Add
`inputs.omnigent.url = "github:maxouverzou/omnigent-nix"` to your system flake.
Pass `inputs` through `nixosSystem.specialArgs` for the module examples.

This configuration enables the server without an agent host:

```nix
{ inputs, ... }:
{
  imports = [ inputs.omnigent.nixosModules.omnigent ];

  services.omnigent = {
    enable = true;
    adminPasswordFile = "/run/secrets/omnigent-admin-password";
  };
}
```

After you rebuild your system, the service listens on `127.0.0.1:6767`.
`nixosModules.default` is an alias for `nixosModules.omnigent`.

Each enabled module adds its configured Omnigent package to the system PATH.
Both `omnigent` and `omni` are available for interactive use.

The server runs as `omnigent` and stores its state in `/var/lib/omnigent`.
The directory contains the SQLite database, configuration, credentials, and artifacts.
Service logs are available through `journalctl -u omnigent`.

### Service options

All options are under `services.omnigent`:

| Option | Default | Purpose |
| --- | --- | --- |
| `enable` | `false` | Start the server at boot. |
| `package` | This flake's package | Select the Omnigent package. |
| `user` | `"omnigent"` | Set the service user. |
| `group` | `"omnigent"` | Set the service group. |
| `dataDir` | `"/var/lib/omnigent"` | Set the private state directory. |
| `host` | `"127.0.0.1"` | Set the bind address. |
| `port` | `6767` | Set the TCP port. |
| `openFirewall` | `false` | Open the TCP port in the firewall. |
| `basePath` | `null` | Set a URL prefix, such as `"/omnigent"`. |
| `agents` | `[]` | Register agent files or directories at startup. |
| `settings` | Typed settings below | Generate selected upstream YAML fields. Unset values are omitted, so Omnigent keeps its own defaults, including its 7200-second execution timeout. |
| `extraSettings` | `{}` | Add raw upstream YAML fields. Values are world-readable in the Nix store. |
| `adminPasswordFile` | `null` | Required runtime secret unless `noAuth` is enabled. |
| `adminUsername` | `"admin"` | Initial administrator username. |
| `baseUrl` | `null` | Public accounts URL; required for wildcard binds. |
| `noAuth` | `false` | Explicit unsafe no-auth opt-in. |

The typed settings use camelCase names and generate these server-file fields:

| Setting | Type | YAML field |
| --- | --- | --- |
| `settings.executionTimeout` | Positive integer seconds | `execution_timeout` |
| `settings.defaultAgentName` | String | `default_agent_name` |
| `settings.restrictToAgentNames` | List of strings | `restrict_to_agent_names` |
| `settings.admins` | List of strings | `admins` |
| `settings.allowedDomains` | List of strings | `allowed_domains` |
| `settings.telemetry` | Boolean | `telemetry` |

Each defaults to `null`, which omits the YAML key. Explicit `false` and empty
lists remain in the file. Picker restrictions are not an access-control policy,
and administrator/domain lists do not enable authentication by themselves.

For example:

```nix
services.omnigent = {
  settings = {
    executionTimeout = 3600;
    telemetry = false;
    allowedDomains = [ "example.test" ];
  };
  extraSettings = {
    branding.server_name = "Example";
    llm.model = "your-model";
  };
};
```

`extraSettings` recursively overrides generated typed fields without warnings.
Lists and scalars replace rather than concatenate. Raw values can override typed
values, including with YAML `null`, and intentionally bypass typed validation.
For example, `extraSettings.execution_timeout = 1800;` overrides
`settings.executionTimeout = 3600;` in the generated file.

Migration: accounts authentication is now the default. Configure `adminPasswordFile`, even for an existing account database. Existing accounts and passwords remain unchanged.
Remove the server and host `environmentFile` options. These options no longer exist, including for provider API keys.
For an isolated deployment without authentication, explicitly set `noAuth = true`.

This is a deliberate clean break. Move old raw `settings` fields to
`extraSettings`. Replace the old top-level `executionTimeout = 3600;` with
`settings.executionTimeout = 3600;`. The service always supplies `--config` but
no longer passes `--execution-timeout`.

The keys `host`, `port`, `base_path`, and `agents` are rejected in `extraSettings`
because this server entrypoint does not consume them from the file. Use the
top-level `host`, `port`, `basePath`, and `agents` options instead. Other upstream
sections remain available through `extraSettings`. SQLite remains the supported
storage configuration; raw storage overrides do not add database dependencies.
Do not put secrets in either settings option: the generated file is public in
the Nix store.

The module creates the default user and group. Custom users and groups must
exist before the service starts. The module does not change custom account definitions.
The service uses `dataDir` as its home and working directory, regardless of the account's home.

Agent paths become repeated `--agent` arguments. An agent replaces an existing
bundle with the same name. Agent files must be readable within the service's
filesystem restrictions. Nix paths are suitable for agent content that contains no secrets.

### Persistent storage

Caution: Use a dedicated `dataDir`. The module changes ownership recursively,
which can affect other services if you select a shared directory.

The module sets directory permissions to `0700`. Custom paths must be below
`/var/lib`, `/srv`, `/opt`, or `/mnt`. Path components can contain letters,
digits, underscores, and hyphens. The service cannot access home directories under `/home`.

Back up `dataDir` to preserve the database and credentials. Disabling the module
does not delete the directory. Changing `dataDir` does not migrate existing data.

### Network access and authentication

Accounts authentication is enabled on every bind address, including loopback. Configure `adminPasswordFile` before the first start to create the administrator without an interactive setup form.
Caution: With `noAuth = true`, anyone who can reach the server can use it. Use this mode only for isolated deployments.
`openFirewall` only opens the port. The module does not configure TLS.

Set `baseUrl` to the browser-facing HTTP(S) URL. Accounts mode requires this option for wildcard binds (`0.0.0.0` or `::`).
Otherwise, `null` uses upstream's default, `http://<host>:<port>`.
The URL controls generated authentication links and cookie security, not the host connection address.
For example, browsers can use `http://omnigent.local:6767` while the host uses `http://127.0.0.1:6767` without mDNS lookups.
HTTP sends passwords and tokens without transport encryption. Use HTTPS on networks you do not trust, and match `baseUrl` to the browser-facing scheme.

### Secrets and initial administrator

Do not put secrets in Nix expressions or the store. systemd loads `adminPasswordFile` as a credential from a runtime path outside the store.
The password file must contain a nonempty UTF-8 password. The service removes trailing LF bytes and preserves spaces and CR bytes.

The secret creates the first admin only. If any password account already exists, upstream ignores the bootstrap credentials.
Changing the secret or `adminUsername` never resets or renames an existing account.
The initial username defaults to `admin`. After a password change in the application, update the host's password secret to match.

### sops-nix example

This example assumes that sops-nix is imported and that its decryption keys are configured.
The encrypted document contains `omnigent-admin-password`.

```nix
{ config, inputs, ... }:
{
  imports = [ inputs.omnigent.nixosModules.omnigent ];

  sops.secrets.omnigent-admin-password = {
    sopsFile = ./secrets.yaml;
    owner = "root";
    mode = "0600";
    restartUnits = [ "omnigent.service" ];
  };
  services.omnigent = {
    enable = true;
    adminPasswordFile = config.sops.secrets.omnigent-admin-password.path;
  };
}
```

A restart reloads the secret but does not reset an existing password. The module does not require sops-nix.

## NixOS agent host

The host connects to a server and runs agents on this machine.
The server and host can run on the same machine or separate machines.

Caution: Server-authorized users can execute commands as the host's Unix account.
Use a dedicated account unless you intend to grant access to an existing account's projects and credentials.
Keep the host account and state separate from the server.

This configuration runs a server and host on the same machine:

```nix
{ config, inputs, ... }:
{
  imports = [
    inputs.omnigent.nixosModules.omnigent
    inputs.omnigent.nixosModules.omnigent-host
  ];

  sops.secrets.omnigent-admin-password = {
    sopsFile = ./secrets.yaml;
    owner = "root";
    mode = "0600";
    restartUnits = [ "omnigent.service" "omnigent-host.service" ];
  };
  services.omnigent = {
    enable = true;
    adminPasswordFile = config.sops.secrets.omnigent-admin-password.path;
    host = "0.0.0.0";
    baseUrl = "http://omnigent.local:6767";
  };
  services.omnigent-host = {
    enable = true;
    serverUrl = "http://127.0.0.1:6767";
    username = "admin";
    passwordFile = config.sops.secrets.omnigent-admin-password.path;
  };
}
```

The host connects to `http://127.0.0.1:6767` by default. For a remote server,
import only `nixosModules.omnigent-host` and set `services.omnigent-host.serverUrl`.
The service runs in the foreground with `--no-open` and `--non-interactive`.

### Host options

All options are under `services.omnigent-host`:

| Option | Default | Purpose |
| --- | --- | --- |
| `enable` | `false` | Start the agent host at boot. |
| `package` | This flake's package | Select the executable. |
| `user` | `"omnigent-host"` | Select a non-root account. |
| `group` | `"omnigent-host"` | Select the service group. |
| `home` | `"/var/lib/omnigent-host"` for the default user | Set the home directory. Custom users default to their account's home. |
| `serverUrl` | `"http://127.0.0.1:6767"` | Select the server explicitly. |
| `username` | `"admin"` | Accounts username for unattended login. |
| `passwordFile` | `null` | Runtime secret enabling unattended startup login. |
| `packages` | `[]` | Add tools to PATH alongside Git, tmux, and bubblewrap. |

The module creates the default user and group. Custom users and groups must
exist before the service starts. For a custom user, `home` defaults to
`users.users.<name>.home`. Set `home` explicitly for accounts managed outside NixOS.
The module leaves custom account definitions and home permissions unchanged.

Git, tmux, and bubblewrap are on the service's PATH. Add agent CLIs and project
tools through `packages`. The host permits access to the account's projects and
home directory. It also permits the user namespaces that bubblewrap requires.

The host stores identity and configuration in `$HOME/.omnigent/config.yaml` and tokens in `$HOME/.omnigent/auth_tokens.json`.
Back up this directory to preserve the host identity. Host logs are available through `journalctl -u omnigent-host`.

Configure `passwordFile` for unattended startup login as the configured administrator. systemd delivers the password as a credential, separate from the saved tokens.
Startup verifies saved credentials, attempts refresh when needed, and falls back to password login. Failed startup attempts use bounded retries and the normal systemd restart policy.
With `passwordFile = null`, login remains manual or the server must use no-auth mode.

Upstream refreshes tokens during host reconnects. Refresh grants expire after 30 days by default.
After grant expiration or a password reset, restart `omnigent-host` to trigger password login.
The host does not continuously retry password login. Its secret must match the actual account password, and the host acts with administrator privileges.

### Configure credentials

`omnigent setup` interactively configures providers and harnesses. Run setup as
the host user with the service's home and environment. The module does not run setup.
Server authentication uses a separate `omnigent login` command.

The host module installs `omnigent-host-setup` and `omnigent-host-login`.
Both commands use the configured package, user, group, home, and PATH.
The login command uses `serverUrl`. Both commands require root and refuse to run
while the host service is active. Neither command accepts arguments.

1. Stop the host:

   ```sh
   sudo systemctl stop omnigent-host
   ```

2. Configure providers and harnesses:

   ```sh
   sudo omnigent-host-setup
   ```

3. If authentication is required and `passwordFile` is unset, log in:

   ```sh
   sudo omnigent-host-login
   ```

4. Start the host:

   ```sh
   sudo systemctl start omnigent-host
   ```

The helpers leave the host stopped until you start it. Do not use
`omnigent host enable` or `--background` with the NixOS service.

## Development

The development shell contains Git, nixfmt, and nixd. The shell supports
`x86_64-linux`, `aarch64-linux`, and `aarch64-darwin`. The package supports only `x86_64-linux`.

```sh
nix develop
nix build .#omnigent
nix flake check
```

`nix flake check` runs package smoke tests, module evaluation tests, and NixOS
VM tests. The VM tests require KVM. Server tests cover HTTP access, password
login, permissions, and persistence. Host tests cover registration, identity
persistence, bubblewrap user namespaces, and tmux.
Tests do not cover live providers or complete agent sessions.

`flake.nix` connects the outputs. Package definitions, modules, and tests are in
`nix/`. `nix/package.nix` uses Python 3.12 and uv2nix with the upstream lock.
The application and companion Python SDKs build from source. Dependencies use
locked wheels where available. The web UI builds separately with pnpm before
the Python build includes its files.

The package excludes optional and development conflict branches from its lock
view without changing the upstream lock. `flake.lock` pins nixpkgs and the
Python build tools.
