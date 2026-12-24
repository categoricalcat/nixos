{
  self,
  inputs,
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
            presets = system: system.config.system.build.llamaCppPresetsFor;
          in
          pkgs.runCommand "check-llama-cpp-presets"
            {
              nativeBuildInputs = [
                pkgs.curl
                pkgs.python3
              ];
              server = lib.getExe' yifuwuqi.config.system.build.llamaCpp "llama-server";
              sourceRev = inputs.llama-cpp.shortRev;
            }
            ''
              export HOME="$TMPDIR" LLAMA_CACHE="$TMPDIR"
              python - <<'PY'
              import configparser, json, os, struct, subprocess

              version = subprocess.check_output([os.environ["server"], "--version"], stderr=subprocess.STDOUT, text=True)
              assert f"commit {os.environ['sourceRev']})" in version, version

              def query(path, cache=None):
                  suffix = "" if cache is None else "-" + os.path.basename(cache)
                  sock = os.path.basename(path) + suffix + ".sock"
                  env = os.environ if cache is None else os.environ | {"LLAMA_CACHE": cache}
                  with subprocess.Popen([os.environ["server"], "--host", sock, "--offline",
                                         "--no-models-autoload", "--no-ui", "--models-preset", path], env=env) as router:
                      try:
                          rows = json.loads(subprocess.check_output([
                              "curl", "-fs", "--retry", "5", "--retry-all-errors", "--retry-delay", "1",
                              "--max-time", "3", "--unix-socket", sock, "http://localhost/models"
                          ]))["data"]
                      finally:
                          router.terminate()
                  return {row["id"]: row for row in rows}

              def render(path):
                  result = configparser.ConfigParser()
                  for name, row in query(path).items():
                      assert row["status"]["value"] == "unloaded", name
                      result.read_string(row["status"]["preset"])
                  return result

              def check(base, trial, agent, rp, idle, cache, extra=()):
                  assert set(base.sections()) == {agent, rp, *extra}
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
              assert all("override-tensor" not in small[name] and "spec-type" not in small[name] for name in small.sections())
              assert set(small.sections()) - set(local.sections()) == (
                  {"qwen3.5-9b-" + s for s in ("Q4_K_M", "Q5_K_M", "nullpo-heretic", "gemma4-12b-qat")}
                  | {"starry-ocean-12b-uncensored-" + s for s in ("i1-Q4_K_M", "i1-Q5_K_M", "hauhau-qat")}
              )
              assert local["qwen3.5-9b"]["hf-repo"] == "llmfan46/Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF:Q6_K"
              assert local["starry-ocean-12b-uncensored"]["hf-repo"].endswith(":i1-Q6_K")
              assert small["qwen3.5-9b-Q4_K_M"]["hf-repo"].endswith(":Q4_K_M")
              assert small["qwen3.5-9b-nullpo-heretic"]["hf-repo"] == "mradermacher/Qwen3.5-9B-Heretic-ARA-v2-GGUF:Q6_K"
              assert small["qwen3.5-9b-gemma4-12b-qat"]["hf-repo"] == "OS-Software/gemma-4-12B-it-qat-q4_0-uncensored-heretic-v3-GGUF:Q4_0"
              assert small["qwen3.5-9b-gemma4-12b-qat"].getint("top-k") == 64
              assert small["starry-ocean-12b-uncensored-i1-Q4_K_M"]["hf-repo"].endswith(":i1-Q4_K_M")

              workstation = render("${presets yitaishi false}")
              mtp = render("${presets yitaishi true}")
              qwen = "qwen4-35b-a3b"
              muse = "muse-glimmer-1.5"
              check(workstation, mtp, qwen, "cyrogen-vesper-31b-uncensored", 900, 2048, (muse,))
              assert workstation[qwen]["load-mode"] == "mmap" and workstation[qwen]["lazy-mode"] == "on"
              assert workstation[qwen]["override-tensor"] == "per_layer_token_embd=CPU"
              assert workstation[qwen]["reasoning-effort"] == "xhigh"
              assert workstation[qwen].getint("ctx-size") == 98304
              assert workstation[qwen]["spec-type"] == "draft-mtp"
              assert workstation[qwen].getint("spec-draft-n-max") == 2
              assert workstation[muse]["hf-repo"] == "synthetic0x/Muse-Glimmer-1.5-30B-Heretic-GGUF:Q4_K_M"
              assert workstation[muse].getint("ctx-size") == 65536
              assert workstation[muse].getfloat("temperature") == 1 and workstation[muse].getfloat("top-p") == 0.95
              assert workstation[muse].getint("top-k") == 64 and workstation[muse].getfloat("min-p") == 0
              assert workstation[muse]["reasoning"] == "on" and workstation[muse]["reasoning-effort"] == "high"
              assert set(mtp.sections()) - set(workstation.sections()) == (
                  {qwen + s for s in ("-no-mtp", "-mtp3", "-qwen38-27b")}
                  | {"cyrogen-vesper-31b-uncensored-" + s for s in ("artemis", "dark-orthia")}
                  | {muse + s for s in ("-IQ4_XS", "-atomicchat", "-xylolabs")}
              )
              # Alternatives are other models: Qwen4's lookup-table and MTP flags must not leak in.
              assert not {"load-mode", "lazy-mode", "override-tensor", "spec-type", "spec-draft-n-max"} & set(mtp[qwen + "-qwen38-27b"])
              assert mtp[qwen + "-qwen38-27b"]["hf-repo"] == "0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF:RVN-Q4_K_M-multilingual"
              assert mtp[qwen + "-qwen38-27b"]["hf-file"] == "RVN-Q4_K_M-multilingual.gguf"
              assert mtp[qwen + "-qwen38-27b"].getint("ctx-size") == 65536
              assert dict(mtp[qwen + "-mtp3"]) == dict(workstation[qwen]) | {"spec-draft-n-max": "3"}
              assert dict(mtp[qwen + "-no-mtp"]) == {
                  k: v for k, v in workstation[qwen].items() if k not in ("spec-type", "spec-draft-n-max")
              }
              assert mtp[muse + "-IQ4_XS"]["hf-repo"] == "synthetic0x/Muse-Glimmer-1.5-30B-Heretic-GGUF:IQ4_XS"
              assert mtp[muse + "-atomicchat"]["hf-repo"] == "AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF:IQ4_XS"
              assert mtp[muse + "-xylolabs"]["hf-repo"] == "Xylolabs/Muse-Glimmer-1.5-30B-Uncensored-GGUF:Q4_K_M"

              # Verify hf-file selects RVN-Q4_K_M-multilingual.gguf over its -mtp sibling offline.
              def gguf(ctx):
                  def s(v):
                      b = v.encode()
                      return struct.pack("<Q", len(b)) + b
                  return (
                      b"GGUF" + struct.pack("<IQQ", 3, 0, 2)
                      + s("general.architecture") + struct.pack("<I", 8) + s("llama")
                      + s("llama.context_length") + struct.pack("<II", 4, ctx)
                  )

              def check_qwen38_cache(tag, files, expected_ctx):
                  cache = os.path.join(os.environ["TMPDIR"], "cache-" + tag)
                  commit = "0" * 40
                  repo_dir = os.path.join(cache, "models--0bserverx--Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF")
                  os.makedirs(os.path.join(repo_dir, "refs"))
                  snap = os.path.join(repo_dir, "snapshots", commit)
                  os.makedirs(snap)
                  with open(os.path.join(repo_dir, "refs", "main"), "w") as f:
                      f.write(commit)
                  for name, ctx in files:
                      with open(os.path.join(snap, name), "wb") as f:
                          f.write(gguf(ctx))
                  rows = query("${presets yitaishi true}", cache)
                  assert rows[qwen + "-qwen38-27b"].get("context_length") == expected_ctx

              mtp_file = ("RVN-Q4_K_M-multilingual-mtp.gguf", 4096)
              plain_file = ("RVN-Q4_K_M-multilingual.gguf", 16384)
              check_qwen38_cache("mtp-only", [mtp_file], None)
              check_qwen38_cache("mtp-first", [mtp_file, plain_file], 16384)
              check_qwen38_cache("plain-first", [plain_file, mtp_file], 16384)
              PY
              touch "$out"
            '';

        # Verify llama-cache-prune removes only unused model repos/files for the host's active presets.
        llama-cache-prune =
          let
            inherit (self.nixosConfigurations) yifuwuqi yitaishi;
            prune = system: trial: lib.getExe (system.config.system.build.llamaCppCachePruneFor trial);
          in
          pkgs.runCommand "check-llama-cache-prune"
            {
              nativeBuildInputs = [ pkgs.python3 ];
            }
            ''
              python - <<'PY'
              import os, subprocess

              def seed(path, dirs, files):
                  for d in dirs:
                      os.makedirs(os.path.join(path, d), exist_ok=True)
                  for f in files:
                      full = os.path.join(path, f)
                      os.makedirs(os.path.dirname(full), exist_ok=True)
                      with open(full, "w") as fh:
                          fh.write("x")

              def run(bin_path, cache, *args):
                  return subprocess.run(
                      [bin_path, *args],
                      env=os.environ | {"LLAMA_CACHE": cache},
                      text=True,
                      capture_output=True,
                  )

              yitaishi_base = "${prune yitaishi false}"
              yitaishi_trial = "${prune yitaishi true}"
              yifuwuqi_base = "${prune yifuwuqi false}"

              # 1. yitaishi (trial=false): invalid flag, dry-run, then --delete.
              c1 = os.path.join(os.environ["TMPDIR"], "c1")
              keep_dirs = [
                  "models--Kainxkitsune--Cyrogen-Vesper-31B",
                  "models--OS-Software--Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF",
                  "models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF",
                  ".locks",
                  ".cache/mesa",
              ]
              unused_dirs = [
                  "models--unsloth--Qwen4-35B-A3B-GGUF",
                  "models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF-old",
                  "models--llmfan46--Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF",
                  "models--AtomicChat--Muse-Glimmer-1.5-30B-Uncensored-GGUF",
              ]
              keep_files = [
                  ".locks/a.lock",
                  ".cache/mesa/shader",
                  "README.txt",
                  "Kainxkitsune_Cyrogen-Vesper-31B_Q4_K_M.gguf",
              ]
              unused_files = [
                  "unsloth_Qwen4-35B-A3B-GGUF_Q4.gguf",
                  "manifest=unsloth=Qwen4-35B-A3B-GGUF=Q4.json",
              ]
              seed(c1, keep_dirs + unused_dirs, keep_files + unused_files)
              before = set(os.listdir(c1))

              bad = run(yitaishi_base, c1, "--bogus")
              assert bad.returncode == 2, bad
              assert set(os.listdir(c1)) == before

              dry = run(yitaishi_base, c1)
              assert dry.returncode == 0, dry
              assert set(os.listdir(c1)) == before
              assert "skip       .locks" in dry.stdout
              assert "skip       .cache" in dry.stdout
              assert "skip       README.txt" in dry.stdout
              assert "keep       models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF" in dry.stdout
              assert "would rm   models--unsloth--Qwen4-35B-A3B-GGUF" in dry.stdout
              assert "would rm   models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF-old" in dry.stdout

              deleted = run(yitaishi_base, c1, "--delete")
              assert deleted.returncode == 0, deleted
              expected_c1 = {
                  "models--Kainxkitsune--Cyrogen-Vesper-31B",
                  "models--OS-Software--Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF",
                  "models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF",
                  "Kainxkitsune_Cyrogen-Vesper-31B_Q4_K_M.gguf",
                  ".locks",
                  ".cache",
                  "README.txt",
              }
              assert set(os.listdir(c1)) == expected_c1, os.listdir(c1)

              # 2. yitaishi (trial=true) preserves trialAlt repos while still pruning stale/other-host repos.
              c2 = os.path.join(os.environ["TMPDIR"], "c2")
              seed(c2, [
                  "models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF",
                  "models--AtomicChat--Muse-Glimmer-1.5-30B-Uncensored-GGUF",
                  "models--unsloth--Qwen4-35B-A3B-GGUF",
                  "models--llmfan46--Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF",
              ], [])
              r2 = run(yitaishi_trial, c2, "--delete")
              assert r2.returncode == 0, r2
              assert set(os.listdir(c2)) == {
                  "models--synthetic0x--Muse-Glimmer-1.5-30B-Heretic-GGUF",
                  "models--AtomicChat--Muse-Glimmer-1.5-30B-Uncensored-GGUF",
              }, os.listdir(c2)

              # 3. yifuwuqi (trial=false) keeps its two repos and prunes replaced unsloth Qwen3.5.
              c3 = os.path.join(os.environ["TMPDIR"], "c3")
              seed(c3, [
                  "models--llmfan46--Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF",
                  "models--mradermacher--G4-Starry-Ocean-12B-heretic-i1-GGUF",
                  "models--unsloth--Qwen3.5-9B-GGUF",
                  ".cache",
              ], [])
              r3 = run(yifuwuqi_base, c3, "--delete")
              assert r3.returncode == 0, r3
              assert set(os.listdir(c3)) == {
                  "models--llmfan46--Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF",
                  "models--mradermacher--G4-Starry-Ocean-12B-heretic-i1-GGUF",
                  ".cache",
              }, os.listdir(c3)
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
                    - model: muse-glimmer-1.5
                      provider: yitaishi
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
              const routes = [
                { provider: "local", id: "qwen3.5-9b", levels: ["off", "high"], wire: "boolean", omitted: false },
                { provider: "yitaishi", id: "muse-glimmer-1.5", levels: ["low", "medium", "high", "xhigh"], wire: "effort", omitted: undefined },
                { provider: "yitaishi", id: "qwen4-35b-a3b", levels: ["off", "low", "high", "xhigh"], wire: "effort", omitted: "off" },
              ];
              const capture = async (model, reasoning) => {
                let body;
                await streamSimple(model, { messages: [] }, {
                  apiKey: "unused",
                  ...(reasoning === undefined ? {} : { reasoning }),
                  onPayload(payload) { body = payload; throw new Error("stop before dispatch"); },
                  fetch: () => assert.fail("unexpected network call"),
                }).result();
                return body;
              };
              const byProvider = Object.fromEntries(
                Object.entries(providers).map(([provider, cfg]) => [
                  provider,
                  new Map(resolveRouteModels({ provider, ...cfg }).models.map((m) => [m.id, m])),
                ]),
              );
              for (const [provider, cfg] of Object.entries(providers)) {
                assert.equal(cfg.reasoning, "high", provider + " default reasoning");
                assert.deepEqual(
                  [...byProvider[provider].keys()].toSorted(),
                  routes.filter((r) => r.provider === provider).map((r) => r.id).toSorted(),
                );
              }
              for (const { provider, id, levels, wire, omitted } of routes) {
                const model = byProvider[provider].get(id);
                assert.ok(model, provider + "/" + id + " missing");
                assert.deepEqual(getSupportedThinkingLevels(model), levels);
                assert.ok(levels.includes(providers[provider].reasoning), provider + "/" + id + " missing default");

                const omittedBody = await capture(model, undefined);
                if (wire === "boolean") assert.equal(omittedBody.chat_template_kwargs.enable_thinking, omitted);
                else assert.equal(omittedBody.reasoning_effort, omitted);

                for (const level of levels) {
                  const body = await capture(model, level === "off" ? undefined : level);
                  if (wire === "boolean") assert.equal(body.chat_template_kwargs.enable_thinking, level !== "off");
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
