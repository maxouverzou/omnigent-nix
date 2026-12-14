{
  pkgs,
  nixpkgs,
  module,
  serverModule,
}:
let
  evaluate =
    extra:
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
        }
        extra
      ];
    }).config;
  enabled = evaluate { services.omnigent-host.enable = true; };
  custom = evaluate {
    services.omnigent-host = {
      enable = true;
      user = "alice";
      group = "users";
    };
    users.users.alice = {
      isNormalUser = true;
      home = "/home/alice";
    };
  };
  harnessStub = name: pkgs.writeShellScriptBin name "exit 0";
  piStub = harnessStub "pi";
  codexStub = harnessStub "codex";
  claudeStub = harnessStub "claude";
  additionalStub = pkgs.writeShellScriptBin "pi" "exit 1";
  withHarnesses = evaluate {
    services.omnigent-host = {
      enable = true;
      setup.harnesses = {
        pi = {
          enable = true;
          package = piStub;
        };
        codex = {
          enable = true;
          package = codexStub;
        };
        claude-code = {
          enable = true;
          package = claudeStub;
        };
      };
      packages = [ additionalStub ];
    };
  };
  harnessService = withHarnesses.systemd.services.omnigent-host;
  svc = enabled.systemd.services.omnigent-host;
  authenticated =
    (evaluate {
      services.omnigent-host = {
        enable = true;
        passwordFile = "/run/password";
      };
    }).systemd.services.omnigent-host;
  helperNames = c: map (p: p.meta.mainProgram or p.pname or p.name) c.environment.systemPackages;
  harnessReconciliationTests =
    pkgs.runCommand "omnigent-harness-reconciliation-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
      }
      ''
        cp ${./test-reconcile-harness-providers.py} test-reconcile-harness-providers.py
        cp ${./reconcile-harness-providers.py} reconcile-harness-providers.py
        python test-reconcile-harness-providers.py
        touch $out
      '';
in
{
  host-auth-tests =
    pkgs.runCommand "omnigent-host-auth-tests" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        cp ${./host-auth.py} host-auth.py
        cp ${./test-host-auth.py} test-host-auth.py
        python test-host-auth.py
        touch $out
      '';
  harness-reconciliation-tests = harnessReconciliationTests;
  host-evaluation =
    assert builtins.all (a: a.assertion) enabled.assertions;
    assert builtins.all (p: builtins.elem p harnessService.path) [
      piStub
      codexStub
      claudeStub
      pkgs.nodejs
    ];
    assert
      pkgs.lib.lists.findFirstIndex (p: p == piStub) (-1) harnessService.path
      < pkgs.lib.lists.findFirstIndex (p: p == additionalStub) (-1) harnessService.path;
    assert harnessService.serviceConfig.User == "omnigent-host";
    assert builtins.length harnessService.serviceConfig.ExecStartPre == 1;
    assert builtins.length authenticated.serviceConfig.ExecStartPre == 2;
    assert authenticated.serviceConfig.LoadCredential == [ "host-password:/run/password" ];
    assert !(svc.serviceConfig ? EnvironmentFile);
    assert builtins.all
      (
        value:
        !(builtins.all (a: a.assertion)
          (evaluate {
            services.omnigent-host = {
              enable = true;
              serverUrl = value;
            };
          }).assertions
        )
      )
      [
        "http://user:password@server"
        "http://server:99999"
        "http://server?query"
      ];
    assert
      !(builtins.all (a: a.assertion)
        (evaluate {
          services.omnigent-host = {
            enable = true;
            passwordFile = "/run/password";
            username = "local";
          };
        }).assertions
      );
    assert pkgs.lib.hasInfix (builtins.unsafeDiscardStringContext "${piStub}/bin")
      harnessService.environment.PATH;
    assert !((evaluate { }).systemd.services ? omnigent-host);
    assert enabled.users.users.omnigent-host.home == "/var/lib/omnigent-host";
    assert enabled.users.groups ? omnigent-host;
    assert builtins.elem enabled.services.omnigent-host.package enabled.environment.systemPackages;
    assert builtins.elem "omnigent-host-setup" (helperNames enabled);
    assert builtins.elem "omnigent-host-login" (helperNames enabled);
    assert !(builtins.elem "omnigent-host-setup" (helperNames (evaluate { })));
    assert custom.services.omnigent-host.home == "/home/alice";
    assert
      (evaluate {
        services.omnigent-host = {
          enable = true;
          user = "external";
          home = "/srv/external";
        };
      }).services.omnigent-host.home == "/srv/external";
    assert
      (evaluate {
        services.omnigent-host = {
          enable = true;
          user = "external";
          home = "/srv/external";
        };
      }).users.groups
        ? omnigent-host;
    assert
      (evaluate {
        services.omnigent-host = {
          enable = true;
          group = "external";
        };
      }).users.users
        ? omnigent-host;
    assert
      !(builtins.all (a: a.assertion)
        (evaluate {
          services.omnigent-host = {
            enable = true;
            user = "root";
            home = "/root";
          };
        }).assertions
      );
    assert !(custom.users.users ? omnigent-host);
    assert !(custom.users.groups ? omnigent-host);
    assert custom.systemd.tmpfiles.rules == (evaluate { }).systemd.tmpfiles.rules;
    assert pkgs.lib.hasInfix "host --server http://127.0.0.1:6767 --no-open --non-interactive"
      svc.serviceConfig.ExecStart;
    assert builtins.all (p: builtins.elem p svc.path) [
      pkgs.git
      pkgs.tmux
      pkgs.bubblewrap
    ];
    assert builtins.all
      (
        value:
        !(builtins.all (a: a.assertion)
          (evaluate {
            services.omnigent-host = {
              enable = true;
              passwordFile = value;
            };
          }).assertions
        )
      )
      [
        "relative"
        "${pkgs.emptyDirectory}/secret"
      ];
    pkgs.runCommand "omnigent-host-evaluation" { } "touch $out";
  host-helpers-vm = pkgs.testers.runNixOSTest {
    name = "omnigent-host-helpers";
    globalTimeout = 180;
    nodes.machine = { ... }: {
      imports = [ module ];
      users.users.alice = {
        isNormalUser = true;
        group = "users";
        home = "/home/alice";
      };
      services.omnigent-host = {
        enable = true;
        user = "alice";
        group = "users";
        serverUrl = "https://omnigent.example.test";
        packages = [ (pkgs.writeShellScriptBin "host-extra-tool" "exit 0") ];
        package = pkgs.writeShellApplication {
          name = "omnigent";
          runtimeInputs = [ pkgs.coreutils ];
          text = ''
            if [[ $1 == host ]]; then
              exec sleep infinity
            fi
            test "$(id -un)" = alice
            test "$(id -gn)" = users
            test "$HOME" = /home/alice
            test "$PWD" = /home/alice
            test "$OMNIGENT_CONFIG_HOME" = /home/alice/custom-config
            test -t 0
            command -v git tmux bwrap host-extra-tool >/dev/null
            printf '%s\n' "$@" > "$HOME/$1-result"
          '';
        };
      };
      systemd.services.omnigent-host.environment.OMNIGENT_CONFIG_HOME = "/home/alice/custom-config";
      environment.systemPackages = [ pkgs.util-linux ];
      virtualisation.memorySize = 1024;
    };
    testScript = ''
      machine.start()
      machine.wait_for_unit("omnigent-host.service", timeout=60)
      machine.fail("omnigent-host-setup")
      machine.fail("omnigent-host-login")
      machine.succeed("systemctl stop omnigent-host")
      machine.fail("su -s /bin/sh alice -c /run/current-system/sw/bin/omnigent-host-setup")
      machine.fail("omnigent-host-setup unexpected-argument")
      machine.succeed("script -q -e -c omnigent-host-setup /dev/null")
      machine.succeed("test $(stat -c %U /home/alice/setup-result) = alice")
      machine.succeed("grep -x setup /home/alice/setup-result")
      machine.wait_until_fails("systemctl is-active omnigent-host-interactive.service", timeout=30)
      machine.succeed("script -q -e -c omnigent-host-login /dev/null")
      machine.succeed("test $(stat -c %U /home/alice/login-result) = alice")
      machine.succeed("test $(wc -l < /home/alice/login-result) = 2; grep -x login /home/alice/login-result; grep -x https://omnigent.example.test /home/alice/login-result")
      machine.fail("systemctl is-active omnigent-host")
    '';
  };
  host-vm = pkgs.testers.runNixOSTest {
    name = "omnigent-host";
    globalTimeout = 240;
    nodes.machine = { ... }: {
      imports = [
        module
        serverModule
      ];
      services.omnigent = {
        enable = true;
        adminPasswordFile = "/run/omnigent-password";
        host = "0.0.0.0";
        baseUrl = "http://browser-only.local:6767";
      };
      services.omnigent-host = {
        enable = true;
        passwordFile = "/run/omnigent-password";
      };
      systemd.tmpfiles.rules = [ "f /run/omnigent-password 0600 root root - integration-test-password" ];
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.util-linux
      ];
      virtualisation.memorySize = 4096;
    };
    testScript = ''
      machine.start()
      machine.wait_for_unit("omnigent.service", timeout=60)
      machine.wait_for_unit("omnigent-host.service", timeout=60)
      online = "TOKEN=$(jq -r 'to_entries[0].value.token' /var/lib/omnigent-host/.omnigent/auth_tokens.json); printf 'Authorization: Bearer %s\\n' \"$TOKEN\" >/tmp/omnigent-auth-header; curl -fsS -H @/tmp/omnigent-auth-header http://127.0.0.1:6767/v1/hosts | jq -e '.hosts | any(.status == \"online\")'"
      machine.wait_until_succeeds(online, timeout=60)
      machine.succeed("test $(stat -c %U /var/lib/omnigent-host/.omnigent/config.yaml) = omnigent-host")
      machine.succeed("test $(stat -c %a /var/lib/omnigent-host/.omnigent/auth_tokens.json) = 600")
      machine.succeed("jq -e '.\"http://127.0.0.1:6767\".user_id == \"admin\"' /var/lib/omnigent-host/.omnigent/auth_tokens.json > /dev/null")
      before = machine.succeed("sha256sum /var/lib/omnigent-host/.omnigent/config.yaml")
      machine.succeed("systemctl restart omnigent-host")
      machine.wait_for_unit("omnigent-host.service", timeout=60)
      machine.wait_until_succeeds(online, timeout=60)
      assert machine.succeed("sha256sum /var/lib/omnigent-host/.omnigent/config.yaml") == before
      machine.succeed("systemd-run --wait --pipe -p User=omnigent-host -p Environment=HOME=/var/lib/omnigent-host ${pkgs.bubblewrap}/bin/bwrap --unshare-user --ro-bind / / ${pkgs.coreutils}/bin/true")
      machine.succeed("systemd-run --wait --pipe -p User=omnigent-host -p Environment=HOME=/var/lib/omnigent-host ${pkgs.bash}/bin/bash -c '${pkgs.tmux}/bin/tmux -L test new-session -d -s test && ${pkgs.tmux}/bin/tmux -L test has-session -t test && ${pkgs.tmux}/bin/tmux -L test kill-server'")
      machine.succeed("systemctl stop omnigent-host")
      machine.succeed("test $(stat -c %U /var/lib/omnigent-host/.omnigent/config.yaml) = omnigent-host")
    '';
  };
}
