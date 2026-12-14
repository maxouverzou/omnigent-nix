{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.omnigent;
  defaultUser = "omnigent";
  authValidation = import ../auth-validation.nix { inherit lib; };
  yaml = pkgs.formats.yaml { };
  typedSettings = {
    execution_timeout = cfg.settings.executionTimeout;
    default_agent_name = cfg.settings.defaultAgentName;
    restrict_to_agent_names = cfg.settings.restrictToAgentNames;
    admins = cfg.settings.admins;
    allowed_domains = cfg.settings.allowedDomains;
    telemetry = cfg.settings.telemetry;
  };
  generatedSettings = lib.filterAttrs (_: value: value != null) typedSettings;
  configFile = yaml.generate "omnigent.yaml" (
    lib.recursiveUpdate generatedSettings cfg.extraSettings
  );
  ineffectiveExtraKeys = builtins.filter (key: builtins.hasAttr key cfg.extraSettings) [
    "host"
    "port"
    "base_path"
    "agents"
  ];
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
    export OMNIGENT_ACCOUNTS_INIT_ADMIN_USERNAME=${lib.escapeShellArg cfg.adminUsername}
    export OMNIGENT_AUTH_PROVIDER=accounts
    ${lib.optionalString (
      cfg.baseUrl != null
    ) "export OMNIGENT_ACCOUNTS_BASE_URL=${lib.escapeShellArg cfg.baseUrl}"}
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
    agents = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.path lib.types.str);
      default = [ ];
      description = "Agent file paths, passed as repeated --agent flags, replacing bundled agents. Must be readable within service isolation. Nix paths are suitable only for nonsecret content.";
    };
    adminPasswordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Required runtime secret for first-admin bootstrap, loaded via systemd credentials. Never resets an existing account.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address. Accounts authentication is enabled by default.";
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
      default = { };
      description = "Typed server-file settings. Null values are omitted so upstream defaults apply. All generated values are world-readable in the Nix store; never include secrets. Raw extraSettings values override these fields.";
      type = lib.types.submodule {
        options = {
          executionTimeout = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Maximum agent execution duration in seconds, written as execution_timeout. Null leaves the Omnigent default unchanged.";
          };
          defaultAgentName = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Initial agent selected by the New Chat picker, written as default_agent_name.";
          };
          restrictToAgentNames = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            description = "Agent names offered by the New Chat picker, written as restrict_to_agent_names. This curates the picker, not access permissions. An empty list leaves the picker unrestricted.";
          };
          admins = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            description = "Administrator identities written to the server file. Does not enable authentication or provision account passwords.";
          };
          allowedDomains = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            description = "Allowed identity domains for OIDC, written as allowed_domains. Authentication configuration remains separate.";
          };
          telemetry = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Server telemetry preference. False disables telemetry initialization; true does not override environment-based disable controls. Null omits the field.";
          };
        };
      };
    };
    extraSettings = lib.mkOption {
      type = yaml.type;
      default = { };
      description = "Raw upstream server-file settings recursively merged over typed settings. Scalars and lists replace generated values without warnings; explicit null values remain YAML null. Values are world-readable in the Nix store; never put secrets here. Known CLI-only keys host, port, base_path and agents are rejected; use the corresponding top-level options.";
    };
    noAuth = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Explicitly disable accounts authentication. Unsafe; opt in only for isolated development.";
    };
    adminUsername = lib.mkOption {
      type = lib.types.str;
      default = "admin";
      description = "Username used only when creating the initial administrator account.";
    };
    baseUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Public browser-facing accounts URL, independent of bind address and host serverUrl.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = ineffectiveExtraKeys == [ ];
        message = "services.omnigent.extraSettings cannot set ${lib.concatStringsSep ", " ineffectiveExtraKeys}; use services.omnigent.host, port, basePath, or agents instead.";
      }
      {
        assertion = cfg.noAuth || (cfg.adminPasswordFile != null && runtimePath cfg.adminPasswordFile);
        message = "services.omnigent requires adminPasswordFile for accounts bootstrap; it must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion = cfg.baseUrl == null || authValidation.url cfg.baseUrl;
        message = "services.omnigent.baseUrl must be an absolute HTTP(S) URL with a valid port and without credentials, query, or fragment.";
      }
      {
        assertion = cfg.noAuth || authValidation.username cfg.adminUsername;
        message = "services.omnigent.adminUsername must be a nonreserved lowercase account name of at most 64 characters.";
      }
      {
        assertion =
          !(lib.elem cfg.host [
            "0.0.0.0"
            "::"
          ])
          || cfg.noAuth
          || cfg.baseUrl != null;
        message = "services.omnigent.baseUrl is required when binding to a wildcard address.";
      }
      {
        assertion =
          runtimePath cfg.dataDir
          && builtins.match "/(var/lib|srv|opt|mnt)/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*" cfg.dataDir != null;
        message = "services.omnigent.dataDir must be a dedicated directory below /var/lib, /srv, /opt or /mnt, with simple path components (no dot components).";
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
        OMNIGENT_AUTH_PROVIDER = if cfg.noAuth then "header" else "accounts";
        OMNIGENT_LOCAL_SINGLE_USER = if cfg.noAuth then "1" else "0";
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
        ExecStart = if cfg.noAuth then command else "${launcher}";
        LoadCredential = lib.optional (
          !cfg.noAuth && cfg.adminPasswordFile != null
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
      };
    };
  };
}
