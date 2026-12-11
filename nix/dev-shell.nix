{ pkgs }:

pkgs.mkShellNoCC {
  packages = with pkgs; [
    git
    nixd
    nixfmt
  ];
}
