{
  pkgs,
  nixpkgs,
  module,
}:
let
  lib = nixpkgs.lib;
  evaluate =
    settings:
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        module
        {
          system.stateVersion = "26.05";
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "none";
            fsType = "tmpfs";
          };
          services.omnigent =
            (lib.optionalAttrs (settings.enable or false) {
              adminPasswordFile = "/run/password";
            })
            // settings;
        }
      ];
    }).config;
  disabled = evaluate { };
  enabled = evaluate { enable = true; };
  custom = evaluate {
    enable = true;
    host = "0.0.0.0";
    port = 7777;
    openFirewall = true;
    settings = {
      executionTimeout = 123;
      defaultAgentName = "default";
      restrictToAgentNames = [ "a" ];
      admins = [ "admin@example.test" ];
      allowedDomains = [ "example.test" ];
      telemetry = false;
    };
    extraSettings.server.name = "test";
    dataDir = "/srv/omnigent-test";
    basePath = "/omni";
    agents = [
      "/etc/agents/a.yaml"
      "/etc/agents/b.yaml"
    ];
    adminPasswordFile = "/run/password";
    baseUrl = "https://omnigent.example.test";
  };
  customAccount = evaluate {
    enable = true;
    user = "existing-user";
    group = "existing-group";
  };
  customUser = evaluate {
    enable = true;
    user = "existing-user";
  };
  customGroup = evaluate {
    enable = true;
    group = "existing-group";
  };
  invalid = evaluate {
    enable = true;
    adminPasswordFile = "${pkgs.emptyDirectory}/secret.env";
  };
  svc = enabled.systemd.services.omnigent;
  serverCase = settings: evaluate ({ enable = true; } // settings);
  defaults = serverCase { };
  explicitEmpty = serverCase {
    settings = {
      admins = [ ];
      allowedDomains = [ ];
      restrictToAgentNames = [ ];
      telemetry = false;
    };
  };
  configured = serverCase {
    host = "0.0.0.0";
    baseUrl = "https://omnigent.example.test";
    port = 7777;
    basePath = "/omni";
    agents = [
      "/etc/agents/a.yaml"
      "/etc/agents/b.yaml"
    ];
    settings = {
      executionTimeout = 123;
      defaultAgentName = "default";
      restrictToAgentNames = [ ];
      admins = [ "admin@example.test" ];
      allowedDomains = [ "example.test" ];
      telemetry = false;
    };
    extraSettings = {
      execution_timeout = 456;
      restrict_to_agent_names = [ "raw" ];
      llm = {
        model = "fixture";
        nested = {
          enabled = true;
        };
      };
      branding = {
        title = "Fixture";
      };
      unknown_field = [
        1
        2
      ];
      telemetry = null;
    };
  };
  valid = settings: builtins.all (a: a.assertion) (serverCase settings).assertions;
  forceConfig =
    config:
    builtins.deepSeq config.services.omnigent.settings (
      builtins.deepSeq config.systemd.services.omnigent.serviceConfig.ExecStart true
    );
  rejected = settings: !(builtins.tryEval (forceConfig (serverCase settings))).success;
  assertionCase = key: (serverCase { extraSettings.${key} = "ineffective"; }).assertions;
in

{
  module-evaluation =
    assert !(disabled.systemd.services ? omnigent);
    assert !(builtins.all (a: a.assertion) invalid.assertions);
    assert custom.services.omnigent.extraSettings.server.name == "test";
    assert enabled.services.omnigent.settings.executionTimeout == null;
    assert enabled.services.omnigent.extraSettings == { };
    assert
      custom.services.omnigent.settings == {
        executionTimeout = 123;
        defaultAgentName = "default";
        restrictToAgentNames = [ "a" ];
        admins = [ "admin@example.test" ];
        allowedDomains = [ "example.test" ];
        telemetry = false;
      };
    assert enabled.services.omnigent.agents == [ ];
    assert enabled.services.omnigent.basePath == null;
    assert svc.serviceConfig.LoadCredential == [ "admin-password:/run/password" ];
    assert valid { };
    assert !(valid { adminPasswordFile = null; });
    assert valid {
      noAuth = true;
      adminPasswordFile = null;
    };
    assert !(valid { host = "0.0.0.0"; });
    assert !(valid { host = "::"; });
    assert valid {
      host = "::";
      baseUrl = "https://[::1]:6767";
    };
    assert valid {
      host = "0.0.0.0";
      baseUrl = "http://omnigent.local:6767";
    };
    assert builtins.all (value: !(valid { baseUrl = value; })) [
      "http://user:password@example.test"
      "http://example.test?query"
      "http://example.test#fragment"
      "http://example.test:99999"
      "http://example.test:0"
      "http://:6767"
    ];
    assert builtins.all (value: !(valid { adminUsername = value; })) [
      ""
      "local"
      "INVALID USER"
    ];
    assert svc.environment.OMNIGENT_AUTH_PROVIDER == "accounts";
    assert svc.environment.OMNIGENT_LOCAL_SINGLE_USER == "0";
    assert
      (serverCase { noAuth = true; }).systemd.services.omnigent.environment.OMNIGENT_AUTH_PROVIDER
      == "header";
    assert
      (serverCase { noAuth = true; }).systemd.services.omnigent.environment.OMNIGENT_LOCAL_SINGLE_USER
      == "1";
    assert
      (evaluate {
        enable = true;
        adminPasswordFile = "/run/password";
      }).systemd.services.omnigent.serviceConfig.LoadCredential == [ "admin-password:/run/password" ];
    assert svc.serviceConfig.User == "omnigent";
    assert svc.serviceConfig.Group == "omnigent";
    assert enabled.users.users.omnigent.group == "omnigent";
    assert enabled.users.groups ? omnigent;
    assert customAccount.systemd.services.omnigent.serviceConfig.User == "existing-user";
    assert customAccount.systemd.services.omnigent.serviceConfig.Group == "existing-group";
    assert !(customAccount.users.users ? existing-user);
    assert !(customAccount.users.users ? omnigent);
    assert !(customAccount.users.groups ? existing-group);
    assert !(customAccount.users.groups ? omnigent);
    assert !(customUser.users.users ? omnigent);
    assert customUser.users.groups ? omnigent;
    assert customGroup.users.users.omnigent.group == "existing-group";
    assert !(customGroup.users.groups ? omnigent);
    assert svc.serviceConfig.WorkingDirectory == "/var/lib/omnigent";
    assert custom.systemd.services.omnigent.environment.HOME == "/srv/omnigent-test";
    assert custom.systemd.services.omnigent.serviceConfig.ExecStart != "";
    assert builtins.all
      (
        value:
        !(builtins.all (a: a.assertion)
          (evaluate {
            enable = true;
            adminPasswordFile = value;
          }).assertions
        )
      )
      [
        "relative"
        "${pkgs.emptyDirectory}/password"
      ];
    assert builtins.all
      (
        value:
        !(builtins.all (a: a.assertion)
          (evaluate {
            enable = true;
            dataDir = value;
          }).assertions
        )
      )
      [
        "/"
        "/tmp/foo"
        "/var/lib"
        "/srv/../etc"
      ];
    assert
      !(pkgs.lib.hasInfix "--admin-password"
        (evaluate {
          enable = true;
          adminPasswordFile = "/run/password";
        }).systemd.services.omnigent.serviceConfig.ExecStart
      );
    assert svc.serviceConfig.UMask == "0077";
    assert enabled.users.users.omnigent.home == "/var/lib/omnigent";
    assert enabled.networking.firewall.allowedTCPPorts == [ ];
    assert !(svc.serviceConfig ? EnvironmentFile);
    assert svc.serviceConfig.ExecStart != "";
    assert builtins.elem 7777 custom.networking.firewall.allowedTCPPorts;
    assert custom.systemd.services.omnigent.serviceConfig.ExecStart != "";
    pkgs.runCommand "omnigent-module-evaluation" { } "touch $out";

  server-settings =
    let
      py = pkgs.python3.withPackages (p: [ p.pyyaml ]);
      check = pkgs.runCommand "omnigent-server-settings" { nativeBuildInputs = [ py ]; } ''
        python - ${
          pkgs.lib.escapeShellArgs [
            defaults.systemd.services.omnigent.serviceConfig.ExecStart
            configured.systemd.services.omnigent.serviceConfig.ExecStart
            custom.systemd.services.omnigent.serviceConfig.ExecStart
            explicitEmpty.systemd.services.omnigent.serviceConfig.ExecStart
            (builtins.toString configured.systemd.services.omnigent.serviceConfig.ExecStart)
            (builtins.toString defaults.systemd.services.omnigent.serviceConfig.ExecStart)
            (builtins.toString
              (serverCase { adminPasswordFile = "/run/password"; })
              .systemd.services.omnigent.serviceConfig.ExecStart
            )
          ]
        } <<'PY'
        import pathlib, shlex, sys, yaml
        default_launcher, overridden_launcher, typed_launcher, empty_launcher, custom_cmd, default_cmd, credential_cmd = sys.argv[1:]
        def generated_yaml(launcher):
            script = pathlib.Path(launcher).read_text()
            command = next(line.removeprefix("exec ") for line in script.splitlines() if line.startswith("exec "))
            args = shlex.split(command)
            return yaml.safe_load(pathlib.Path(args[args.index("--config") + 1]).read_text())
        defaults = generated_yaml(default_launcher)
        overridden = generated_yaml(overridden_launcher)
        typed = generated_yaml(typed_launcher)
        explicit_empty = generated_yaml(empty_launcher)
        assert defaults == {}, defaults
        assert typed == {"execution_timeout": 123, "default_agent_name": "default", "restrict_to_agent_names": ["a"], "admins": ["admin@example.test"], "allowed_domains": ["example.test"], "telemetry": False, "server": {"name": "test"}}, typed
        assert explicit_empty == {"admins": [], "allowed_domains": [], "restrict_to_agent_names": [], "telemetry": False}, explicit_empty
        assert overridden == {"execution_timeout": 456, "default_agent_name": "default", "restrict_to_agent_names": ["raw"], "admins": ["admin@example.test"], "allowed_domains": ["example.test"], "telemetry": None, "llm": {"model": "fixture", "nested": {"enabled": True}}, "branding": {"title": "Fixture"}, "unknown_field": [1, 2]}, overridden
        for cmd in (custom_cmd, default_cmd):
            script = pathlib.Path(shlex.split(cmd)[0]).read_text()
            assert "--config" in script and "--execution-timeout" not in script, script
        custom_script = pathlib.Path(shlex.split(custom_cmd)[0]).read_text()
        assert "--host 0.0.0.0" in custom_script and "--port 7777" in custom_script
        assert custom_script.count("--agent") == 2 and "--base-path /omni" in custom_script
        assert all(name not in overridden for name in ("executionTimeout", "defaultAgentName", "restrictToAgentNames", "allowedDomains"))
        script_path = shlex.split(credential_cmd)[0]
        script = pathlib.Path(script_path).read_text()
        assert "--config" in script and "--execution-timeout" not in script
        print("validated default/custom YAML, merge replacements, CLI, and credential launcher")
        PY
        touch $out
      '';
    in
    assert (rejected {
      settings.execution_timeout = 123;
    });
    assert (rejected {
      executionTimeout = 123;
    });
    assert (rejected {
      settings.executionTimeout = 0;
    });
    assert (rejected {
      settings.executionTimeout = -1;
    });
    assert (rejected {
      settings.telemetry = "false";
    });
    assert (rejected {
      settings.admins = "admin";
    });
    assert (rejected {
      settings.defaultAgentName = [ "x" ];
    });
    assert builtins.all
      (
        key:
        let
          as = assertionCase key;
        in
        !(builtins.all (a: a.assertion) as)
        && builtins.any (a: builtins.match ".*extraSettings.*cannot set.*" a.message != null) as
      )
      [
        "host"
        "port"
        "base_path"
        "agents"
      ];
    check;

  module-vm = pkgs.testers.runNixOSTest {
    name = "omnigent-server";
    nodes.noauth = { ... }: {
      imports = [ module ];
      services.omnigent = {
        enable = true;
        noAuth = true;
      };
      environment.systemPackages = [ pkgs.curl ];
      virtualisation.memorySize = 2048;
    };
    nodes.machine = { ... }: {
      imports = [ module ];
      services.omnigent = {
        enable = true;
        user = "existing-user";
        group = "existing-group";
        adminPasswordFile = "/run/omnigent-password";
        dataDir = "/srv/omnigent-state";
      };
      users.groups.existing-group = { };
      users.users.existing-user = {
        isSystemUser = true;
        group = "existing-group";
        home = "/srv/existing-user";
      };
      # Synthetic non-secret fixture, provisioned only at runtime.
      systemd.tmpfiles.rules = [
        "f /run/omnigent-password 0600 root root - synthetic-test-password"
      ];
      environment.systemPackages = [ pkgs.curl ];
      virtualisation.memorySize = 3072;
    };
    testScript = ''
      machine.start()
      machine.wait_for_unit("omnigent.service")
      machine.wait_until_succeeds("curl -fsS http://127.0.0.1:6767/ > /dev/null")
      machine.succeed("test -s /srv/omnigent-state/chat.db")
      machine.succeed("test $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:6767/v1/hosts) = 401")
      machine.succeed("test $(stat -c %a /run/omnigent-password) = 600; test $(stat -c %U /run/omnigent-password) = root")
      machine.succeed("curl -fsS -H 'Content-Type: application/json' -d '{\"username\":\"admin\",\"password\":\"synthetic-test-password\"}' http://127.0.0.1:6767/auth/login")
      machine.succeed("test $(stat -c %a /srv/omnigent-state) = 700")
      machine.succeed("test $(stat -c %U /srv/omnigent-state/chat.db) = existing-user")
      machine.succeed("test $(stat -c %G /srv/omnigent-state/chat.db) = existing-group")
      machine.succeed("test $(stat -c %U /srv/omnigent-state) = existing-user")
      machine.fail("getent passwd omnigent")
      machine.fail("getent group omnigent")
      machine.succeed("touch /srv/omnigent-state/persistence-marker")
      machine.succeed("printf '%s\\n' different-synthetic-password > /run/omnigent-password")
      machine.succeed("systemctl restart omnigent")
      machine.wait_until_succeeds("curl -fsS http://127.0.0.1:6767/ > /dev/null")
      machine.succeed("test -f /srv/omnigent-state/persistence-marker; test -s /srv/omnigent-state/chat.db")
      machine.succeed("curl -fsS -H 'Content-Type: application/json' -d '{\"username\":\"admin\",\"password\":\"synthetic-test-password\"}' http://127.0.0.1:6767/auth/login > /dev/null")
      machine.fail("journalctl -u omnigent --no-pager | grep -F synthetic-test-password")
      noauth.start()
      noauth.wait_for_unit("omnigent.service")
      noauth.wait_until_succeeds("curl -fsS http://127.0.0.1:6767/v1/hosts > /dev/null")
    '';
  };
}
