{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule {
  pname = "adguard-exporter";
  version = "1.3.0-unstable-2026-12-23";

  src = fetchFromGitHub {
    owner = "znand-dev";
    repo = "adguardexporter";
    rev = "5b0b3f3c8e455d6d5901c53edebac6676c606415";
    hash = "sha256-p6zfRAx4VdKbH+rqZnd7+RrDo0orNJqJC7D+UV7avWQ=";
  };

  vendorHash = "sha256-DYoGWB7b705YPyZjnujwheGt7KybC04rB+DgeVBTYtU=";

  strictDeps = true;

  meta = {
    description = "Prometheus exporter for AdGuard Home DNS statistics";
    homepage = "https://github.com/znand-dev/adguardexporter";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
