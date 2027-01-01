# The address and service registry, in four sections:
#
#   addresses/network.nix    global network constants and DNS providers
#   addresses/hosts.nix      per-host registry (exported as `hosts`)
#   addresses/monitoring.nix monitoring/probe topology (exported as `monitoring`)
#   addresses/aliases.nix    derived alias list
#
# Kept pure `builtins`-only so `nix eval --file` on this file from
# ci/deploy.sh evaluates without instantiating nixpkgs.
let
  network = import ./addresses/network.nix;
  # The registry drives both the backend and the edge proxy.
  readarrEnabled = false;
  registry = import ./addresses/hosts.nix {
    inherit (network) baseDomain dnsProviders;
  };
  hosts = registry // {
    yifuwuqi = registry.yifuwuqi // {
      services = removeAttrs registry.yifuwuqi.services (if readarrEnabled then [ ] else [ "readarr" ]);
    };
  };
  aliases = import ./addresses/aliases.nix;

  # Canonical relation of internal host DNS records: every consumer (Unbound
  # local-data/PTR, SSH known_hosts, SSH Host aliases, eval contracts) projects
  # from this single list rather than re-traversing `hosts x aliases`.
  hostRecords = builtins.concatMap (
    host:
    builtins.concatMap (
      alias:
      let
        ip = alias.address host;
      in
      if ip == null then
        [ ]
      else
        [
          {
            inherit (host) hostName;
            inherit (alias) suffix rrtype;
            fqdn = "${host.hostName}.${alias.suffix}";
            inherit ip;
          }
        ]
    ) aliases
  ) (builtins.attrValues hosts);
in
{
  inherit (network)
    baseDomain
    email
    dnsProviders
    tailscale
    publicDnsResolvers
    privateDestinations
    ;

  inherit hosts hostRecords;

  # Networks admitted to yirukou's proxy. Tailnet clients are deliberately
  # absent: they arrive through the subnet route SNAT'd to the LAN address.
  proxyTrustedCidrs = [
    hosts.yirukou.network.lan.ipv4.cidr
    hosts.yirukou.network.lan.ipv6.cidr
  ];

  # DDR is advertised to IPv4 clients on both the LAN and VLAN 42.
  ddrDohTrustedCidrs = [
    hosts.yirukou.network.lan.ipv4.cidr
    hosts.yirukou.network.untrusted.ipv4.cidr
  ];

  monitoring = import ./addresses/monitoring.nix { inherit hosts; };
}
