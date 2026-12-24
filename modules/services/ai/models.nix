# Declarative local LLM and diffusion model registry.
#
# Sized for Q8_0 KV cache (34/32 B/elem) on each host's Vulkan device:
#   - yifuwuqi: Radeon 680M APU (4 GiB carved VRAM + 9.65 GiB GTT out of 19.3 GiB RAM)
#     -> Starry Ocean 12B (~9.11 GiB i1-Q6_K weights, 9786021504 B + ~0.4 GiB
#        32k Q8 KV cache via 8 global-attention layers plus the fixed 1024-token
#        cache for its 40 sliding-window layers)
#     -> Qwen3.5 9B Ultra-Uncensored-Heretic (Q6_K, 7.36 GB download; uncensored Heretic build)
#     -> Gemma 4 12B QAT heretic v3 (6.26 GiB Q4_0 trial alt)
#   - yitaishi: Radeon RX 7900 XTX (24 GiB GDDR6)
#     -> Qwen4-35B-A3B uncensored Heretic v3 (OS-Software UD-IQ4_XS, 20.52 GB
#        main + 11.52 GB lookup table mapped on demand, not pinned in the
#        workstation's 32 GiB RAM)
#     -> Muse Glimmer 1.5 Heretic (synthetic0x Q4_K_M, 15.77 GiB, 64K text-only)
#     -> Cyrogen Vesper 31B (~17.40 GiB Q4_K_M imatrix weights + ~1.74 GiB
#        64k Q8 KV cache via 10 global-attention layers with shared K=V plus
#        fixed 1024-token cache for its 50 sliding-window layers; ~3.07 GiB
#        upper bound if K/V unshared)
#     -> NoobAI-XL Vpred 1.0 (6.62 GiB fp16 checkpoint incl. CLIP-L/G, + SDXL
#        VAE; shares the card with the LLM router)
{ lib }:
let
  inherit (import ../../addresses.nix) hosts;

  defaultModelIds = {
    opencodeResearch = "qwen3.5-9b";
    workstationAgent = "qwen4-35b-a3b";
    sillytavern = "starry-ocean-12b-uncensored";
  };

  llamaProviders =
    lib.mapAttrs
      (
        host: name:
        let
          addr = if host == "yifuwuqi" then "127.0.0.1" else hosts.${host}.network.vpn.ipv4.host;
        in
        {
          id = if host == "yifuwuqi" then "local" else host;
          inherit name;
          baseURL = "http://${addr}:${toString hosts.${host}.services.llama-cpp.port}/v1";
        }
      )
      {
        yifuwuqi = "Local (yifuwuqi)";
        yitaishi = "Workstation (yitaishi)";
      };

  qwenSampler = {
    temperature = 1.0;
    topP = 0.95;
    topK = 20;
    minP = 0.0;
  };
  roleplaySampler = {
    topK = 0;
    minP = 0.05;
  };

  models = {
    ${defaultModelIds.opencodeResearch} = {
      targetHost = "yifuwuqi";
      # Qwen3.5 9B Ultra-Uncensored-Heretic (Heretic v1.2 ARA over the official
      # 9B base), Q6_K GGUF. Same Qwen template/tools/thinking and 64K budget
      # as the censored base; 4/100 refusals and KL 0.0241 per the card's run.
      # MTP is not included by this GGUF.
      tools = true;
      reasoning = true;
      contextLength = 65536;
      sampler = qwenSampler;
      llamaCpp = {
        hfRepo = "llmfan46/Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF";
        quant = "Q6_K";
        trialQuants = [
          "Q4_K_M"
          "Q5_K_M"
        ];
        # Latest direct-base Heretic v2.2 ARA build (NullpoLab), Q6_K; low
        # adoption and unverified tool calls, so trial-only.
        trialAlts.nullpo-heretic = {
          hfRepo = "mradermacher/Qwen3.5-9B-Heretic-ARA-v2-GGUF";
          quant = "Q6_K";
        };
        # Gemma 4 12B QAT heretic v3, 6.26 GiB Q4_0; uncensored replacement for
        # the stock Gemma 4 QAT alt. Gemma card samples top-k=64.
        trialAlts.gemma4-12b-qat = {
          hfRepo = "OS-Software/gemma-4-12B-it-qat-q4_0-uncensored-heretic-v3-GGUF";
          quant = "Q4_0";
          args.top-k = 64;
        };
      };
    };

    ${defaultModelIds.sillytavern} = {
      targetHost = "yifuwuqi";
      # Gemma 4 storytelling/RP merge with row-norm-preserving Heretic ARA.
      tools = false;
      reasoning = false;
      reasoningBudget = 0;
      contextLength = 32768;
      sampler = roleplaySampler // {
        temperature = 0.9;
        topP = 1.0;
      };
      llamaCpp = {
        hfRepo = "mradermacher/G4-Starry-Ocean-12B-heretic-i1-GGUF";
        quant = "i1-Q6_K";
        trialQuants = [
          "i1-Q4_K_M"
          "i1-Q5_K_M"
        ];
        # Gemma 4 12B QAT, 7.38 GB Q4_K_M, license: gemma. Sampling is the
        # card's recommendation; its MTP drafter file is not wired.
        trialAlts.hauhau-qat = {
          hfRepo = "HauhauCS/Gemma4-12B-QAT-Uncensored-HauhauCS-Balanced";
          quant = "Q4_K_M";
          args = {
            temp = 0.6;
            top-p = 0.9;
            top-k = 64;
            min-p = 0.05;
            repeat-penalty = 1.1;
          };
        };
      };
    };

    "cyrogen-vesper-31b-uncensored" = {
      targetHost = "yitaishi";
      # Gemma 4 31B RP merge (0.75 G4-MeroMero-31B-heretic + 0.25 Vesper-31B-Nocturne).
      tools = false;
      reasoning = false;
      reasoningBudget = 0;
      contextLength = 65536;
      sampler = roleplaySampler // {
        temperature = 0.95;
        topP = 0.95;
      };
      llamaCpp = {
        hfRepo = "Kainxkitsune/Cyrogen-Vesper-31B";
        quant = "Q4_K_M";
        # Same Gemma 4 31B shape and KV settings as above, so only weights differ:
        # Artemis i1-Q4_K_M is 17.40 GiB (18687065184 B), Orthia Q4_K_M 18.48 GiB
        # (19843119136 B, untied lm_head). Orthia's repo also ships an imatrix
        # i1-Q4_K_M under imatrix-gguf/; the bare tag may match either file.
        trialAlts = {
          artemis = {
            hfRepo = "mradermacher/Artemis-31B-v1.2-heretic-i1-GGUF";
            quant = "i1-Q4_K_M";
          };
          dark-orthia = {
            hfRepo = "QuantaPlanta/Gemma-4-Dark-Orthia-31B-GGUF";
            quant = "Q4_K_M";
          };
        };
      };
    };

    ${defaultModelIds.workstationAgent} = {
      targetHost = "yitaishi";
      # OS-Software Heretic v3: 44 projection tensors edited, routed experts
      # and the 2026-12-07 MTP tensors untouched; same UD-IQ4_XS split as
      # unsloth's base build.
      tools = true;
      reasoning = true;
      reasoningEffort = "xhigh";
      reasoningEfforts = [
        "off"
        "low"
        "high"
        "xhigh"
      ];
      contextLength = 98304;
      sampler = qwenSampler;
      llamaCpp = {
        hfRepo = "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF";
        quant = "UD-IQ4_XS";
        trialMtpDepths = [ 3 ];
        # Dense STEM alternative; slower than the A3B MoE. Qwen4's lookup-table
        # and MTP extraArgs are not inherited. RVN Q4_K_M-multilingual is
        # 16547400224 B (15.41 GiB); the 64K cap keeps ~2.13 GiB Q8 KV and
        # buffers inside 24 GiB. `hf-file` disambiguates it from the repo's
        # `RVN-Q4_K_M-multilingual-mtp.gguf` sibling, which matches `:tag` too.
        trialAlts.qwen38-27b =
          let
            quant = "RVN-Q4_K_M-multilingual";
          in
          {
            hfRepo = "0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF";
            inherit quant;
            args = {
              hf-file = "${quant}.gguf";
              ctx-size = 65536;
            };
          };
        extraArgs = {
          load-mode = "mmap";
          lazy-mode = "on";
          override-tensor = "per_layer_token_embd=CPU";
          spec-type = "draft-mtp";
          spec-draft-n-max = 2;
        };
      };
    };

    "muse-glimmer-1.5" = {
      targetHost = "yitaishi";
      # Meta Muse Glimmer 1.5 (30B dense, released 2026-12-18), uncensored
      # synthetic0x Heretic build. Q4_K_M is 15.77 GiB, so it fits the 24 GiB
      # card at 64K with text-only (--no-mmproj); no DFlash-2 until the open
      # Vulkan correctness issues settle. Meta's official weights are
      # safety-aligned and are deliberately not used. Tool calling needs the
      # llama.cpp parser from the upstream flake.
      tools = true;
      reasoning = true;
      reasoningEffort = "high";
      reasoningEfforts = [
        "low"
        "medium"
        "high"
        "xhigh"
      ];
      contextLength = 65536;
      sampler = qwenSampler // {
        topK = 64;
      };
      llamaCpp = {
        hfRepo = "synthetic0x/Muse-Glimmer-1.5-30B-Heretic-GGUF";
        quant = "Q4_K_M";
        trialQuants = [ "IQ4_XS" ];
        # Most-adopted llama.cpp packaging; independent Report 013 flags benign
        # loops/overruns and higher PPL, so trial-only.
        trialAlts.atomicchat = {
          hfRepo = "AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF";
          quant = "IQ4_XS";
        };
        # Newest publisher build (2026-12-24); self-reported metrics only.
        trialAlts.xylolabs = {
          hfRepo = "Xylolabs/Muse-Glimmer-1.5-30B-Uncensored-GGUF";
          quant = "Q4_K_M";
        };
      };
    };
  };

  defaultModels = lib.mapAttrs (
    _: name:
    let
      m = models.${name};
      provider = llamaProviders.${m.targetHost}.id;
    in
    m
    // {
      inherit name provider;
      route = "${provider}/${name}";
    }
  ) defaultModelIds;

  modelsForHost =
    host:
    lib.mapAttrs (_: m: m // { maxOutputTokens = if m.reasoning then 32768 else 8192; }) (
      lib.filterAttrs (_: m: m.targetHost == host) models
    );

  toolModelsForHost = host: lib.filterAttrs (_: m: m.tools && m.reasoning) (modelsForHost host);

  hfLfs = builtins.fromJSON (builtins.readFile ../../../nix/hf-lfs.json);
  mkHfFile = hfRepo: file: {
    inherit hfRepo file;
    sha256 = hfLfs."${hfRepo}/${file}";
  };

  imageModels = {
    "noobai" = {
      targetHost = "yitaishi";
      width = 832;
      height = 1216;
      steps = 30;
      cfgScale = "4.5";
      samplingMethod = "euler";
      prediction = "v";
      # Uncensored model and prompt; no safety term in the prefix or negative.
      promptPrefix = "masterpiece, best quality, newest, absurdres, highres,";
      negativePrompt = "worst quality, old, early, low quality, lowres, signature, username, logo, bad hands, mutated hands, mammal, anthro, furry, ambiguous form, feral, semi-anthro";
      files = {
        # Full checkpoint (UNet + CLIP-L/G): the community GGUF conversions
        # carry ComfyUI-flattened tensor dims the pinned sd-cpp loader rejects.
        model = mkHfFile "Laxhar/noobai-XL-Vpred-1.0" "NoobAI-XL-Vpred-v1.0.safetensors";
        vae = mkHfFile "madebyollin/sdxl-vae-fp16-fix" "sdxl_vae.safetensors";
      };
    };
  };

  imageModelsForHost = host: lib.filterAttrs (_: m: m.targetHost == host) imageModels;

  # OpenCode 2 model shape: `limit` bounds the request, `capabilities` decides
  # which tool calls the client may emit. Every local build runs --no-mmproj,
  # so input is text only; llama-server takes `max_tokens` and answers with
  # `reasoning_content` only for reasoning-enabled models (`requireReasoning = false`
  # overrides OpenCode 2's implicit `true` when `reasoningField` is set so
  # non-thinking `#fast` variant responses omitting `reasoning_content` stay valid).
  # llama-server sets no n_predict ceiling. OpenCode fits `max_tokens` to the
  # room left in the window, then clamps it to `output`, and compaction packs
  # the transcript up to that same clamp. Below its 16k reserve the summary is
  # left too little room and a length finish fails the session, so reasoning
  # models use OpenCode's own 32k ceiling.
  opencodeModelsForHost =
    host:
    lib.mapAttrs (_: m: {
      limit = {
        context = m.contextLength;
        output = m.maxOutputTokens;
      };
      compatibility = {
        maxTokensField = "max_tokens";
      }
      // lib.optionalAttrs m.reasoning {
        reasoningField = "reasoning_content";
        requireReasoning = false;
      };
      capabilities = {
        inherit (m) tools;
        input = [ "text" ];
        output = [ "text" ];
      }
      // lib.optionalAttrs m.reasoning {
        reasoning = {
          supported = true;
        }
        // lib.optionalAttrs (m ? reasoningEfforts) { effort = m.reasoningEfforts; };
      };
    }) (modelsForHost host);
in
{
  inherit
    defaultModels
    imageModels
    imageModelsForHost
    llamaProviders
    modelsForHost
    opencodeModelsForHost
    toolModelsForHost
    ;
}
