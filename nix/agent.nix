{ lib }:
let
  rejectUnknown =
    label: allowed: attrs:
    let
      bad = builtins.filter (key: !(builtins.elem key allowed)) (builtins.attrNames attrs);
    in
    if !builtins.isAttrs attrs then
      throw "${label}: arguments must be an attribute set"
    else if bad != [ ] then
      throw "${label}: unknown argument(s): ${builtins.concatStringsSep ", " bad}"
    else
      attrs;
  isList = builtins.isList;
  isBool = builtins.isBool;
  isStringList = x: isList x && builtins.all builtins.isString x;
  mkOsSandbox =
    args:
    let
      allowed = [
        "backend"
        "cwd"
        "fork"
        "startInScratch"
        "readPaths"
        "writePaths"
        "writeFiles"
        "cwdAllowHidden"
        "cwdHiddenScanMaxEntries"
        "cwdHiddenScanOverflow"
        "cwdHiddenScanRecursive"
        "maskPaths"
        "envPassthrough"
        "allowNetwork"
        "egressRules"
        "egressAllowPrivateDestinations"
        "credentialProxy"
        "gitSsh"
        "tcpEgress"
        "extraConfig"
      ];
      a = rejectUnknown "mkOsSandbox" allowed args;
      backend = a.backend or (throw "mkOsSandbox: backend is required");
      extra = a.extraConfig or { };
      sbExtra = extra.sandbox or { };
      sandboxKeys = {
        readPaths = "read_paths";
        writePaths = "write_paths";
        writeFiles = "write_files";
        cwdAllowHidden = "cwd_allow_hidden";
        cwdHiddenScanMaxEntries = "cwd_hidden_scan_max_entries";
        cwdHiddenScanOverflow = "cwd_hidden_scan_overflow";
        cwdHiddenScanRecursive = "cwd_hidden_scan_recursive";
        maskPaths = "mask_paths";
        envPassthrough = "env_passthrough";
        allowNetwork = "allow_network";
        egressRules = "egress_rules";
        egressAllowPrivateDestinations = "egress_allow_private_destinations";
        credentialProxy = "credential_proxy";
        gitSsh = "git_ssh";
        tcpEgress = "tcp_egress";
      };
      translated = builtins.listToAttrs (
        map (k: {
          name = sandboxKeys.${k};
          value = a.${k};
        }) (builtins.filter (k: builtins.hasAttr k a) (builtins.attrNames sandboxKeys))
      );
      generated = {
        type = backend;
      }
      // translated;
      osGenerated = {
        type = "caller_process";
      }
      // lib.optionalAttrs (a ? cwd) { cwd = a.cwd; }
      // lib.optionalAttrs (a ? fork) { fork = a.fork; }
      // lib.optionalAttrs (a ? startInScratch) { start_in_scratch = a.startInScratch; };
      osExtra = builtins.removeAttrs extra [ "sandbox" ];
      osCollisions = builtins.filter (k: builtins.hasAttr k osGenerated) (builtins.attrNames osExtra);
      sbCollisions = builtins.filter (k: builtins.hasAttr k generated) (builtins.attrNames sbExtra);
      effective = generated // sbExtra;
      effectiveOs = osGenerated // osExtra;
      rules = effective.egress_rules or [ ];
      proxy = effective.credential_proxy or [ ];
      git = effective.git_ssh or [ ];
      tcp = effective.tcp_egress or [ ];
      knownLists = [
        "read_paths"
        "write_paths"
        "write_files"
        "cwd_allow_hidden"
        "mask_paths"
        "env_passthrough"
        "egress_rules"
        "credential_proxy"
        "git_ssh"
        "tcp_egress"
      ];
      stringLists = [
        "read_paths"
        "write_files"
        "cwd_allow_hidden"
        "mask_paths"
        "env_passthrough"
        "egress_rules"
      ];
      badList = lib.findFirst (
        k:
        builtins.hasAttr k effective
        && (
          !isList effective.${k}
          || (builtins.elem k stringLists && !builtins.all builtins.isString effective.${k})
        )
      ) null knownLists;
      badWrite =
        builtins.hasAttr "write_paths" effective
        && (
          !isList effective.write_paths
          || !builtins.all (
            x:
            (builtins.isString x && x != "")
            || (
              builtins.isAttrs x
              && builtins.all (
                k:
                builtins.elem k [
                  "path"
                  "copy_on_write"
                ]
              ) (builtins.attrNames x)
              && x ? path
              && builtins.isString x.path
              && x.path != ""
              && isBool (x.copy_on_write or false)
            )
          ) effective.write_paths
        );
      copyOnWrite = builtins.any (x: builtins.isAttrs x && (x.copy_on_write or false)) (
        effective.write_paths or [ ]
      );
      knownProxy = proxy != [ ];
      enforced = builtins.elem backend [
        "linux_bwrap"
        "darwin_seatbelt"
      ];
      badBool = lib.findFirst (k: builtins.hasAttr k effective && !isBool effective.${k}) null [
        "allow_network"
        "cwd_hidden_scan_recursive"
        "egress_allow_private_destinations"
      ];
      badOsBool = lib.findFirst (k: builtins.hasAttr k effectiveOs && !isBool effectiveOs.${k}) null [
        "fork"
        "start_in_scratch"
      ];
      checks =
        if !builtins.isString backend || backend == "" || backend == "auto" then
          throw "mkOsSandbox: backend must be an explicit nonempty backend other than auto"
        else if !builtins.isAttrs extra || !builtins.isAttrs sbExtra then
          throw "mkOsSandbox: extraConfig and extraConfig.sandbox must be attribute sets"
        else if builtins.hasAttr "type" extra then
          throw "mkOsSandbox: extraConfig.type is reserved"
        else if osCollisions != [ ] || sbCollisions != [ ] then
          throw "mkOsSandbox: extraConfig collides with helper-generated fields"
        else if builtins.hasAttr "type" sbExtra then
          throw "mkOsSandbox: extraConfig.sandbox.type is reserved"
        else if effectiveOs ? cwd && !builtins.isString effectiveOs.cwd then
          throw "mkOsSandbox: cwd must be a string"
        else if badOsBool != null then
          throw "mkOsSandbox: ${badOsBool} must be a boolean"
        else if badBool != null then
          throw "mkOsSandbox: ${badBool} must be a boolean"
        else if badList != null then
          throw "mkOsSandbox: ${badList} must be a list${
            if builtins.elem badList stringLists then " of strings" else ""
          }"
        else if badWrite then
          throw "mkOsSandbox: writePaths must contain strings or { path = string; copy_on_write = boolean; }"
        else if
          effective ? cwd_hidden_scan_max_entries
          && (
            !builtins.isInt effective.cwd_hidden_scan_max_entries || effective.cwd_hidden_scan_max_entries <= 0
          )
        then
          throw "mkOsSandbox: cwdHiddenScanMaxEntries must be positive"
        else if
          effective ? cwd_hidden_scan_overflow
          && !(builtins.elem effective.cwd_hidden_scan_overflow [
            "error"
            "warn"
            "unlimited"
          ])
        then
          throw "mkOsSandbox: invalid cwdHiddenScanOverflow"
        else if copyOnWrite && backend != "linux_bwrap" then
          throw "mkOsSandbox: copy-on-write grants require linux_bwrap"
        else if
          (effectiveOs.start_in_scratch or false) && ((effectiveOs.fork or false) || backend == "none")
        then
          throw "mkOsSandbox: startInScratch conflicts with fork or backend none"
        else if ((rules != [ ]) || knownProxy || git != [ ] || tcp != [ ]) && !enforced then
          throw "mkOsSandbox: network rules, credential proxy, git SSH and TCP egress require linux_bwrap or darwin_seatbelt"
        else if knownProxy && rules == [ ] then
          throw "mkOsSandbox: nonempty credentialProxy requires nonempty egressRules"
        else if builtins.hasAttr "credential_proxy" effective && !isList proxy then
          throw "mkOsSandbox: credentialProxy must be a list"
        else if builtins.hasAttr "git_ssh" effective && (!isList git || git == [ ]) then
          throw "mkOsSandbox: gitSsh must be a nonempty list when supplied"
        else if builtins.hasAttr "tcp_egress" effective && (!isList tcp || tcp == [ ]) then
          throw "mkOsSandbox: tcpEgress must be a nonempty list when supplied"
        else if tcp != [ ] && rules != [ ] then
          throw "mkOsSandbox: tcpEgress cannot coexist with HTTP egressRules"
        else
          true;
    in
    builtins.seq checks (
      effectiveOs
      // {
        sandbox =
          effective // lib.optionalAttrs (effective ? egress_rules) { egress_rules = lib.unique rules; };
      }
    );
  mkAgent =
    args:
    let
      a = rejectUnknown "mkAgent" [ "pkgs" "name" "executor" "sandbox" "files" "extraConfig" ] args;
      pkgs = a.pkgs or (throw "mkAgent: pkgs is required");
      name = a.name or (throw "mkAgent: name is required");
      executor = a.executor or (throw "mkAgent: executor is required");
      files = a.files or { };
      extra = a.extraConfig or { };
      yaml = pkgs.formats.yaml { };
      conflicts = builtins.filter (
        k:
        builtins.elem k [
          "name"
          "executor"
          "spec_version"
        ]
        || (a ? sandbox && k == "os_env")
      ) (builtins.attrNames extra);
      ec = executor.config or { };
      nativeExecutor =
        (builtins.removeAttrs executor [
          "harness"
          "config"
          "type"
        ])
        // {
          type = "omnigent";
          config = ec // {
            harness = executor.harness;
          };
        };
      paths = builtins.attrNames files;
      validPath =
        p:
        let
          parts = lib.splitString "/" p;
        in
        p != ""
        && !(lib.hasPrefix "/" p)
        && builtins.all (
          x: x != "" && x != "." && x != ".." && builtins.match "[A-Za-z0-9._-]+" x != null
        ) parts
        && !(builtins.head parts == "config.yaml");
      badPath = builtins.filter (p: !validPath p) paths;
      overlap = builtins.filter (
        p: builtins.any (q: p != q && (lib.hasPrefix "${p}/" q || lib.hasPrefix "${q}/" p)) paths
      ) paths;
      validValue =
        v:
        builtins.isString v
        || builtins.isPath v
        || (builtins.isAttrs v && (v.type or null) == "derivation");
      badValue = builtins.filter (p: !validValue files.${p}) paths;
      config = {
        spec_version = 1;
        inherit name;
        executor = nativeExecutor;
      }
      // lib.optionalAttrs (a ? sandbox) { os_env = a.sandbox; }
      // extra;
      checks =
        if !builtins.isAttrs executor || !builtins.isAttrs files || !builtins.isAttrs extra then
          throw "mkAgent: executor, files and extraConfig must be attribute sets"
        else if !builtins.isString name || builtins.match "[a-zA-Z0-9_-]+" name == null || name == "ui" then
          throw "mkAgent: name must match [a-zA-Z0-9_-]+ and must not be the reserved name ui"
        else if !(executor ? harness) || !builtins.isString executor.harness || executor.harness == "" then
          throw "mkAgent: executor.harness must be a nonempty string"
        else if executor ? config && !builtins.isAttrs executor.config then
          throw "mkAgent: executor.config must be an attribute set"
        else if (executor.config or { }) ? harness then
          throw "mkAgent: put harness directly on executor, not executor.config.harness"
        else if (executor.type or "omnigent") != "omnigent" then
          throw "mkAgent: executor.type must be omnigent"
        else if a ? sandbox && !builtins.isAttrs a.sandbox then
          throw "mkAgent: sandbox must be an attribute set"
        else if conflicts != [ ] then
          throw "mkAgent: extraConfig conflicts with generated fields"
        else if badPath != [ ] then
          throw "mkAgent: invalid/reserved bundle path: ${builtins.head badPath}"
        else if overlap != [ ] then
          throw "mkAgent: overlapping bundle paths: ${builtins.head overlap}"
        else if badValue != [ ] then
          throw "mkAgent: asset must be literal text, a Nix path, or a derivation: ${builtins.head badValue}"
        else
          true;
      materialize =
        pkgs.runCommand "omnigent-agent-${lib.strings.sanitizeDerivationName name}"
          {
            nativeBuildInputs = [
              pkgs.findutils
              pkgs.coreutils
            ];
          }
          ''
            mkdir -p "$out"
            cp ${yaml.generate "config.yaml" config} "$out/config.yaml"
            ${lib.concatMapStringsSep "\n" (
              p:
              let
                v = files.${p};
              in
              if builtins.isString v then
                ''mkdir -p "$out/$(dirname ${lib.escapeShellArg p})"; printf '%s' ${lib.escapeShellArg v} > "$out/${p}"''
              else
                let
                  sourcePath =
                    if builtins.isPath v then
                      builtins.path {
                        path = v;
                        name = "omnigent-asset-${lib.strings.sanitizeDerivationName p}";
                      }
                    else
                      v;
                in
                ''
                  source=${lib.escapeShellArg (toString sourcePath)}
                  # Follow source symlinks while rejecting anything that is not a regular file or directory.
                  find -L "$source" -type f -o -type d >/dev/null
                  if find -L "$source" ! -type f ! -type d -print -quit | grep -q .; then echo "mkAgent: asset contains a special file: ${p}" >&2; exit 1; fi
                  mkdir -p "$out/$(dirname ${lib.escapeShellArg p})"
                  cp -RL "$source" "$out/${p}"
                ''
            ) paths}
          '';
    in
    builtins.seq checks materialize;
in
{
  inherit mkAgent mkOsSandbox;
  sandboxPresets.linuxBwrap = {
    backend = "linux_bwrap";
    allowNetwork = false;
  };
  egress.githubApiRead = [ "GET api.github.com/**" ];
}
