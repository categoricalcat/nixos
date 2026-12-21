# Shared docs builder: one definition consumed by the docs service
# (live bind mount) and the `docs` check (flake source).
{ pkgs }:
pkgs.writeShellApplication {
  name = "build-gang-docs";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gnused
    pkgs.findutils
    pkgs.mdbook
    pkgs.mdbook-mermaid
    pkgs.rsync
  ];
  text = builtins.readFile ./build.sh;
}
