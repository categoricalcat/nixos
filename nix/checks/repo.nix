{ self, lib, ... }:
let
  nixFiles = lib.fileset.fileFilter (file: file.hasExt "nix") ../../.;
in
{
  perSystem = { config, pkgs, ... }: {
    checks = {
      # Scan the tracked flake tree for leaked secrets (pre-commit's gitleaks
      # hook scans only staged diffs on local commits).
      secrets-leak = pkgs.runCommand "check-secrets-leak" { } ''
        ${lib.getExe pkgs.gitleaks} dir --no-banner --redact ${self}
        touch "$out"
      '';

      stylelint =
        let
          config = pkgs.writeText "stylelint.json" (
            builtins.toJSON {
              rules = {
                "block-no-empty" = true;
                "color-no-invalid-hex" = true;
                "declaration-block-no-duplicate-properties" = true;
                "declaration-block-no-shorthand-property-overrides" = true;
                "font-family-no-duplicate-names" = true;
                "no-duplicate-selectors" = true;
                "no-invalid-double-slash-comments" = true;
                "property-no-unknown" = true;
                "selector-pseudo-element-no-unknown" = true;
                "unit-no-unknown" = true;
              };
            }
          );
        in
        pkgs.runCommand "check-stylelint"
          {
            nativeBuildInputs = [ pkgs.stylelint ];
          }
          ''
            stylelint --config ${config} ${../../packages/zero-parades/src/web/style.css}
            touch "$out"
          '';

      ast-grep =
        let
          src = lib.fileset.toSource {
            root = ../../.;
            fileset = lib.fileset.unions [
              ../ast-grep
              nixFiles
            ];
          };
        in
        pkgs.runCommand "check-ast-grep"
          {
            nativeBuildInputs = [ pkgs.ast-grep ];
          }
          ''
            cd ${src}
            ast-grep scan --config nix/ast-grep/sgconfig.yml --error .
            touch "$out"
          '';

      hash-registry-coverage =
        let
          src = lib.fileset.toSource {
            root = ../../.;
            fileset = nixFiles;
          };
        in
        pkgs.runCommand "check-hash-registry-coverage" { } ''
          ${lib.getExe config.packages.update-hashes} --check-coverage --repo ${src}
          touch "$out"
        '';
    };
  };
}
