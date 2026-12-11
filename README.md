<img src="assets/icon.svg" width="64" height="64" alt="">

# omnigent-nix

Nix packaging and NixOS integration for
[Omnigent](https://github.com/omnigent-ai/omnigent).

## Status

Initial scaffold only. `flake.nix` has no inputs or outputs yet; packages and
`nixosModules` will be added next. There is no lock file until inputs are added.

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

Next: pin nixpkgs and an upstream release, inspect its build hooks and dependency
availability, then implement the package before the service module.

See upstream's [build metadata](https://github.com/omnigent-ai/omnigent/blob/main/pyproject.toml)
and [deployment guide](https://github.com/omnigent-ai/omnigent/blob/main/deploy/README.md).

Created in [T3 Code](https://t3.codes).
