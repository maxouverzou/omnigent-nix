{ pkgs, omnigent }:
{
  smoke = pkgs.runCommand "omnigent-smoke" { nativeBuildInputs = [ omnigent ]; } ''
    export HOME=$TMPDIR/home
    mkdir -p "$HOME"
    omnigent --version | grep '0.25.0'
    omnigent --help > /dev/null
    python - <<'PY'
    from importlib.resources import files
    import re2, frizbee, tiktoken, uvloop, watchfiles
    import cryptography.hazmat.bindings._rust
    from omnigent.server.app import create_app
    root = files("omnigent")
    assert (root / "server/static/web-ui/index.html").is_file()
    assert (root / "resources/examples/polly").is_dir()
    PY
    touch $out
  '';
}
