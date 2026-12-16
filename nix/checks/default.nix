{
  imports = [
    # These fail during evaluation, even with `nix flake check --no-build`.
    ./contracts
    ./unit.nix

    # `nix flake check` also builds the docs, runs scanners and exercises services.
    ../../packages/ai-policies/check.nix
    ./docs.nix
    ./repo.nix
    ./integration.nix
  ];
}
