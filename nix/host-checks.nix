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
        { system.stateVersion = "26.05"; }
        extra
      ];
    }).config;
  enabled = evaluate { services.omnigent-host.enable = true; };
  custom = evaluate {
    services.omnigent-host = {
      enable = true;
      user = "alice";
      group = "users";
      environmentFile = "/run/host.env";
    };
    users.users.alice = {
      isNormalUser = true;
      home = "/home/alice";
    };
  };
  svc = enabled.systemd.services.omnigent-host;
in
{
  host-evaluation =
    assert !((evaluate { }).systemd.services ? omnigent-host);
    assert enabled.users.users.omnigent-host.home == "/var/lib/omnigent-host";
    assert enabled.users.groups ? omnigent-host;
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
    assert custom.systemd.services.omnigent-host.serviceConfig.EnvironmentFile == "/run/host.env";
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
              environmentFile = value;
            };
          }).assertions
        )
      )
      [
        "relative"
        "${pkgs.emptyDirectory}/secret"
      ];
    pkgs.runCommand "omnigent-host-evaluation" { } "touch $out";
  host-vm = pkgs.testers.runNixOSTest {
    name = "omnigent-host";
    globalTimeout = 240;
    nodes.machine = { ... }: {
      imports = [
        module
        serverModule
      ];
      services.omnigent.enable = true;
      services.omnigent-host.enable = true;
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      virtualisation.memorySize = 4096;
    };
    testScript = ''
      machine.start()
      machine.wait_for_unit("omnigent.service", timeout=60)
      machine.wait_for_unit("omnigent-host.service", timeout=60)
      online = "curl -fsS http://127.0.0.1:6767/v1/hosts | jq -e '.hosts | any(.status == \"online\")'"
      machine.wait_until_succeeds(online, timeout=60)
      machine.succeed("test $(stat -c %U /var/lib/omnigent-host/.omnigent/config.yaml) = omnigent-host")
      before = machine.succeed("sha256sum /var/lib/omnigent-host/.omnigent/config.yaml")
      machine.succeed("systemctl restart omnigent-host")
      machine.wait_for_unit("omnigent-host.service", timeout=60)
      machine.wait_until_succeeds(online, timeout=60)
      assert machine.succeed("sha256sum /var/lib/omnigent-host/.omnigent/config.yaml") == before
      machine.succeed("systemd-run --wait --pipe -p User=omnigent-host -p Environment=HOME=/var/lib/omnigent-host ${pkgs.bubblewrap}/bin/bwrap --unshare-user --ro-bind / / ${pkgs.coreutils}/bin/true")
      machine.succeed("systemd-run --wait --pipe -p User=omnigent-host -p Environment=HOME=/var/lib/omnigent-host ${pkgs.bash}/bin/bash -c '${pkgs.tmux}/bin/tmux -L test new-session -d -s test && ${pkgs.tmux}/bin/tmux -L test has-session -t test && ${pkgs.tmux}/bin/tmux -L test kill-server'")
    '';
  };
}
