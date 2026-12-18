# Declarative local LLM and diffusion model registry.
#
# Sized for Q8_0 KV cache (34/32 B/elem) on each host's Vulkan device:
#   - yifuwuqi: Radeon 680M APU (4 GiB carved VRAM + 9.65 GiB GTT out of 19.3 GiB RAM)
#     -> Starry Ocean 12B (~9.11 GiB i1-Q6_K weights, 9786021504 B + ~0.4 GiB
#        32k Q8 KV cache via 8 global-attention layers plus the fixed 1024-token
#        cache for its 40 sliding-window layers)
#     -> Qwen3.5 9B (unsloth Q6_K, 7.46 GB download)
#   - yitaishi: Radeon RX 7900 XTX (24 GiB GDDR6)
#     -> Qwen4-35B-A3B (unsloth UD-IQ4_XS, 20.5 GB main + 11.52 GB lookup
#        table mapped on demand, not pinned in the workstation's 32 GiB RAM)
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
      # Saved connections and harness pins from the retired Ornith uncensored tune.
      legacyId = "ornith-1.5-9b-uncensored";
      tools = true;
      reasoning = true;
      contextLength = 65536;
      sampler = qwenSampler;
      llamaCpp = {
        # Official censored Qwen3.5 9B base; unsloth Dynamic Q6_K GGUF.
        hfRepo = "unsloth/Qwen3.5-9B-GGUF";
        quant = "Q6_K";
        trialQuants = [
          "UD-Q4_K_XL"
          "Q4_K_M"
        ];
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
      };
    };

    "cyrogen-vesper-31b-uncensored" = {
      targetHost = "yitaishi";
      # Gemma 4 31B RP merge (0.75 G4-MeroMero-31B-heretic + 0.25 Vesper-31B-Nocturne).
      # Preserve saved SillyTavern profile selections and direct API callers.
      legacyId = "paintedfantasy-v3-24b-uncensored";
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
      };
    };

    ${defaultModelIds.workstationAgent} = {
      targetHost = "yitaishi";
      # Saved connections and harness pins from the retired Smaug uncensored tune.
      legacyId = "smaug-27b-uncensored";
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
        hfRepo = "unsloth/Qwen4-35B-A3B-GGUF";
        quant = "UD-IQ4_XS";
        trialMtpDepths = [ 3 ];
        extraArgs = {
          load-mode = "mmap";
          lazy-mode = "on";
          override-tensor = "per_layer_token_embd=CPU";
          spec-type = "draft-mtp";
          spec-draft-n-max = 2;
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
      promptPrefix = "masterpiece, best quality, newest, absurdres, highres, safe,";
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
