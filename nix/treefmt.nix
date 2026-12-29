# Shared formatter policy. Options merge if a consumer imports this module.
{ lib, ... }:
{
  perSystem =
    {
      config,
      pkgs,
      ...
    }:
    {
      treefmt = {
        projectRootFile = "flake.nix";
        package = pkgs.treefmt;
        # Registry-rendered fragments and nvfetcher outputs are machine-owned, so
        # formatters must not touch them.
        settings.excludes = [
          "docs/src/generated/*"
          "nix/sources/generated.*"
        ];
        programs = {
          deadnix = {
            enable = true;
            package = pkgs.deadnix;
            priority = 1;
          };
          nixf-diagnose = {
            enable = true;
            package = pkgs.nixf-diagnose;
            priority = 2;
          };
          statix = {
            enable = true;
            package = pkgs.statix;
            priority = 4;
          };
          nixfmt = {
            enable = true;
            package = pkgs.nixfmt;
            priority = 3;
          };
          # The zshrc stays deliberately unformatted:
          # shfmt/shellcheck support bash/POSIX only, not zsh.
          shfmt = {
            enable = true;
            indent_size = 2;
            priority = 2;
          };
          shellcheck = {
            enable = true;
            external-sources = true;
            source-path = ".";
            priority = 3;
          };
          mdformat = {
            enable = true;
            plugins = ps: [
              ps.mdformat-gfm
              ps.mdformat-frontmatter
              ps.mdformat-gfm-alerts
            ];
            settings.wrap = "keep";
          };
          yamlfmt = {
            enable = true;
            excludes = [ "secrets/secrets.yaml" ];
            # Default formatter deletes blank lines.
            settings.formatter.retain_line_breaks = true;
          };
          jsonfmt = {
            enable = true;
            # Vial layout files are JSON; include them alongside *.json.
            includes = [
              "*.json"
              "*.vil"
            ];
            excludes = [ "modules/services/observe/monitoring/dashboards/vendor/*" ];
          };
          taplo = {
            enable = true;
            settings.formatting.align_comments = false;
          };
          typstyle.enable = true;
          actionlint.enable = true;
          ruff-check = {
            enable = true;
            priority = 2;
            extendSelect = [
              "S"
              "B"
              "C90"
              "SIM"
              "UP"
            ];
          };
          ruff-format = {
            enable = true;
            priority = 1;
          };
          yamllint = {
            enable = true;
            settings.rules = {
              "document-start" = "disable";
              "line-length" = "disable";
            };
          };
          zizmor.enable = true;
          # mdformat owns Markdown; yamlfmt owns YAML. Prettier's defaults include both.
          prettier = {
            enable = true;
            includes = lib.mkForce [
              "*.css"
              "*.html"
              "*.js"
              "*.mjs"
              "*.ts"
            ];
          };
        };
        settings.formatter = {
          actionlint.options = [
            "-config-file"
            "${(pkgs.formats.yaml { }).generate "actionlint.yaml" {
              self-hosted-runner.labels = [ "native" ];
            }}"
            # Forgejo Actions accepts full repository URLs in `uses:`.
            "-ignore"
            ''specifying action "https://github\.com/''
          ];
          # Upstream statix program only runs `statix check`; wrap `fix` + `check` for treefmt.
          # Run after nixfmt (priority 3) so formatting completes even if statix check fails,
          # and re-run nixfmt before checking in case statix fix rewrote syntax.
          statix.command = lib.mkForce (
            pkgs.writeShellApplication {
              name = "statix-fix";
              runtimeInputs = [
                pkgs.nixfmt
                pkgs.statix
              ];
              text = ''
                for file in "$@"; do
                  statix fix "$file"
                done
                nixfmt "$@"
                rc=0
                for file in "$@"; do
                  statix check "$file" || rc=1
                done
                exit "$rc"
              '';
            }
          );
          # Same rules as the `ast-grep` check; check-only, after the Nix fixers.
          ast-grep = {
            command = lib.getExe pkgs.ast-grep;
            options = [
              "scan"
              "--config"
              "nix/ast-grep/sgconfig.yml"
              "--error"
            ];
            includes = [ "*.nix" ];
            priority = 5;
          };
          shellharden = {
            command = lib.getExe pkgs.shellharden;
            options = [ "--replace" ];
            includes = [ "*.sh" ];
            excludes = [ ".envrc" ];
            priority = 1;
          };
          # After Prettier (priority 0). ESLint's `curly` autofix inserts braces
          # without Prettier's indentation, so run Prettier once after fixing
          # and re-check with ESLint to converge in a single `nix fmt` pass.
          eslint = {
            command = lib.getExe (
              pkgs.writeShellApplication {
                name = "eslint-fix";
                runtimeInputs = [
                  config.packages.eslint-env
                  pkgs.prettier
                ];
                text = ''
                  rc=0
                  eslint --fix "$@" || rc=$?
                  [ "$rc" -le 1 ] || exit "$rc"
                  prettier --write "$@"
                  eslint --fix "$@"
                '';
              }
            );
            includes = [
              "*.js"
              "*.mjs"
              "*.ts"
            ];
            priority = 1;
          };
          zizmor.includes = lib.mkForce [
            ".forgejo/workflows/*.yml"
            ".forgejo/workflows/*.yaml"
          ];
        };
      };
    };
}
