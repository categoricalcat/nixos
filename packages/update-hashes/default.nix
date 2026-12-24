{
  lib,
  writeShellApplication,
  coreutils,
  curl,
  diffutils,
  gawk,
  gnugrep,
  jq,
  nix,
  nix-prefetch-docker,
  nix-update,
  nodejs_26,
  nvfetcher,
}:
writeShellApplication {
  name = "update-hashes";

  # Keep host Lix/nix and gh on PATH; pin updater tools and npm (for nvfetcher node-types).
  runtimeInputs = [
    coreutils
    curl
    diffutils
    gawk
    jq
    nix-prefetch-docker
    nix-update
    nodejs_26
    nvfetcher
  ];

  text = builtins.readFile ./update-hashes.sh;

  derivationArgs = {
    nativeBuildInputs = [
      gnugrep
      nix
    ];
    postCheck = ''bash ${./check.sh} "$target" ${../../nix/nvfetcher.toml}'';
  };

  meta = {
    description = "Concurrent pinned-hash updater driven by nvfetcher and nix-update";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "update-hashes";
  };
}
