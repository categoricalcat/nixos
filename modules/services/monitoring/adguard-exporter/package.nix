{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule {
  pname = "adguard-exporter";
  version = "1.3.0-unstable-2026-12-09";

  src = fetchFromGitHub {
    owner = "znand-dev";
    repo = "adguardexporter";
    rev = "42b7ee5bbd88d658c8b513523b16e039817b93ff";
    hash = "sha256-UlRPnKjbs37DyN/biq4HricdWlt9YUrcrEYlJU02oTQ=";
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
