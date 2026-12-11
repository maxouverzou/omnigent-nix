# omnigent-nix

A Nix flake for [Omnigent](https://github.com/omnigent-ai/omnigent), with a package and a NixOS service module.
It packages Omnigent 0.25.0 with its web UI for `x86_64-linux`.

The module runs the server with local SQLite storage. It does not configure an
agent host or install external agent tools. Optional Python extras, including
PostgreSQL and cloud providers, are not included.

## Run without NixOS

The package runs directly through the flake:

```sh
nix run github:maxouverzou/omnigent-nix#omnigent -- server --no-open
```

The web UI is available at <http://127.0.0.1:6767>. Omnigent stores its state in
your home directory. The command runs in the foreground.

## NixOS configuration

The NixOS module uses the package from this flake. In your system flake,
add `inputs.omnigent.url = "github:maxouverzou/omnigent-nix"`.
Pass `inputs` through `nixosSystem.specialArgs` for these module examples.

This configuration enables the service:

```nix
{ inputs, ... }:
{
  imports = [ inputs.omnigent.nixosModules.omnigent ];

  services.omnigent.enable = true;
}
```

After you rebuild your system, the service listens on `127.0.0.1:6767`.
`nixosModules.default` is an alias for `nixosModules.omnigent`.

The service runs as `omnigent` and stores its state in `/var/lib/omnigent`.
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
| `executionTimeout` | `7200` | Limit agent execution to this many seconds. Must be positive. |
| `agents` | `[]` | Register agent files or directories at startup. |
| `settings` | `{}` | Generate the upstream YAML configuration. |
| `environmentFile` | `null` | Read environment variables from a runtime file. |
| `adminPasswordFile` | `null` | Read the initial admin password from a runtime file. |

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

Caution: Configure and test authentication before you expose the server,
including through a reverse proxy. Loopback access defaults to no-login mode,
and other local users can reach the server.

A non-loopback bind address defaults to upstream accounts mode unless environment
variables override that behavior. `openFirewall` only opens the port. It does
not change the bind address or configure authentication. The module does not configure TLS.

For accounts mode on localhost, set `OMNIGENT_AUTH_ENABLED=1` in `environmentFile`.
Treat initial sign-in URLs and service logs as sensitive.

### Secrets and the initial admin password

Caution: Do not put secrets in `settings` or generate secret files with Nix.
The Nix store is world-readable.

`environmentFile` uses systemd EnvironmentFile syntax. The file must exist at
service startup. Use an absolute string path outside the Nix store, such as
`"/run/secrets/omnigent.env"`. Keep the file root-owned with mode `0600`.
The module does not enforce permissions on external files.

`adminPasswordFile` accepts the same kind of runtime path. systemd loads the file
as a credential, so the service user does not need access to the original file.
The launcher exports the password at runtime, without command tracing or a password argument.
The password overrides `OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD` from `environmentFile`.

The password only creates the first admin account. It does not enable authentication.
Changing the file does not reset an existing password. Use the application to
change passwords after the first account exists.

Use a nonempty UTF-8 password, preferably one line with 8 to 1024 characters.
The launcher removes trailing LF bytes. It preserves spaces, CR bytes, and embedded newlines.

### sops-nix example

This example assumes that sops-nix is imported and that its decryption keys are configured.
The encrypted document contains `omnigent-admin-password` and `omnigent-environment`.
The environment secret contains `OMNIGENT_AUTH_ENABLED=1` in systemd EnvironmentFile syntax.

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
  sops.secrets.omnigent-environment = {
    sopsFile = ./secrets.yaml;
    owner = "root";
    mode = "0600";
    restartUnits = [ "omnigent.service" ];
  };

  services.omnigent = {
    enable = true;
    adminPasswordFile = config.sops.secrets.omnigent-admin-password.path;
    environmentFile = config.sops.secrets.omnigent-environment.path;
  };
}
```

The service reads both secrets at startup. A restart reloads the files but does
not reset an existing admin password. The module does not require sops-nix.

## Development

The development shell contains Git, nixfmt, and nixd. The shell supports
`x86_64-linux`, `aarch64-linux`, and `aarch64-darwin`. The package supports only `x86_64-linux`.

```sh
nix develop
nix build .#omnigent
nix flake check
```

`nix flake check` runs package smoke tests, module evaluation tests, and a NixOS
VM test. The VM test requires KVM. It tests HTTP access, password login,
permissions, and persistence after a restart. Tests do not cover real agent sessions.

`flake.nix` connects the outputs. Package definitions, modules, and tests are in
`nix/`. `nix/package.nix` uses Python 3.12 and uv2nix with the upstream lock.
The application and companion Python SDKs build from source. Dependencies use
locked wheels where available. The web UI builds separately with pnpm before
the Python build includes its files.

The package excludes optional and development conflict branches from its lock
view without changing the upstream lock. `flake.lock` pins nixpkgs and the
Python build tools.

The service uses a read-only system filesystem and blocks access to home directories.
External agent tools and host daemons need separate configuration. These restrictions
can prevent local tools and sandbox backends from working.
