# Derived host-address alias suffixes. Consumed by the address registry.
# `lan` covers the LAN v6/v4 host paths; `ts` is tailnet v4.
# `.local` is omitted per RFC 6762 (reserved for mDNS).
[
  {
    suffix = "lan";
    rrtype = "AAAA";
    address = host: host.network.lan.ipv6.host or null;
  }
  {
    suffix = "lan";
    rrtype = "A";
    address = host: host.network.lan.ipv4.host or null;
  }
  {
    suffix = "ts";
    rrtype = "A";
    address = host: host.network.tailscale.ipv4.host or null;
  }
]
