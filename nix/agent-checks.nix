{ pkgs, lib }:
let
  api = import ./agent.nix { inherit lib; };
  baseAgent = {
    inherit pkgs;
    name = "example";
    executor.harness = "codex";
  };
  sandbox = api.mkOsSandbox (
    api.sandboxPresets.linuxBwrap
    // {
      cwd = "/workspace";
      writePaths = [ "/workspace" ];
      egressRules = api.egress.githubApiRead ++ api.egress.githubApiRead;
      cwdAllowHidden = [ ".git" ];
      cwdHiddenScanMaxEntries = 12;
      cwdHiddenScanOverflow = "error";
      cwdHiddenScanRecursive = true;
      credentialProxy = [ ];
      extraConfig = {
        future_environment_field = "kept";
        sandbox.future_sandbox_field = "kept";
      };
    }
  );
  sourceFile = pkgs.writeText "agent-source-file" "copied file\n";
  sourceDir = pkgs.runCommand "agent-source-directory" { } ''
    mkdir -p "$out/nested"
    printf '%s\n' content > "$out/nested/file"
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$out/run"
    chmod +x "$out/run"
    ln -s ${sourceFile} "$out/linked-file"
    ln -s nested "$out/linked-directory"
  '';
  child = api.mkAgent (
    baseAgent
    // {
      name = "child";
      extraConfig.instructions = "child prompt";
    }
  );
  agent = api.mkAgent (
    baseAgent
    // {
      executor = {
        harness = "codex";
        model = "example-model";
        timeout = 120;
        max_iterations = 30;
        reasoning_effort = "high";
        auth = {
          type = "provider";
          name = "runtime-provider";
        };
        config.web_search = false;
      };
      inherit sandbox;
      files = {
        "AGENTS.md" = "quoted ' text\nsecond line $(not-a-command)";
        "reference.txt" = sourceFile;
        "skills/review" = sourceDir;
        "agents/child" = child;
        "tools/python/tool.py" = "def tool():\n    return 'literal'\n";
      };
      extraConfig = {
        instructions = "Keep this instruction.";
        tools.builtins = [ ];
        guardrails.ask_timeout = 60;
        future_config_field = "kept";
      };
    }
  );
  rawEnvAgent = api.mkAgent (
    baseAgent
    // {
      name = "raw-env";
      extraConfig.os_env = {
        type = "caller_process";
        custom = true;
      };
    }
  );
  unsandboxedAgent = api.mkAgent (baseAgent // { name = "no-policy"; });

  # Force complete policy values and derivation paths, not only lazy outer sets.
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  failsAgent = args: fails (api.mkAgent args).drvPath;
  failsSandbox = args: fails (api.mkOsSandbox args);
  badPaths = [
    ""
    "/absolute"
    "."
    ".."
    "./config.yaml"
    "foo/../bar"
    "foo/./bar"
    "foo//bar"
    "foo/"
    "config.yaml"
    "config.yaml/child"
    "has space"
    "has'quote"
  ];
  negativeTests = {
    missing-pkgs = failsAgent (builtins.removeAttrs baseAgent [ "pkgs" ]);
    missing-name = failsAgent (builtins.removeAttrs baseAgent [ "name" ]);
    empty-name = failsAgent (baseAgent // { name = ""; });
    wrong-name = failsAgent (baseAgent // { name = 42; });
    name-with-slash = failsAgent (baseAgent // { name = "team/helper"; });
    name-with-dot = failsAgent (baseAgent // { name = "team.helper"; });
    name-with-space = failsAgent (baseAgent // { name = "team helper"; });
    reserved-name = failsAgent (baseAgent // { name = "ui"; });
    null-executor-config = failsAgent (
      baseAgent
      // {
        executor = {
          harness = "codex";
          config = null;
        };
      }
    );
    missing-executor = failsAgent (builtins.removeAttrs baseAgent [ "executor" ]);
    wrong-executor = failsAgent (baseAgent // { executor = [ ]; });
    missing-harness = failsAgent (baseAgent // { executor = { }; });
    empty-harness = failsAgent (baseAgent // { executor.harness = ""; });
    unknown-agent-argument = failsAgent (baseAgent // { surprise = true; });
    wrong-files = failsAgent (baseAgent // { files = [ ]; });
    wrong-agent-extra = failsAgent (baseAgent // { extraConfig = [ ]; });
    wrong-executor-config = failsAgent (
      baseAgent
      // {
        executor = {
          harness = "codex";
          config = [ ];
        };
      }
    );
    wrong-sandbox = failsAgent (baseAgent // { sandbox = null; });
    executor-harness-collision = failsAgent (
      baseAgent
      // {
        executor = {
          harness = "codex";
          config.harness = "other";
        };
      }
    );
    executor-type-conflict = failsAgent (
      baseAgent
      // {
        executor = {
          harness = "codex";
          type = "other";
        };
      }
    );
    name-conflict = failsAgent (baseAgent // { extraConfig.name = "other"; });
    executor-conflict = failsAgent (baseAgent // { extraConfig.executor.harness = "other"; });
    version-conflict = failsAgent (baseAgent // { extraConfig.spec_version = 2; });
    environment-conflict = failsAgent (
      baseAgent
      // {
        inherit sandbox;
        extraConfig.os_env = { };
      }
    );
    overlapping-assets = failsAgent (
      baseAgent
      // {
        files = {
          foo = "x";
          "foo/bar" = "y";
        };
      }
    );
    invalid-asset-number = failsAgent (baseAgent // { files.x = 42; });
    invalid-asset-attrs = failsAgent (
      baseAgent
      // {
        files.x = {
          value = "not a derivation";
        };
      }
    );
    missing-backend = failsSandbox { };
    empty-backend = failsSandbox { backend = ""; };
    null-backend = failsSandbox { backend = null; };
    automatic-backend = failsSandbox { backend = "auto"; };
    unknown-sandbox-argument = failsSandbox {
      backend = "linux_bwrap";
      surprise = true;
    };
    scratch-disabled = failsSandbox {
      backend = "none";
      startInScratch = true;
    };
    scratch-fork = failsSandbox {
      backend = "linux_bwrap";
      startInScratch = true;
      fork = true;
    };
    raw-scratch-disabled = failsSandbox {
      backend = "none";
      extraConfig.start_in_scratch = true;
    };
    raw-scratch-fork = failsSandbox {
      backend = "linux_bwrap";
      fork = true;
      extraConfig.start_in_scratch = true;
    };
    raw-boolean-type = failsSandbox {
      backend = "linux_bwrap";
      extraConfig.sandbox.allow_network = "false";
    };
    wrong-cwd = failsSandbox {
      backend = "linux_bwrap";
      cwd = [ ];
    };
    wrong-paths = failsSandbox {
      backend = "linux_bwrap";
      readPaths = "oops";
    };
    wrong-path-entry = failsSandbox {
      backend = "linux_bwrap";
      readPaths = [ 42 ];
    };
    wrong-allow-network = failsSandbox {
      backend = "linux_bwrap";
      allowNetwork = "false";
    };
    wrong-scan-recursion = failsSandbox {
      backend = "linux_bwrap";
      cwdHiddenScanRecursive = "false";
    };
    wrong-private-destinations = failsSandbox {
      backend = "linux_bwrap";
      egressAllowPrivateDestinations = "false";
    };
    wrong-hidden-names = failsSandbox {
      backend = "linux_bwrap";
      cwdAllowHidden = true;
    };
    nonpositive-scan-budget = failsSandbox {
      backend = "linux_bwrap";
      cwdHiddenScanMaxEntries = 0;
    };
    invalid-scan-overflow = failsSandbox {
      backend = "linux_bwrap";
      cwdHiddenScanOverflow = "ignore";
    };
    unenforced-egress = failsSandbox {
      backend = "none";
      egressRules = api.egress.githubApiRead;
    };
    unenforced-ssh = failsSandbox {
      backend = "none";
      gitSsh = [ { host = "example.com"; } ];
    };
    unenforced-tcp = failsSandbox {
      backend = "none";
      tcpEgress = [ { name = "database"; } ];
    };
    proxy-without-rules = failsSandbox {
      backend = "linux_bwrap";
      credentialProxy = [ { type = "https_bearer"; } ];
    };
    proxy-with-empty-rules = failsSandbox {
      backend = "linux_bwrap";
      credentialProxy = [ { type = "https_bearer"; } ];
      egressRules = [ ];
    };
    wrong-proxy-type = failsSandbox {
      backend = "linux_bwrap";
      credentialProxy = { };
      egressRules = api.egress.githubApiRead;
    };
    tcp-http-conflict = failsSandbox {
      backend = "linux_bwrap";
      tcpEgress = [ { name = "database"; } ];
      egressRules = api.egress.githubApiRead;
    };
    empty-ssh = failsSandbox {
      backend = "linux_bwrap";
      gitSsh = [ ];
    };
    empty-tcp = failsSandbox {
      backend = "linux_bwrap";
      tcpEgress = [ ];
    };
    wrong-write-grant = failsSandbox {
      backend = "linux_bwrap";
      writePaths = [
        {
          path = "/workspace";
          copy_on_write = "true";
        }
      ];
    };
    copy-on-write-backend = failsSandbox {
      backend = "darwin_seatbelt";
      writePaths = [
        {
          path = "/workspace";
          copy_on_write = true;
        }
      ];
    };
    wrong-sandbox-extra = failsSandbox {
      backend = "linux_bwrap";
      extraConfig = [ ];
    };
    environment-type-conflict = failsSandbox {
      backend = "linux_bwrap";
      extraConfig.type = "other";
    };
    cwd-conflict = failsSandbox {
      backend = "linux_bwrap";
      cwd = "/workspace";
      extraConfig.cwd = "/other";
    };
    sandbox-type-conflict = failsSandbox {
      backend = "linux_bwrap";
      extraConfig.sandbox.type = "none";
    };
    write-path-conflict = failsSandbox {
      backend = "linux_bwrap";
      writePaths = [ ];
      extraConfig.sandbox.write_paths = [ "/" ];
    };
    extra-egress-bypass = failsSandbox {
      backend = "none";
      extraConfig.sandbox.egress_rules = api.egress.githubApiRead;
    };
  }
  // builtins.listToAttrs (
    lib.imap0 (i: path: {
      name = "unsafe-path-${toString i}";
      value = failsAgent (baseAgent // { files.${path} = "x"; });
    }) badPaths
  );
  positiveTests = {
    preset-shape =
      api.mkOsSandbox api.sandboxPresets.linuxBwrap == {
        type = "caller_process";
        sandbox = {
          type = "linux_bwrap";
          allow_network = false;
        };
      };
    minimal-shape =
      api.mkOsSandbox { backend = "linux_bwrap"; } == {
        type = "caller_process";
        sandbox.type = "linux_bwrap";
      };
    explicit-none =
      api.mkOsSandbox { backend = "none"; } == {
        type = "caller_process";
        sandbox.type = "none";
      };
    empty-proxy =
      (api.mkOsSandbox {
        backend = "none";
        credentialProxy = [ ];
      }).sandbox.credential_proxy == [ ];
    deduplicated-egress = sandbox.sandbox.egress_rules == api.egress.githubApiRead;
    structured-write-grants =
      (api.mkOsSandbox {
        backend = "linux_bwrap";
        writePaths = [
          {
            path = "/workspace";
            copy_on_write = true;
          }
        ];
      }).sandbox.write_paths == [
        {
          path = "/workspace";
          copy_on_write = true;
        }
      ];
    environment-extra = sandbox.future_environment_field == "kept";
    nested-extra = sandbox.sandbox.future_sandbox_field == "kept";
    optional-model = builtins.isString child.drvPath;
    raw-environment = builtins.isString rawEnvAgent.drvPath;
  };
  failedTests = builtins.attrNames (
    lib.filterAttrs (_: passed: !passed) (positiveTests // negativeTests)
  );
  testCount = builtins.length (builtins.attrNames (positiveTests // negativeTests));
in
{
  agent-bundle =
    pkgs.runCommand "agent-bundle-check"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
      }
      ''
            test -x ${agent}/skills/review/run
            test -f ${agent}/skills/review/nested/file
            test -f ${agent}/skills/review/linked-directory/file
            test -z "$(find ${agent} -type l -print -quit)"
            python - ${agent} ${rawEnvAgent} ${unsandboxedAgent} <<'PY'
        import sys
        from pathlib import Path
        import yaml
        root, raw_root, plain_root = map(Path, sys.argv[1:])
        c = yaml.safe_load((root / "config.yaml").read_text())
        assert c["spec_version"] == 1 and c["name"] == "example"
        assert c["instructions"] == "Keep this instruction."
        assert c["executor"] == {
            "type": "omnigent", "model": "example-model", "timeout": 120,
            "max_iterations": 30, "reasoning_effort": "high",
            "auth": {"type": "provider", "name": "runtime-provider"},
            "config": {"harness": "codex", "web_search": False},
        }
        assert c["tools"] == {"builtins": []}
        assert c["guardrails"] == {"ask_timeout": 60}
        assert c["future_config_field"] == "kept"
        assert c["os_env"] == {
            "type": "caller_process", "cwd": "/workspace", "future_environment_field": "kept",
            "sandbox": {
                "type": "linux_bwrap", "allow_network": False,
                "write_paths": ["/workspace"], "egress_rules": ["GET api.github.com/**"],
                "cwd_allow_hidden": [".git"], "cwd_hidden_scan_max_entries": 12,
                "cwd_hidden_scan_overflow": "error", "cwd_hidden_scan_recursive": True,
                "credential_proxy": [], "future_sandbox_field": "kept",
            },
        }
        assert (root / "AGENTS.md").read_text() == "quoted ' text\nsecond line $(not-a-command)"
        assert (root / "reference.txt").read_text() == "copied file\n"
        assert (root / "skills/review/linked-file").read_text() == "copied file\n"
        child_config = yaml.safe_load((root / "agents/child/config.yaml").read_text())
        assert child_config["instructions"] == "child prompt"
        assert child_config["executor"] == {"type": "omnigent", "config": {"harness": "codex"}}
        assert yaml.safe_load((raw_root / "config.yaml").read_text())["os_env"] == {"type": "caller_process", "custom": True}
        assert "os_env" not in yaml.safe_load((plain_root / "config.yaml").read_text())
        assert not any(p.is_symlink() for p in root.rglob("*"))
        PY
            touch "$out"
      '';
  agent-helper-eval =
    if failedTests != [ ] then
      throw "Agent helper tests failed: ${lib.concatStringsSep ", " failedTests}"
    else
      pkgs.runCommand "agent-helper-eval" { } ''
        printf '%s\n' '${toString testCount} forced evaluation checks passed' > "$out"
      '';
}
