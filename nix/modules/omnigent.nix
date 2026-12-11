{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.omnigent;
  defaultUser = "omnigent";
  yaml = pkgs.formats.yaml { };
  configFile = yaml.generate "omnigent.yaml" cfg.settings;
  runtimePath = p: lib.hasPrefix "/" p && !(lib.hasPrefix builtins.storeDir p);
  command = lib.escapeShellArgs (
    [
      (lib.getExe cfg.package)
      "server"
      "--host"
      cfg.host
      "--port"
      (toString cfg.port)
      "--config"
      configFile
      "--no-open"
      "--execution-timeout"
      (toString cfg.executionTimeout)
    ]
    ++ lib.optionals (cfg.basePath != null) [
      "--base-path"
      cfg.basePath
    ]
    ++ lib.concatMap (agent: [
      "--agent"
      (toString agent)
    ]) cfg.agents
  );
  launcher = pkgs.writeShellScript "omnigent-start" ''
    set +x
    set -eu
    # Command substitution strips trailing LF bytes, not spaces or CR.
    OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD="$(cat "$CREDENTIALS_DIRECTORY/admin-password")"
    test -n "$OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD" || { echo 'Empty admin password credential' >&2; exit 1; }
    export OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD
    exec ${command}
  '';
in
{
  options.services.omnigent = {
    enable = lib.mkEnableOption "the Omnigent server (not a local agent host)";
    package = lib.mkOption {
      type = lib.types.package;
      description = "Omnigent package. The flake module supplies its packaged version.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = defaultUser;
      description = ''
        User under which the server runs. The default user is created
        automatically; otherwise the user must already exist when the service
        starts. The service still uses dataDir as its private home
        and state directory, not the account's normal home.
      '';
    };
    group = lib.mkOption {
      type = lib.types.str;
      default = defaultUser;
      description = ''
        Primary group under which the server runs. The default group is created
        automatically; otherwise the group must already exist when the service
        starts. Set this explicitly when using an existing user's own group.
      '';
    };
    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/omnigent";
      description = "Dedicated absolute private state/home directory, managed mode 0700. Preserved when disabled. Do not use a shared or pre-existing system directory; its ownership is managed recursively by tmpfiles.";
    };
    basePath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional public URL prefix passed as --base-path.";
    };
    executionTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 7200;
      description = "Maximum agent execution duration in seconds.";
    };
    agents = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.path lib.types.str);
      default = [ ];
      description = "Agent file paths, passed as repeated --agent flags, replacing bundled agents. Must be readable within service isolation. Nix paths are suitable only for nonsecret content.";
    };
    adminPasswordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Absolute runtime secret file outside the store. Loaded via systemd credentials; overrides the environmentFile bootstrap password. Trailing LF bytes are stripped. First-admin bootstrap only, not rotation; does not enable authentication.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address. Loopback uses upstream single-user, no-login defaults; configure authentication before proxying or exposing it.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 6767;
      description = "Server TCP port.";
    };
    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open the server TCP port. Does not change the bind address or configure authentication/TLS.";
    };
    settings = lib.mkOption {
      type = yaml.type;
      default = { };
      description = "Upstream YAML configuration. WARNING: all values are world-readable in the Nix store. Never put passwords, API keys or other secrets here; use environmentFile instead.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/secrets/omnigent.env";
      description = "Absolute runtime systemd EnvironmentFile for secrets. Provision separately, root-owned mode 0600; it is not read at evaluation or copied into the store. Do not use a Nix path literal or store path. Variables may override service environment defaults.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.adminPasswordFile == null || runtimePath cfg.adminPasswordFile;
        message = "services.omnigent.adminPasswordFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion =
          runtimePath cfg.dataDir
          && builtins.match "/(var/lib|srv|opt|mnt)/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*" cfg.dataDir != null;
        message = "services.omnigent.dataDir must be a dedicated directory below /var/lib, /srv, /opt or /mnt, with simple path components (no dot components).";
      }
      {
        assertion =
          cfg.environmentFile == null
          || (
            lib.hasPrefix "/" cfg.environmentFile && !(lib.hasPrefix builtins.storeDir cfg.environmentFile)
          );
        message = "services.omnigent.environmentFile must be an absolute runtime path outside the Nix store.";
      }
    ];
    environment.systemPackages = [ cfg.package ];
    users.groups = lib.optionalAttrs (cfg.group == defaultUser) {
      ${cfg.group} = { };
    };
    users.users = lib.optionalAttrs (cfg.user == defaultUser) {
      ${cfg.user} = {
        isSystemUser = true;
        group = cfg.group;
        home = cfg.dataDir;
        description = "Omnigent server";
      };
    };
    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0700 ${cfg.user} ${cfg.group} - -"
      "Z ${cfg.dataDir} - ${cfg.user} ${cfg.group} - -"
    ];
    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.port ];
    systemd.services.omnigent = {
      description = "Omnigent server";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      environment = {
        HOME = cfg.dataDir;
        OMNIGENT_DATA_DIR = cfg.dataDir;
        OMNIGENT_CONFIG_HOME = "${cfg.dataDir}/config";
      };
      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        ReadWritePaths = [ cfg.dataDir ];
        WorkingDirectory = cfg.dataDir;
        UMask = "0077";
        ExecStart = if cfg.adminPasswordFile == null then command else launcher;
        LoadCredential = lib.optional (
          cfg.adminPasswordFile != null
        ) "admin-password:${cfg.adminPasswordFile}";
        Restart = "on-failure";
        RestartSec = 5;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        # Not an agent-host sandbox: do not impose namespace restrictions that
        # silently preclude bubblewrap. Local host integration is separate.
      }
      // lib.optionalAttrs (cfg.environmentFile != null) {
        EnvironmentFile = cfg.environmentFile;
      };
    };
  };
}
