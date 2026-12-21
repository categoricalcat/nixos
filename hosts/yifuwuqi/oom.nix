# Memory-pressure policy for 19.3 GiB RAM with zram-only swap at swappiness
# 180. MemoryMax bounds RAM only: with MemorySwapMax unset a capped unit swaps
# into zram before its cgroup OOM-kills, so oomd is what stops a runaway.
{ lib, ... }:
let
  # Above the observed ~1.6-2.1 GiB agent session RSS.
  agentCaps = {
    MemoryHigh = "3G";
    MemoryMax = "4G";
  };
in
{
  systemd = {
    # enableRootSlice is what watches machine.slice. No ManagedOOMSwap=kill:
    # at swappiness 180 a full zram is normal reclaim, not distress.
    oomd = {
      enableRootSlice = true;
      enableSystemSlice = true;
      enableUserSlices = true;
    };

    # nixpkgs defaults these to 80%; 60% is systemd's DefaultMemoryPressureLimit.
    slices = lib.genAttrs [ "-" "system" "user" ] (_: {
      sliceConfig.ManagedOOMMemoryPressureLimit = "60%";
    });

    services = {
      # Local builds run here; client-side `nix eval` stays in the caller's
      # cgroup (user.slice, agent and runner units).
      nix-daemon.serviceConfig = {
        MemoryHigh = "6G";
        MemoryMax = "8G";
      };
      opencode.serviceConfig = agentCaps;
      dsh.serviceConfig = agentCaps;
      # Runner jobs' nix builds count against nix-daemon, not these caps.
      forgejo-runner-yifuwuqi.serviceConfig = {
        MemoryHigh = "4G";
        MemoryMax = "6G";
      };
      github-runner-nixos.serviceConfig = {
        MemoryHigh = "3G";
        MemoryMax = "4G";
      };
      postgresql.serviceConfig.ManagedOOMPreference = "avoid";
      llama-cpp.serviceConfig.ManagedOOMPreference = "avoid";
    };
  };
}
