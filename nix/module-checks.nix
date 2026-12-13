{
  pkgs,
  nixpkgs,
  module,
}:
let
  evaluate =
    settings:
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        module
        {
          system.stateVersion = "26.05";
          services.omnigent = settings;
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
    environmentFile = "/run/secrets/nonexistent-omnigent.env";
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
    environmentFile = "${pkgs.emptyDirectory}/secret.env";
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
  yamlPath =
    config:
    let
      command = config.systemd.services.omnigent.serviceConfig.ExecStart;
      path = builtins.elemAt (builtins.match ".*--config ([^ ]+).*" command) 0;
    in
    # Regex captures lose derivation context; retain the generated file dependency.
    builtins.appendContext path (builtins.getContext command);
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
    assert svc.serviceConfig.LoadCredential == [ ];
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
    assert
      !(pkgs.lib.hasInfix "--execution-timeout" custom.systemd.services.omnigent.serviceConfig.ExecStart);
    assert pkgs.lib.hasInfix "--config" custom.systemd.services.omnigent.serviceConfig.ExecStart;
    assert pkgs.lib.hasInfix "--base-path /omni"
      custom.systemd.services.omnigent.serviceConfig.ExecStart;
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
    assert pkgs.lib.hasInfix "--no-open" svc.serviceConfig.ExecStart;
    assert !(pkgs.lib.hasInfix "--background" svc.serviceConfig.ExecStart);
    assert pkgs.lib.hasInfix "127.0.0.1" svc.serviceConfig.ExecStart;
    assert pkgs.lib.hasInfix "6767" svc.serviceConfig.ExecStart;
    assert
      custom.systemd.services.omnigent.serviceConfig.EnvironmentFile
      == "/run/secrets/nonexistent-omnigent.env";
    assert builtins.elem 7777 custom.networking.firewall.allowedTCPPorts;
    assert pkgs.lib.hasInfix "7777" custom.systemd.services.omnigent.serviceConfig.ExecStart;
    pkgs.runCommand "omnigent-module-evaluation" { } "touch $out";

  server-settings =
    let
      py = pkgs.python3.withPackages (p: [ p.pyyaml ]);
      check = pkgs.runCommand "omnigent-server-settings" { nativeBuildInputs = [ py ]; } ''
        python - ${
          pkgs.lib.escapeShellArgs [
            (yamlPath defaults)
            (yamlPath configured)
            (yamlPath custom)
            (yamlPath explicitEmpty)
            (builtins.toString configured.systemd.services.omnigent.serviceConfig.ExecStart)
            (builtins.toString defaults.systemd.services.omnigent.serviceConfig.ExecStart)
            (builtins.toString
              (serverCase { adminPasswordFile = "/run/password"; })
              .systemd.services.omnigent.serviceConfig.ExecStart
            )
          ]
        } <<'PY'
        import pathlib, shlex, sys, yaml
        default_path, overridden_path, typed_path, empty_path, custom_cmd, default_cmd, credential_cmd = sys.argv[1:]
        defaults = yaml.safe_load(pathlib.Path(default_path).read_text())
        overridden = yaml.safe_load(pathlib.Path(overridden_path).read_text())
        typed = yaml.safe_load(pathlib.Path(typed_path).read_text())
        explicit_empty = yaml.safe_load(pathlib.Path(empty_path).read_text())
        assert defaults == {}, defaults
        assert typed == {"execution_timeout": 123, "default_agent_name": "default", "restrict_to_agent_names": ["a"], "admins": ["admin@example.test"], "allowed_domains": ["example.test"], "telemetry": False, "server": {"name": "test"}}, typed
        assert explicit_empty == {"admins": [], "allowed_domains": [], "restrict_to_agent_names": [], "telemetry": False}, explicit_empty
        assert overridden == {"execution_timeout": 456, "default_agent_name": "default", "restrict_to_agent_names": ["raw"], "admins": ["admin@example.test"], "allowed_domains": ["example.test"], "telemetry": None, "llm": {"model": "fixture", "nested": {"enabled": True}}, "branding": {"title": "Fixture"}, "unknown_field": [1, 2]}, overridden
        for cmd in (custom_cmd, default_cmd):
            args = shlex.split(cmd)
            assert "--config" in args and "--execution-timeout" not in args, args
        assert custom_cmd and "--host 0.0.0.0" in custom_cmd and "--port 7777" in custom_cmd
        assert custom_cmd.count("--agent") == 2 and "--base-path /omni" in custom_cmd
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
    nodes.machine = { ... }: {
      imports = [ module ];
      services.omnigent = {
        enable = true;
        user = "existing-user";
        group = "existing-group";
        environmentFile = "/run/omnigent.env";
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
        "f /run/omnigent.env 0600 root root - OMNIGENT_AUTH_ENABLED=1"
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
      machine.succeed("test $(stat -c %a /run/omnigent-password) = 600; test $(stat -c %U /run/omnigent-password) = root")
      machine.succeed("curl -fsS -H 'Content-Type: application/json' -d '{\"username\":\"existing-user\",\"password\":\"synthetic-test-password\"}' http://127.0.0.1:6767/auth/login")
      machine.succeed("test $(stat -c %a /srv/omnigent-state) = 700")
      machine.succeed("test $(stat -c %a /run/omnigent.env) = 600")
      machine.succeed("test $(stat -c %U /run/omnigent.env) = root")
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
      machine.succeed("curl -fsS -H 'Content-Type: application/json' -d '{\"username\":\"existing-user\",\"password\":\"synthetic-test-password\"}' http://127.0.0.1:6767/auth/login > /dev/null")
      machine.fail("journalctl -u omnigent --no-pager | grep -F synthetic-test-password")
    '';
  };
}
