{
  lib,
  buildGoModule,
  fetchFromGitHub,
  pkg-config,
  fprintd,
  writeShellApplication,
}:

buildGoModule {
  pname = "tpm-fido2";
  version = "0.2.0-unstable-2027-01-02";

  src = fetchFromGitHub {
    owner = "mc256";
    repo = "tpm-fido2-thinkpad-linux";
    rev = "bad85a0e23138bc04fd7acace83e3926343d8a49";
    hash = "sha256-WlJqDQOShtdsxFY0PwOck92vri5lCF4z8qzZnIeYpN8=";
  };

  vendorHash = "sha256-Q/FapUvEW/i7acfIPtlJqlTQ4/LKCeUJa3gU7xMX/C4=";

  strictDeps = true;

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ fprintd ];

  # The sandbox has no /bin/true. The test symlinks it under other names, which
  # multi-call coreutils would reject, so use a script.
  preCheck = ''
    substituteInPlace ctap2/makecredential_test.go \
      --replace-fail '/bin/true' '${
        lib.getExe (writeShellApplication {
          name = "true";
          text = "exit 0";
        })
      }'
  '';

  meta = {
    description = "Virtual FIDO2 security key using TPM and Fingerprint";
    homepage = "https://github.com/mc256/tpm-fido2-thinkpad-linux";
    license = lib.licenses.mit;
    mainProgram = "tpm-fido";
    platforms = lib.platforms.linux;
  };
}
