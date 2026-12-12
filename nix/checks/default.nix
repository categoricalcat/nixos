{
  imports = [
    # These fail during evaluation, even with `nix flake check --no-build`.
    ./contracts
    ./unit.nix

    # `nix flake check` also builds the docs, runs scanners and exercises services.
    ./docs.nix
    ./repo.nix
    ./integration.nix
  ];
}
