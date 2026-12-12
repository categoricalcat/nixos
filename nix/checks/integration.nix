{
  self,
  inputs,
  lib,
  ...
}:
{
  perSystem = { pkgs, ... }: {
    checks = {
      # VM test (impermanence plan, Decision 8): boots the yirukou
      # tmpfs-root + /persist layout with its initrd-critical binds and
      # reboots twice, proving mount ordering, canary persistence, modes
      # and machine-id stability before the router is ever touched. The
      # impermanence module rides the host's mkNixosHost wiring, so the
      # test receives it explicitly.
      yirukou-storage = pkgs.testers.runNixOSTest (
        import ../../hosts/yirukou/storage/test.nix {
          inherit (inputs) impermanence;
        }
      );

      # A3: the ai-gate behavior matrix (modules/services/ssh/scripts/).
      ai-gate = pkgs.runCommand "check-ai-gate" { } ''
        bash ${../../modules/services/ssh/scripts/ai-gate-test.sh} ${../../modules/services/ssh/scripts/ai-gate.sh}
        touch "$out"
      '';

      # Plan Stage 5b/5c: ML-DSA-87 mTLS interop matrix, frozen example-tested
      # against the locked runtimes. The prometheus leg asserts the CURRENT
      # upstream block (go1.27 omits ML-DSA from signature_algorithms_cert,
      # go.dev/issue/82536) — it flips to failing the moment Go fixes it,
      # re-triggering the Stage 5c PQ CA cutover.
      pq-mtls-interop =
        let
          edge = self.nixosConfigurations.yirukou.config.services.nginx.package;
          central = self.nixosConfigurations.yifuwuqi.config.services;
        in
        pkgs.runCommand "check-pq-mtls-interop"
          {
            nativeBuildInputs = with pkgs; [
              openssl
              curl
              jq
              gnugrep
            ];
          }
          ''
            bash ${../../modules/services/mtls/interop-test.sh} \
              ${lib.getExe edge} \
              ${lib.getExe central.vector.package} \
              ${lib.getExe central.prometheus.package}
            touch "$out"
          '';

      sillytavern-settings-overlay =
        let
          yifuwuqiSt = self.nixosConfigurations.yifuwuqi;
          inherit (yifuwuqiSt.config.yi.services.sillytavern) package settingsOverlay;
          baseline = yifuwuqiSt.extendModules {
            modules = [ { yi.services.sillytavern.presetBase = lib.mkForce null; } ];
          };
          inherit (baseline.config.yi.services.sillytavern.settingsOverlay) presets;
          stRoot = "${package}/lib/node_modules/sillytavern";
          stDefaultSettings = "${stRoot}/default/content/settings.json";
          stTests = ../../modules/services/ai/sillytavern;
        in
        pkgs.runCommand "check-sillytavern-settings-overlay"
          {
            inherit (yifuwuqiSt.config.systemd.services.sillytavern.environment)
              YI_SILLYTAVERN_LLAMA_ROUTES
              ;
            nativeBuildInputs = [
              pkgs.diffutils
              pkgs.jq
              pkgs.nodejs
            ];
          }
          ''
            for overlay in ${settingsOverlay.file} ${baseline.config.yi.services.sillytavern.settingsOverlay.file}; do
              bash ${stTests + "/settings-overlay-test.sh"} \
                ${lib.getExe settingsOverlay.package} ${stDefaultSettings} "$overlay"
            done
            bash ${stTests + "/community-preset-test.sh"} \
              ${stTests + "/community-preset.jq"} ${lib.escapeShellArg settingsOverlay.communityBase} \
              ${lib.escapeShellArg settingsOverlay.communityBias} ${settingsOverlay.file} ${settingsOverlay.presets} ${presets}
            node ${stTests + "/logit-bias-test.mjs"} ${stRoot} ${
              (pkgs.formats.yaml { }).generate "sillytavern-check-config.yaml"
                yifuwuqiSt.config.yi.services.sillytavern.config
            } ${settingsOverlay.file}
            touch "$out"
          '';

      sillytavern-theme-font =
        let
          inherit (self.nixosConfigurations.yifuwuqi.config.yi.services.sillytavern) themeFont;
        in
        pkgs.runCommand "check-sillytavern-theme-font"
          {
            nativeBuildInputs = [
              pkgs.diffutils
              pkgs.gawk
            ];
          }
          ''
            bash ${../../modules/services/ai/sillytavern/theme-font-test.sh} \
              ${lib.getExe themeFont.package} \
              ${themeFont.file}
            touch "$out"
          '';

      dsh-auto-continue =
        let
          src = lib.fileset.toSource {
            root = ../../modules/services/dsh;
            fileset = lib.fileset.unions [
              ../../modules/services/dsh/auto-continue-max-tokens.mjs
              ../../modules/services/dsh/auto-continue-max-tokens.test.mjs
            ];
          };
        in
        pkgs.runCommand "check-dsh-auto-continue"
          {
            nativeBuildInputs = [ pkgs.nodejs_26 ];
          }
          ''
            node --test ${src}/auto-continue-max-tokens.test.mjs
            touch "$out"
          '';

      # Verify both DSH patch consumers on yifuwuqi compose without `not found`
      # warnings on stderr:
      # 1. Home Manager `.dsh/cordis.patch.yml` into `--profile web` (emitting
      #    both cross-GPU offload rows: `session-title-llm` and
      #    `subagent-model-selection-settings`).
      # 2. `auto-maintenance-dsh` into `--profile headless` (`localOnly = true`:
      #    `session-title-llm` disabled, `local` present, `yitaishi` absent).
      dsh-patch-compose =
        let
          yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
          patch = yifuwuqiCfg.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source;
          autoMaintenanceDsh =
            lib.findFirst (p: lib.getName p == "auto-maintenance-dsh")
              (throw "dsh-patch-compose: auto-maintenance-dsh missing from yifuwuqi runner hostPackages")
              yifuwuqiCfg.services.forgejo-runner.instances.yifuwuqi.hostPackages;
          expectedTitle = pkgs.writeText "expected-session-title-llm.yml" ''
            - id: session-title-llm
              name: '@deepseek-ai/dsh-session-title-first-prompt-llm'
              config:
                maxInputBytes: 4096
                maxOutputTokens: 4096
                model: ornith-1.5-9b-uncensored
                provider: local
                targetCjkCharacters: 10
                targetWords: 5
                timeoutMs: 60000
          '';
          expectedSubagent = pkgs.writeText "expected-subagent-model-selection-settings.yml" ''
            - id: subagent-model-selection-settings
              name: '@deepseek-ai/dsh-tool-subagent/model-selection-settings'
              config:
                allowedModels:
                  - model: ornith-1.5-9b-uncensored
                    provider: local
                  - model: smaug-27b-uncensored
                    provider: yitaishi
                enabled: true
          '';
        in
        pkgs.runCommand "check-dsh-patch-compose"
          {
            nativeBuildInputs = [
              pkgs.diffutils
              pkgs.gawk
            ];
          }
          ''
            extract_row() {
              awk -v target="- id: $1" '$0 == target { p=1; print; next } /^(- |# )/ { p=0 } p' "$2"
            }
            check_no_stderr() {
              if [ -s "$1" ]; then
                cat "$1" >&2
                exit 1
              fi
            }

            mkdir -p "$TMPDIR/web-home" "$TMPDIR/headless-home"
            HOME="$TMPDIR/web-home" ${lib.getExe pkgs.deepseek-harness} \
              --profile web --patch ${patch} --dump-config >web.yml 2>web.err
            check_no_stderr web.err
            extract_row session-title-llm web.yml >title.yml
            extract_row subagent-model-selection-settings web.yml >subagent.yml
            diff -u ${expectedTitle} title.yml
            diff -u ${expectedSubagent} subagent.yml

            HOME="$TMPDIR/headless-home" ${lib.getExe autoMaintenanceDsh} \
              --dump-config >headless.yml 2>headless.err
            check_no_stderr headless.err
            extract_row session-title-llm headless.yml | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
            extract_row llm-pi-ai headless.yml | awk '/^      local:$/ { loc=1 } /^      yitaishi:$/ { rem=1 } END { exit !(loc && !rem) }'

            touch "$out"
          '';
    };
  };
}
