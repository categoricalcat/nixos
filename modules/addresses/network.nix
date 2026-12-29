# Global network constants: domains, DNS providers, and derived/static
# address sets. Consumed by the address registry.
let
  baseDomain = "aset.love";
  email = "catufuzgu@gmail.com";

  dnsProviders = {
    quad9 = {
      ipv4 = [
        "9.9.9.9"
        "149.112.112.112"
      ];
      dotHost = "dns.quad9.net";
    };
    cloudflare.ipv4 = [
      "1.1.1.1"
      "1.0.0.1"
    ];
  };
in
{
  inherit
    baseDomain
    email
    dnsProviders
    ;

  tailscale.magicDns = {
    ipv4 = "100.100.100.100";
    ipv6 = "fd7a:115c:a1e0::53";
  };

  publicDnsResolvers = {
    ipv4 =
      dnsProviders.quad9.ipv4
      ++ dnsProviders.cloudflare.ipv4
      ++ [
        # OpenDNS
        "208.67.222.222"
        "208.67.220.220"
        # NextDNS
        "45.90.28.0"
        "45.90.30.0"
        # ControlD / FreeDNS
        "76.76.2.0"
        "76.76.10.0"
        # Google
        "8.8.8.8"
        "8.8.4.4"
        # AdGuard DNS
        "94.140.14.14"
        "94.140.15.15"
        # Cloudflare malware/family variants
        "1.1.1.2"
        "1.0.0.2"
        "1.1.1.3"
        "1.0.0.3"
        # Quad9 unsecured/ECS variants
        "9.9.9.10"
        "9.9.9.11"
        "149.112.112.10"
        "149.112.112.11"
        # CleanBrowsing
        "185.228.168.9"
        "185.228.169.9"
        "185.228.168.168"
        # Mullvad DNS
        "194.242.2.2"
        "194.242.2.3"
      ];
  };

  privateDestinations = {
    ipv4 = [
      "127.0.0.0/8"
      "10.0.0.0/8"
      "100.64.0.0/10"
      "169.254.0.0/16"
      "172.16.0.0/12"
      "192.168.0.0/16"
    ];
    ipv6 = [
      "::1/128"
      "fc00::/7"
      "fe80::/10"
    ];
  };
}
