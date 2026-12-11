{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  src = pkgs.fetchFromGitHub {
    owner = "omnigent-ai";
    repo = "omnigent";
    rev = "v0.25.0";
    hash = "sha256-ozxGut4B+y2DL+SglQlYVAQCnYWXiROL0/ZBoRuBBW8=";
  };
  ui = pkgs.stdenv.mkDerivation {
    pname = "omnigent-web-ui";
    version = "0.25.0";
    inherit src;
    nativeBuildInputs = [
      pkgs.nodejs_22
      pkgs.pnpm_11
      pkgs.pnpmConfigHook
    ];
    pnpmWorkspaces = [ "web" ];
    pnpmDeps = pkgs.fetchPnpmDeps {
      inherit src;
      pname = "omnigent-web-ui";
      version = "0.25.0";
      pnpm = pkgs.pnpm_11;
      pnpmWorkspaces = [ "web" ];
      fetcherVersion = 5;
      hash = "sha256-1srARQAkDtogxEaw42ubOpxgcN5pL39z+742ymjHsbw=";
    };
    buildPhase = ''
      runHook preBuild
      pnpm --filter web run build
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      cp -r omnigent/server/static/web-ui $out
      runHook postInstall
    '';
  };
  workspace = inputs.uv2nix.lib.workspace.loadWorkspace {
    workspaceRoot = src;
    # uv 0.11 writes qualified conflict markers which uv2nix does not yet
    # interpret. Select the base install (no conflicting extras or groups).
    uvLock =
      let
        normalize =
          value:
          if builtins.isAttrs value then
            builtins.mapAttrs (_: normalize) (
              if (value.name or "") == "omnigent" then
                removeAttrs value [
                  "optional-dependencies"
                  "dev-dependencies"
                ]
              else
                value
            )
          else if builtins.isList value then
            builtins.filter (v: !(builtins.isAttrs v && (v.marker or "") == "python_version < '0'")) (
              map normalize value
            )
          else if builtins.isString value then
            lib.replaceStrings
              (lib.concatMap
                (name: [
                  "extra == '${name}'"
                  "extra != '${name}'"
                ])
                [
                  "extra-8-omnigent-antigravity"
                  "extra-8-omnigent-cwsandbox"
                  "extra-8-omnigent-modal"
                  "group-8-omnigent-dev"
                  "group-8-omnigent-lint"
                ]
              )
              (lib.concatMap (_: [
                "python_version < '0'"
                "python_version >= '0'"
              ]) (lib.range 1 5))
              value
          else
            value;
      in
      normalize (lib.importTOML (src + "/uv.lock"));
  };
  pythonSet =
    (pkgs.callPackage inputs.pyproject-nix.build.packages {
      python = pkgs.python312;
    }).overrideScope
      (
        lib.composeManyExtensions [
          inputs.pyproject-build-systems.overlays.wheel
          (workspace.mkPyprojectOverlay {
            sourcePreference = "wheel";
            dependencies = {
              omnigent = [ ];
            };
          })
          (final: prev: {
            omnigent = prev.omnigent.overrideAttrs (old: {
              nativeBuildInputs =
                (old.nativeBuildInputs or [ ]) ++ final.resolveBuildSystem { setuptools = [ ]; };
              preBuild = (old.preBuild or "") + ''
                mkdir -p omnigent/server/static/web-ui
                cp -r ${ui}/. omnigent/server/static/web-ui/
                substituteInPlace setup.py --replace-fail 'int(time.time())' 'int(os.environ.get("SOURCE_DATE_EPOCH", "0"))'
                substituteInPlace setup.py --replace-fail 'import time' 'import time, os'
              '';
            });
            omnigent-client = prev.omnigent-client.overrideAttrs (old: {
              nativeBuildInputs =
                (old.nativeBuildInputs or [ ]) ++ final.resolveBuildSystem { setuptools = [ ]; };
            });
            omnigent-ui-sdk = prev.omnigent-ui-sdk.overrideAttrs (old: {
              nativeBuildInputs =
                (old.nativeBuildInputs or [ ]) ++ final.resolveBuildSystem { setuptools = [ ]; };
            });
          })
        ]
      );
in
(pythonSet.mkVirtualEnv "omnigent-0.25.0" { omnigent = [ ]; }).overrideAttrs {
  passthru = { inherit ui; };
  meta = {
    description = "Agent authoring and runtime framework with web UI";
    homepage = "https://github.com/omnigent-ai/omnigent";
    license = lib.licenses.asl20;
    mainProgram = "omnigent";
    platforms = [ "x86_64-linux" ];
  };
}
