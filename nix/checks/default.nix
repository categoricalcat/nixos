{
  imports = [
    # These fail during evaluation, even with `nix flake check --no-build`.
    ./eval
    ./unit

    # `nix flake check` also builds the docs, runs scanners and exercises services.
    ./docs
    ./repo
    ./vm
    ./apps
  ];
}
