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
    postCheck = ''
      "$target" --help >/dev/null

      rc=0
      "$target" --bogus-flag 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]

      fixture="$TMPDIR/fixture"
      mkdir -p "$fixture/nix"
      touch "$fixture/flake.nix"
      cp ${../../nix/nvfetcher.toml} "$fixture/nix/nvfetcher.toml"

      list_out=$(PATH="${lib.makeBinPath [ nix ]}:$PATH" HOME="$TMPDIR" NIX_STATE_DIR="$TMPDIR/nix" "$target" --list --repo "$fixture")
      ${lib.getExe gnugrep} -q '^unitypy ' <<<"$list_out"
      ${lib.getExe gnugrep} -q '^amp-locker .*\[static\]$' <<<"$list_out"
      ${lib.getExe gnugrep} -q '^amplitube .*\[static\]$' <<<"$list_out"
      ${lib.getExe gnugrep} -q '^noobai-models ' <<<"$list_out"

      rc=0
      PATH="${lib.makeBinPath [ nix ]}:$PATH" HOME="$TMPDIR" NIX_STATE_DIR="$TMPDIR/nix" "$target" --repo "$fixture" soularr unknown-target 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]
    '';
  };

  meta = {
    description = "Concurrent pinned-hash updater driven by nvfetcher and nix-update";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "update-hashes";
  };
}
