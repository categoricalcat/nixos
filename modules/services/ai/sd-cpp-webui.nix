{
  lib,
  stdenvNoCC,
  stable-diffusion-cpp,
  nodejs_26,
  pnpm_10,
  pnpmConfigHook,
  fetchPnpmDeps,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "sdcpp-webui";
  inherit (stable-diffusion-cpp) version;

  src = stable-diffusion-cpp.src + "/examples/server/frontend";

  strictDeps = true;

  nativeBuildInputs = [
    nodejs_26
    pnpm_10
    pnpmConfigHook
  ];

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_10;
    fetcherVersion = 4;
    hash = "sha256-JCoPMXjA0mA16EEyXTi4y18jcTeylAzEEuZScTOh/RA=";
  };

  buildPhase = ''
    runHook preBuild
    pnpm build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm444 dist/index.html "$out/index.html"
    runHook postInstall
  '';

  meta = {
    description = "Web interface for stable-diffusion.cpp";
    homepage = "https://github.com/leejet/stable-diffusion.cpp/tree/master/examples/server/frontend";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
})
