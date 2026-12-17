# Opt-in client trust for yifuwuqi's signed Harmonia CI cache (`nix-cache.aset.love`).
# Rolled out one host at a time alongside Attic until Phase 5 cutover.
{
  allAddresses,
  config,
  lib,
  ...
}:
let
  cfg = config.yi.services.nixCache.client;
  nixCache = allAddresses.hosts.yifuwuqi.services.nix-cache;
in
{
  options.yi.services.nixCache.client = {
    enable = lib.mkEnableOption "trust for the Hydra signed binary cache";
    publicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.singleLineStr;
      default = null;
      example = "nix-cache.aset.love-1:...";
      description = "Ed25519 public key matching keys/nix-cache-signing on yifuwuqi.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.publicKey != null;
        message = "yi.services.nixCache.client.publicKey must be set when enabling the signed Nix cache";
      }
    ];

    nix.settings = {
      substituters = lib.mkBefore [ "https://${nixCache.domain}" ];
      trusted-public-keys = lib.mkBefore [ cfg.publicKey ];
    };
  };
}
