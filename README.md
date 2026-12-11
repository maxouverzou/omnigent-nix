<img src="assets/icon.svg" width="64" height="64" alt="">

# omnigent-nix

Nix packaging and NixOS integration for
[Omnigent](https://github.com/omnigent-ai/omnigent).

## Status

Packages Omnigent **0.25.0** (upstream stable release) on **x86_64 Linux**.
Nixpkgs and uv2nix tooling are pinned in `flake.lock`. No NixOS module yet.

```sh
nix build .#omnigent
nix run .#omnigent -- --help
nix run .#omnigent -- server --no-open
```

Open http://127.0.0.1:6767 for the bundled web UI. Configuration, database,
credentials and artifacts remain in the user's writable home, not the store.
Install the external agent harnesses you use separately; Git, tmux, Node.js
and pnpm may also be required by particular integrations. Optional Python
extras (cloud providers, PostgreSQL, telemetry, etc.) are not included.

The implementation in `nix/package.nix` uses Python 3.12 and uv2nix with
upstream's locked wheel dependencies, including native-wheel fixups. The main
application and companion SDKs build from the release sources. The UI builds
separately with pnpm 11 and a fixed-output dependency store, then is injected
before setuptools packages it; the application build never downloads npm deps.
Upstream's optional/dev conflict branches are excluded from the uv lock view
for this base installation; the upstream lockfile itself is unchanged.

`nix flake check` runs CLI, native import, bundled-example and UI-presence smoke
checks. A foreground server and HTTP UI response have also been tested locally.
Other package platforms and real agent/provider sessions are not verified.

## Development

Run `nix develop` for Git, nixfmt, and the nixd language server. The shell is
defined in `nix/dev-shell.nix`; `flake.nix` only wires outputs together.
The shell supports x86_64 and aarch64 Linux, plus aarch64 macOS.

```sh
nix develop
nixfmt flake.nix nix/dev-shell.nix
nix flake check
```

## Upstream notes

- The CLI/server is a Python application (Python 3.12+), built with setuptools.
  Both `omnigent` and `omni` are CLI entry points.
- The monorepo includes version-matched `omnigent-client` and `omnigent-ui-sdk`
  Python packages under `sdks/`, plus a pnpm-based web UI under `web/`.
- Source packaging needs to account for the bundled web UI, not just the Python
  application. Upstream documents Node.js 22+ and pnpm for the web build.
- Native agent terminals need tmux and, on Linux, bubblewrap. Individual agent
  CLIs and optional integrations should be considered separately.
- Server deployment supports SQLite or PostgreSQL, YAML configuration, and
  environment variables for authentication and other settings. The NixOS module
  should keep credentials out of the Nix store.

Next: implement the service module. Keep package definitions, service modules,
and checks under `nix/`.

See upstream's [build metadata](https://github.com/omnigent-ai/omnigent/blob/main/pyproject.toml)
and [deployment guide](https://github.com/omnigent-ai/omnigent/blob/main/deploy/README.md).

Created in [T3 Code](https://t3.codes).
