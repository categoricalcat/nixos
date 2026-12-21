{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule {
  pname = "adguard-exporter";
  version = "1.3.0-unstable-2026-12-19";

  src = fetchFromGitHub {
    owner = "znand-dev";
    repo = "adguardexporter";
    rev = "dae058ed632d65b8adcc6d5abc7fe1ead721b8d7";
    hash = "sha256-Cq2AlgRxDmGb/mDbCuZ372O1YsKFXk03wFWvY19PePs=";
  };

  vendorHash = "sha256-js6xO/Sv42saeq2W7MWt7q0As6BvjglgothrT/Fv47E=";

  strictDeps = true;

  meta = {
    description = "Prometheus exporter for AdGuard Home DNS statistics";
    homepage = "https://github.com/znand-dev/adguardexporter";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
