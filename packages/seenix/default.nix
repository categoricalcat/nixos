{
  callPackage,
  coreutils,
  hostname,
  lib,
  nix,
  python3,
  ty,
  writeShellApplication,
}:

let
  sources = callPackage ../../nix/sources.nix { };
in
writeShellApplication {
  name = "seenix";
  runtimeInputs = [
    coreutils
    hostname
    nix
    python3
  ];
  # Deliberate eval-time store copy: the server script is a runtime asset.
  runtimeEnv = {
    SEENIX_SERVE_PY = "${./serve.py}";
    SEENIX_REV = sources.seenix.version;
  };
  text = builtins.readFile ./seenix.sh;
  # postCheck keeps the wrapper's shellcheck. ty sees the stdlib interpreter.
  derivationArgs = {
    nativeBuildInputs = [ ty ];
    postCheck = ''
      ${lib.getExe ty} check --python ${lib.getExe python3} ${./serve.py}
    '';
  };
}
