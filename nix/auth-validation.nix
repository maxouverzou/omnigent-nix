{ lib }:
{
  # Match upstream account names, rejecting values bootstrap would silently replace.
  username =
    value:
    builtins.stringLength value <= 64
    && builtins.match "[a-z0-9][a-z0-9._-]{0,63}(@[a-z0-9.-]+\\.[a-z]{2,})?" value != null
    && !(lib.elem value [
      "local"
      "__public__"
    ]);

  # Keep public browser URLs separate from the host's connection URL.
  url =
    value:
    let
      parts = builtins.match "https?://([[][0-9a-fA-F:.]+[]]|[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?)(:([0-9]{1,5}))?(/[^?#[:space:]]*)?" value;
      port = if parts == null then null else builtins.elemAt parts 3;
    in
    parts != null && (port == null || (lib.toIntBase10 port > 0 && lib.toIntBase10 port <= 65535));
}
