# Declarative local LLM and diffusion model registry.
#
# Sized for Q8_0 KV cache (34/32 B/elem) on each host's Vulkan device:
#   - yifuwuqi: Radeon 680M APU (4 GiB carved VRAM + 9.65 GiB GTT out of 19.3 GiB RAM)
#     -> Starry Ocean 12B (~9.11 GiB i1-Q6_K weights, 9786021504 B + ~0.4 GiB
#        32k Q8 KV cache via 8 global-attention layers plus the fixed 1024-token
#        cache for its 40 sliding-window layers)
#     -> Ornith 1.5 9B (~7.04 GiB Q6_K weights, 7558901152 B +
#        ~1.1 GiB 64k KV cache via 8 full-attention + 24 DeltaNet layers)
#   - yitaishi: Radeon RX 7900 XTX (24 GiB GDDR6)
#     -> Smaug 27B (~15.41 GiB Q4_K_M weights, 16547400512 B + ~3.2 GB 96k KV
#        cache via its 16 full-attention layers; 48 DeltaNet layers stay
#        constant, and this quant preserves ~0.94 GiB more VRAM headroom)
#     -> PaintedFantasy v3 24B (~13.35 GiB Q4_K_M weights, 14333914432 B +
#        ~5.31 GiB 64k KV cache via its 40 full-attention layers; 96k KV would
#        take ~7.97 GiB and exceed 24 GiB VRAM once compute buffers and the
#        ~2 GiB idle desktop are counted)
#     -> NoobAI-XL Vpred 1.0 (6.62 GiB fp16 checkpoint incl. CLIP-L/G, + SDXL
#        VAE; trivial headroom in 24 GiB)
{ lib }:
let
  defaultModelIds = {
    # Hermes refuses local endpoints serving under a 64k window.
    hermes = "ornith-1.5-9b-uncensored";
    opencodeResearch = "ornith-1.5-9b-uncensored";
    sillytavern = "starry-ocean-12b-uncensored";
  };

  models = {
    ${defaultModelIds.opencodeResearch} = {
      targetHost = "yifuwuqi";
      tools = true;
      reasoning = true;
      contextLength = 65536;
      llamaCpp = {
        # Qwen3.5-9B post-training plus norm-preserving abliteration: 0/23
        # refusals, 87.12 MMLU-Pro and 92.16 HumanEval; static Q6_K quant.
        hfRepo = "bowmanslayer/Ornith-1.5-9B-Uncensored-GGUF";
        quant = "Q6_K";
      };
    };

    ${defaultModelIds.sillytavern} = {
      targetHost = "yifuwuqi";
      # Gemma 4 storytelling/RP merge with row-norm-preserving Heretic ARA.
      # Use its direct non-thinking path without tools, and cap budget at 0 so
      # it cannot open `<|channel>thought` when `reasoning-format = none`.
      tools = false;
      reasoning = false;
      reasoningBudget = 0;
      contextLength = 32768;
      llamaCpp = {
        hfRepo = "mradermacher/G4-Starry-Ocean-12B-heretic-i1-GGUF";
        quant = "i1-Q6_K";
      };
    };

    "paintedfantasy-v3-24b-uncensored" = {
      targetHost = "yitaishi";
      # Magistral-Small-2509 RP/ERP tune: 31M-token SFT plus DPO targeting
      # repetition, parroting, misgendering and roleplay logic failures.
      tools = false;
      reasoning = false;
      reasoningBudget = 0;
      contextLength = 65536;
      llamaCpp = {
        hfRepo = "bartowski/zerofata_MS3.2-PaintedFantasy-v3-24B-GGUF";
        quant = "Q4_K_M";
      };
    };

    "smaug-27b-uncensored" = {
      targetHost = "yitaishi";
      tools = true;
      reasoning = true;
      # Smaug's Qwen3.8 template supports xhigh, medium and low.
      reasoningEffort = "xhigh";
      contextLength = 98304;
      llamaCpp = {
        # DPO uncensored Qwen3.8 tune; exact Q4 scored 87.4 GPQA Diamond, and
        # its embedded template passed llama.cpp thinking and tool round trips.
        hfRepo = "abacusai/Smaug-Uncensored-GGUF";
        quant = "Q4_K_M";
      };
    };
  };

  defaultModels = lib.mapAttrs (_: name: models.${name} // { inherit name; }) defaultModelIds;

  modelsForHost = host: lib.filterAttrs (_: m: m.targetHost == host) models;

  imageModelsForHost =
    host:
    lib.filterAttrs (_: m: m.targetHost == host) {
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
          model = {
            hfRepo = "Laxhar/noobai-XL-Vpred-1.0";
            file = "NoobAI-XL-Vpred-v1.0.safetensors";
            sha256 = "ea349eeae87ca8d25ba902c93810f7ca83e5c82f920edf12f273af004ae02819";
          };
          vae = {
            hfRepo = "madebyollin/sdxl-vae-fp16-fix";
            file = "sdxl_vae.safetensors";
            sha256 = "235745af8d86bf4a4c1b5b4f529868b37019a10f7c0b2e79ad0abca3a22bc6e1";
          };
        };
      };
    };

  # OpenCode 2 model shape: `limit` bounds the request, `capabilities` decides
  # which tool calls the client may emit. Every local build runs --no-mmproj,
  # so input is text only; llama-server takes `max_tokens` and answers with
  # `reasoning_content` only for reasoning-enabled models (setting
  # `reasoningField` unconditionally implies `requireReasoning` in OpenCode 2).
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
        output = if m.reasoning then 32768 else 8192;
      };
      compatibility = {
        maxTokensField = "max_tokens";
      }
      // lib.optionalAttrs m.reasoning {
        reasoningField = "reasoning_content";
      };
      capabilities = {
        inherit (m) tools;
        input = [ "text" ];
        output = [ "text" ];
      }
      // lib.optionalAttrs m.reasoning {
        reasoning.supported = true;
      };
    }) (modelsForHost host);
in
{
  inherit
    defaultModels
    imageModelsForHost
    modelsForHost
    opencodeModelsForHost
    ;
}
