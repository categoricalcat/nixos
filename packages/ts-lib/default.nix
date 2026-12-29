{ callPackage, lib }:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
in
mkTsPackage {
  pname = "ts-lib";
  includeTsLib = false;
  runtimeFiles = [
    "cli.ts"
    "credentials.ts"
    "fs.ts"
    "guards.ts"
    "http.ts"
    "json.ts"
    "outcome.ts"
    "package.json"
    "schema.ts"
    "strings.ts"
  ];
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    for file in cli.ts credentials.ts fs.ts guards.ts http.ts json.ts outcome.ts schema.ts strings.ts; do
      LIB_FILE="$out/lib/ts-lib/$file" node --input-type=module -e 'import { pathToFileURL } from "node:url"; await import(pathToFileURL(process.env["LIB_FILE"]).href);'
    done
    runHook postInstallCheck
  '';
  meta = {
    description = "Shared Effect-backed TypeScript utilities and Schema validators";
    license = lib.licenses.mit;
  };
}
