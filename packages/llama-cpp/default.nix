{
  lib,
  stdenv,
  upstream,
  backend,
}:
(upstream.packages.${stdenv.hostPlatform.system}.${backend}.override {
  llamaVersion = "unstable-${upstream.shortRev}";
  useWebUi = false;
}).overrideAttrs
  (old: {
    # Upstream still passes the UI derivation to mkDerivation with useWebUi off.
    webui = null;
    cmakeFlags = old.cmakeFlags ++ [
      (lib.cmakeFeature "LLAMA_BUILD_COMMIT" upstream.shortRev)
      # Keep runtime CPU dispatch for the different processors sharing this build.
      (lib.cmakeBool "GGML_CPU_ALL_VARIANTS" true)
      (lib.cmakeBool "GGML_BACKEND_DL" true)
      (lib.cmakeFeature "GGML_BACKEND_DIR" "${placeholder "out"}/bin")
    ];
  })
