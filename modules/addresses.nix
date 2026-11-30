# The address and service registry, in four sections:
#
#   addresses/network.nix    global network constants and DNS upstreams
#   addresses/hosts.nix      per-host registry (exported as `hosts`)
#   addresses/monitoring.nix monitoring/probe topology (exported as `monitoring`)
#   addresses/aliases.nix    derived alias list
#
# Kept pure `builtins`-only so `nix eval --file modules/addresses.nix` in
# ci/deploy.sh evaluates without instantiating nixpkgs.
let
  network = import ./addresses/network.nix;
  hosts = import ./addresses/hosts.nix {
    inherit (network) baseDomain sharedDnsUpstreams;
  };
in
{
  inherit (network)
    baseDomain
    legacyDomain
    email
    tailscale
    publicDnsResolvers
    privateDestinations
    ;

  inherit hosts;

  # Networks admitted to yirukou's proxy. Tailnet clients are deliberately
  # absent: they arrive through the subnet route SNAT'd to the LAN address.
  # nginx-proxy renders this list and nix/checks.nix pins it, so the policy
  # lives here instead of being copied into both.
  proxyTrustedCidrs = [
    hosts.yirukou.network.lan.ipv4.cidr
    hosts.yirukou.network.lan.ipv6.cidr
  ];

  monitoring = import ./addresses/monitoring.nix { inherit hosts; };
  aliases = import ./addresses/aliases.nix;
}
