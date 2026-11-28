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
        # Registry-rendered fragments are machine-owned (docs/generate.nix);
        # the docs-registry-sync check keeps them byte-identical to the
        # renderer, so human formatters must not touch them.
        settings.excludes = [ "docs/src/generated/*" ];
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
            priority = 3;
          };
          nixfmt = {
            enable = true;
            package = pkgs.nixfmt;
            priority = 4;
          };
          # users/assets/dotfiles/zshrc stays deliberately unformatted:
          # shfmt/shellcheck support bash/POSIX only, not zsh.
          shfmt = {
            enable = true;
            indent_size = 2;
            priority = 2;
          };
          shellcheck = {
            enable = true;
            # Info-level checks are advisory notes (e.g. SC2016/SC2029 on ssh
            # remote-script quoting); gate on actionable findings only.
            severity = "warning";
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
            # modules/keyboard/vial.vil is JSON; appended to the default *.json.
            includes = [ "*.vil" ];
            excludes = [ "modules/services/monitoring/dashboards/vendor/*" ];
          };
          taplo = {
            enable = true;
            settings.formatting.align_comments = false;
          };
          actionlint.enable = true;
          ruff-check = {
            enable = true;
            priority = 1;
          };
          ruff-format = {
            enable = true;
            priority = 2;
          };
          # mdformat owns Markdown; yamlfmt owns YAML. Prettier's defaults include both.
          prettier = {
            enable = true;
            includes = lib.mkForce [
              "*.css"
              "*.html"
              "*.js"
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
          statix.command = lib.mkForce (
            pkgs.writeShellApplication {
              name = "statix-fix";
              runtimeInputs = [ pkgs.statix ];
              text = ''
                for file in "$@"; do
                  statix fix "$file"
                  statix check "$file"
                done
              '';
            }
          );
          shellharden = {
            command = lib.getExe pkgs.shellharden;
            options = [ "--replace" ];
            includes = [ "*.sh" ];
            excludes = [ ".envrc" ];
            priority = 1;
          };
          # After Prettier (priority 0). `nix fmt` applies every auto-fix;
          # a remaining eslint error fails the format, same as the check.
          eslint = {
            command = lib.getExe config.packages.eslint-env;
            options = [ "--fix" ];
            includes = [
              "*.js"
              "*.ts"
            ];
            priority = 1;
          };
        };
      };
    };
}
