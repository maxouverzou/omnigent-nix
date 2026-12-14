{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.omnigent-host;
  defaultUser = "omnigent-host";
  authValidation = import ../auth-validation.nix { inherit lib; };
  runtimePath = p: lib.hasPrefix "/" p && !(lib.hasPrefix builtins.storeDir p);
  service = config.systemd.services.omnigent-host;
  harnessNames = [
    "pi"
    "codex"
    "claude-code"
  ];
  enabledHarnesses = lib.filter (name: cfg.setup.harnesses.${name}.enable) harnessNames;
  harnessPackages = lib.concatMap (
    name:
    let
      harness = cfg.setup.harnesses.${name};
    in
    lib.optional harness.enable harness.package
  ) harnessNames;
  startupAuth = pkgs.writeShellApplication {
    name = "omnigent-host-authenticate";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python ${../host-auth.py} ${
        lib.escapeShellArgs [
          cfg.serverUrl
          cfg.username
        ]
      } "$CREDENTIALS_DIRECTORY/host-password"
    '';
  };
  reconcileProviders = pkgs.writeShellApplication {
    name = "omnigent-reconcile-harness-providers";
    runtimeInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
    text = ''
      export OMNIGENT_ENABLED_HARNESSES='${
        builtins.toJSON (
          lib.concatMap (
            name:
            lib.optional cfg.setup.harnesses.${name}.enable (
              {
                pi = "pi";
                codex = "codex";
                claude-code = "claude";
              }
              .${name}
            )
          ) harnessNames
        )
      }'
      exec python ${../reconcile-harness-providers.py}
    '';
  };
  interactive =
    action:
    pkgs.writeShellApplication {
      name = "omnigent-host-${action}";
      text = ''
        if (( EUID != 0 )); then
          echo 'Run this command with sudo.' >&2
          exit 1
        fi
        if (( $# != 0 )); then
          echo 'This command does not accept arguments.' >&2
          exit 1
        fi
        state=$(${pkgs.systemd}/bin/systemctl show --property=ActiveState --value omnigent-host.service)
        case "$state" in
          inactive|failed) ;;
          *)
            echo 'Stop omnigent-host.service before running this command.' >&2
            exit 1
            ;;
        esac
        exec ${pkgs.systemd}/bin/systemd-run --pty --wait --collect \
          --unit=omnigent-host-interactive --service-type=exec \
          ${lib.escapeShellArgs (
            [
              "--property=User=${cfg.user}"
              "--property=Group=${cfg.group}"
              "--property=WorkingDirectory=${cfg.home}"
              "--property=UMask=0077"
            ]
            ++ lib.mapAttrsToList (name: value: "--property=Environment=${name}=${value}") service.environment
            ++ [
              (lib.getExe cfg.package)
              action
            ]
            ++ lib.optional (action == "login") cfg.serverUrl
          )}
      '';
    };
in
{
  options.services.omnigent-host = {
    enable = lib.mkEnableOption "the Omnigent agent host";
    package = lib.mkOption {
      type = lib.types.package;
      description = "Omnigent package, supplied by the flake module.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = defaultUser;
      description = "Service account. Only the default account is created.";
    };
    group = lib.mkOption {
      type = lib.types.str;
      default = defaultUser;
      description = "Service group. Only the default group is created.";
    };
    home = lib.mkOption {
      type = lib.types.str;
      default =
        if cfg.user == defaultUser then
          "/var/lib/omnigent-host"
        else
          config.users.users.${cfg.user}.home or "/var/empty";
      description = "Existing account home, or an explicit home for an externally managed account. Custom account directories and permissions are not managed.";
    };
    serverUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:6767";
      description = "Explicit server URL. Credentials belong in runtime configuration, not this URL.";
    };
    packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional harness CLIs and tools for the host PATH.";
    };
    setup.harnesses = lib.mkOption {
      default = { };
      description = "Native-auth CLI harnesses installed for the host.";
      type = lib.types.submodule {
        options = lib.genAttrs harnessNames (
          name:
          lib.mkOption {
            default = { };
            type = lib.types.submodule {
              options = {
                enable = lib.mkEnableOption "${name} harness";
                package = lib.mkOption {
                  type = lib.types.package;
                  default =
                    {
                      pi = pkgs.pi-coding-agent;
                      codex = pkgs.codex;
                      claude-code = pkgs.claude-code;
                    }
                    .${name};
                };
              };
            };
          }
        );
      };
    };
    username = lib.mkOption {
      type = lib.types.str;
      default = "admin";
      description = "Accounts username for unattended startup login.";
    };
    passwordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime accounts password file for unattended startup login, loaded through systemd credentials.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.user != "root";
        message = "services.omnigent-host must not run as root.";
      }
      {
        assertion = runtimePath cfg.home && cfg.home != "/" && cfg.home != "/var/empty";
        message = "services.omnigent-host.home must be a usable absolute home outside the store.";
      }
      {
        assertion = authValidation.url cfg.serverUrl;
        message = "services.omnigent-host.serverUrl must be an absolute HTTP(S) URL without credentials, query, or fragment.";
      }
      {
        assertion = cfg.passwordFile == null || authValidation.username cfg.username;
        message = "services.omnigent-host.username must be a nonreserved lowercase account name of at most 64 characters.";
      }
      {
        assertion = cfg.passwordFile == null || runtimePath cfg.passwordFile;
        message = "services.omnigent-host.passwordFile must be an absolute runtime path outside the Nix store.";
      }
    ];
    environment.systemPackages = [
      cfg.package
      (interactive "setup")
      (interactive "login")
    ];
    users.groups = lib.optionalAttrs (cfg.group == defaultUser) { ${cfg.group} = { }; };
    users.users = lib.optionalAttrs (cfg.user == defaultUser) {
      ${cfg.user} = {
        isSystemUser = true;
        shell = pkgs.bashInteractive;
        group = cfg.group;
        home = cfg.home;
        createHome = true;
        homeMode = "0700";
        description = "Omnigent agent host";
      };
    };
    systemd.services.omnigent-host = {
      description = "Omnigent agent host";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      path =
        lib.optional cfg.setup.harnesses.pi.enable pkgs.nodejs
        ++ harnessPackages
        ++ [
          cfg.package
          pkgs.git
          pkgs.tmux
          pkgs.bubblewrap
        ]
        ++ cfg.packages;
      environment.HOME = cfg.home;
      environment.OMNIGENT_ENABLED_HARNESSES = "[]";
      serviceConfig = {
        ExecStartPre = [
          (lib.getExe reconcileProviders)
        ]
        ++ lib.optional (cfg.passwordFile != null) (lib.getExe startupAuth);
        LoadCredential = lib.optional (cfg.passwordFile != null) "host-password:${cfg.passwordFile}";
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = cfg.home;
        UMask = "0077";
        ExecStart = lib.escapeShellArgs [
          (lib.getExe cfg.package)
          "host"
          "--server"
          cfg.serverUrl
          "--no-open"
          "--non-interactive"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        # Agents need homes, projects, Nix store executables and bubblewrap
        # user namespaces. Isolation belongs to the upstream agent sandbox.
      };
    };
  };
}
