# Client trust for yifuwuqi's signed Harmonia CI cache (`nix-cache.aset.love`).
{
  allAddresses,
  lib,
  ...
}:
let
  nixCache = allAddresses.hosts.yifuwuqi.services.nix-cache;
  edgeLan = allAddresses.hosts.yirukou.network.lan.ipv4.host;
in
{
  # Pin the edge's LAN address (same answer AdGuard rewrites give): the cache
  # is queried first for every path, so a resolver hiccup (boot, DoT, router
  # rebind protection on the public private-IP record) must not fail builds.
  networking.hosts.${edgeLan} = [ nixCache.domain ];

  nix.settings = {
    substituters = lib.mkBefore [ "https://${nixCache.domain}" ];
    trusted-public-keys = lib.mkBefore [
      (lib.strings.trim (builtins.readFile ../../../../secrets/keys/nix-cache.pub))
    ];
  };
}
