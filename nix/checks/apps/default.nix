{
  self,
  lib,
  ...
}:
{
  imports = [
    ../../../packages/ai-policies/check.nix
  ];

  perSystem =
    { pkgs, ... }:
    {
      checks = {
        # A3: the ai-gate behavior matrix.
        ai-gate = pkgs.runCommand "check-ai-gate" { } ''
          bash ${../../../modules/services/identity/ssh/scripts/ai-gate-test.sh} ${../../../modules/services/identity/ssh/scripts/ai-gate.sh}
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
              bash ${../../../modules/services/ingress/mtls/interop-test.sh} \
                ${lib.getExe edge} \
                ${lib.getExe central.vector.package} \
                ${lib.getExe central.prometheus.package}
              touch "$out"
            '';

        # Exercise the pinned router's INI parser without a GPU, model downloads or inference.
        llama-cpp-presets =
          let
            inherit (self.nixosConfigurations) yifuwuqi yitaishi;
            presets =
              system: enabled:
              if system.config.services.llama-cpp-node.enableTrialPresets == enabled then
                system.config.system.build.llamaCppPresets
              else
                (system.extendModules {
                  modules = [ { services.llama-cpp-node.enableTrialPresets = lib.mkForce enabled; } ];
                }).config.system.build.llamaCppPresets;
          in
          pkgs.runCommand "check-llama-cpp-presets"
            {
              nativeBuildInputs = [
                pkgs.curl
                pkgs.python3
              ];
              server = lib.getExe' yifuwuqi.config.system.build.llamaCpp "llama-server";
            }
            ''
              export HOME="$TMPDIR" LLAMA_CACHE="$TMPDIR"
              python - <<'PY'
              import configparser, json, os, subprocess

              def render(path):
                  sock = os.path.basename(path) + ".sock"
                  with subprocess.Popen([os.environ["server"], "--host", sock, "--offline",
                                         "--no-models-autoload", "--no-ui", "--models-preset", path]) as router:
                      try:
                          rows = json.loads(subprocess.check_output([
                              "curl", "-fs", "--retry", "5", "--retry-all-errors", "--retry-delay", "1",
                              "--max-time", "3", "--unix-socket", sock, "http://localhost/models"
                          ]))["data"]
                      finally:
                          router.terminate()
                  result = configparser.ConfigParser()
                  for row in rows:
                      assert row["status"]["value"] == "unloaded", row["id"]
                      result.read_string(row["status"]["preset"])
                  return result

              def check(base, trial, agent, rp, idle, cache):
                  assert set(base.sections()) == {agent, rp}
                  for name in base.sections():
                      assert dict(base[name]) == dict(trial[name])
                      assert base[name].getint("sleep-idle-seconds") == idle
                      assert base[name].getint("cache-ram") == cache
                      assert base[name]["fit"] == "off"
                  assert base[agent].getfloat("temperature") == 1 and base[agent].getfloat("top-p") == 0.95
                  assert base[agent].getint("top-k") == 20 and base[agent].getfloat("min-p") == 0
                  for name in trial.sections():
                      assert "chat-template-kwargs" not in trial[name] and not name.endswith("-no-kwargs")
                      if name.startswith(rp):
                          assert trial[name]["reasoning"] == "off" and trial[name]["reasoning-budget"] == "0"
                          assert "spec-type" not in trial[name]

              local = render("${presets yifuwuqi false}")
              small = render("${presets yifuwuqi true}")
              check(local, small, "qwen3.5-9b", "starry-ocean-12b-uncensored", 300, 512)
              mtp9 = "qwen3.5-9b-mtp"
              assert all("override-tensor" not in small[name] and ("spec-type" not in small[name] or name == mtp9) for name in small.sections())
              assert small[mtp9]["spec-type"] == "draft-mtp" and small[mtp9].getint("spec-draft-n-max") == 2
              assert set(small.sections()) - set(local.sections()) == (
                  {"qwen3.5-9b-" + s for s in ("UD-Q4_K_XL", "Q4_K_M", "UD-Q5_K_XL", "mtp", "gemma4-12b-qat")}
                  | {"starry-ocean-12b-uncensored-" + s for s in ("i1-Q4_K_M", "i1-Q5_K_M", "hauhau-qat")}
              )
              assert local["qwen3.5-9b"]["hf-repo"].endswith(":Q6_K")
              assert local["starry-ocean-12b-uncensored"]["hf-repo"].endswith(":i1-Q6_K")
              assert small["qwen3.5-9b-UD-Q4_K_XL"]["hf-repo"].endswith(":UD-Q4_K_XL")
              assert small["starry-ocean-12b-uncensored-i1-Q4_K_M"]["hf-repo"].endswith(":i1-Q4_K_M")

              workstation = render("${presets yitaishi false}")
              mtp = render("${presets yitaishi true}")
              qwen = "qwen4-35b-a3b"
              check(workstation, mtp, qwen, "cyrogen-vesper-31b-uncensored", 900, 2048)
              assert workstation[qwen]["load-mode"] == "mmap" and workstation[qwen]["lazy-mode"] == "on"
              assert workstation[qwen]["override-tensor"] == "per_layer_token_embd=CPU"
              assert workstation[qwen]["reasoning-effort"] == "xhigh"
              assert workstation[qwen].getint("ctx-size") == 98304
              assert workstation[qwen]["spec-type"] == "draft-mtp"
              assert workstation[qwen].getint("spec-draft-n-max") == 2
              assert set(mtp.sections()) - set(workstation.sections()) == (
                  {qwen + s for s in ("-no-mtp", "-mtp3", "-qwen38-27b")}
                  | {"cyrogen-vesper-31b-uncensored-" + s for s in ("artemis", "dark-orthia")}
              )
              # Alternatives are other models: Qwen4's lookup-table and MTP flags must not leak in.
              assert not {"load-mode", "lazy-mode", "override-tensor", "spec-type", "spec-draft-n-max"} & set(mtp[qwen + "-qwen38-27b"])
              assert dict(mtp[qwen + "-mtp3"]) == dict(workstation[qwen]) | {"spec-draft-n-max": "3"}
              assert dict(mtp[qwen + "-no-mtp"]) == {
                  k: v for k, v in workstation[qwen].items() if k not in ("spec-type", "spec-draft-n-max")
              }
              PY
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
            inherit (yifuwuqiSt.config.yi.services.sillytavern) tools;
            checks = "${tools}/lib/sillytavern";
          in
          pkgs.runCommand "check-sillytavern-settings-overlay"
            {
              inherit (yifuwuqiSt.config.systemd.services.sillytavern.environment)
                YI_SILLYTAVERN_LLAMA_ROUTES
                ;
              nativeBuildInputs = [
                pkgs.nodejs_26
              ];
            }
            ''
              for overlay in ${settingsOverlay.file} ${baseline.config.yi.services.sillytavern.settingsOverlay.file}; do
                node ${checks}/settings-overlay.check.ts \
                  ${lib.getExe' tools "sillytavern-settings-overlay"} ${stDefaultSettings} "$overlay"
              done
              node ${checks}/community-preset.check.ts \
                ${lib.escapeShellArg settingsOverlay.communityBase} \
                ${lib.escapeShellArg settingsOverlay.communityBias} ${settingsOverlay.file} ${settingsOverlay.presets} ${presets}
              node ${checks}/logit-bias.check.ts ${stRoot} ${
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
                pkgs.nodejs_26
              ];
            }
            ''
              node ${themeFont.package}/lib/sillytavern/theme-font.check.ts \
                ${lib.getExe' themeFont.package "sillytavern-theme-font"} \
                ${themeFont.file}
              touch "$out"
            '';

        dsh-auto-continue =
          let
            src = lib.fileset.toSource {
              root = ../../../modules/services/ai/dsh;
              fileset = lib.fileset.unions [
                ../../../modules/services/ai/dsh/auto-continue-max-tokens.mjs
                ../../../modules/services/ai/dsh/auto-continue-max-tokens.test.mjs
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
        # Both disable the built-in Web provider rows and host `tool-web`.
        dsh-patch-compose =
          let
            yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
            patch = yifuwuqiCfg.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source;
            dshRoot = "${pkgs.deepseek-harness}/libexec/dsh";
            adapter = "${dshRoot}/packages/llm/llm-pi-ai";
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
                  model: qwen3.5-9b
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
                    - model: qwen3.5-9b
                      provider: local
                    - model: qwen4-35b-a3b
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

              # Check the wire body, not just the menu: qwen-chat-template collapses all enabled levels.
              extract_row llm-pi-ai web.yml >providers.yml
              ${lib.getExe pkgs.nodejs_24} --input-type=module <<'JS'
              import assert from "node:assert/strict";
              import { readFileSync } from "node:fs";
              import { load } from "${dshRoot}/node_modules/js-yaml/dist/js-yaml.mjs";
              import { resolveRouteModels } from "${adapter}/src/catalog.ts";
              import { getSupportedThinkingLevels } from "${adapter}/src/models.ts";
              import { streamSimple } from "${adapter}/node_modules/@earendil-works/pi-ai/dist/api/openai-completions.js";

              const [{ config: { providers } }] = load(readFileSync("providers.yml", "utf8"));
              assert.equal(providers.yitaishi.reasoning, "xhigh");
              for (const [provider, levels] of Object.entries({ local: ["off", "high"], yitaishi: ["off", "low", "high", "xhigh"] })) {
                const [model] = resolveRouteModels({ provider, ...providers[provider] }).models;
                assert.deepEqual(getSupportedThinkingLevels(model), levels);
                for (const level of levels) {
                  let body;
                  await streamSimple(model, { messages: [] }, {
                    apiKey: "unused",
                    reasoning: level === "off" ? undefined : level,
                    onPayload(payload) { body = payload; throw new Error("stop before dispatch"); },
                    fetch: () => assert.fail("unexpected network call"),
                  }).result();
                  if (provider === "local") assert.equal(body.chat_template_kwargs.enable_thinking, level !== "off");
                  else assert.equal(body.reasoning_effort, level);
                }
              }
              JS

              HOME="$TMPDIR/headless-home" ${lib.getExe autoMaintenanceDsh} \
                --dump-config >headless.yml 2>headless.err
              check_no_stderr headless.err
              extract_row session-title-llm headless.yml | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
              extract_row llm-pi-ai headless.yml | awk '/^      local:$/ { loc=1 } /^      yitaishi:$/ { rem=1 } END { exit !(loc && !rem) }'

              for row in web-search-deepseek web-deepseek-api web-fetch-http tool-web; do
                for dump in web.yml headless.yml; do
                  extract_row "$row" "$dump" | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
                done
              done

              touch "$out"
            '';
      };
    };
}
