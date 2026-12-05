{ hosts, baseDomain, ... }:

let
  inherit (hosts.yifuwuqi) services;
  dohReason = "DNS-over-HTTPS clients do not use browser sessions";
in
{
  ${services.attic.domain}."/" =
    "Nix substituters and attic push use Attic tokens and cannot follow a login redirect";
  ${services.authelia.domain}."/" = "gating the login portal would loop the redirect";
  ${services.jellyfin.domain}."/" =
    "TV and mobile clients authenticate directly and cannot complete a browser login";
  ${services.pinepods.domain}."/" =
    "podcast and mobile clients use Pinepods API keys and cannot complete a browser login";
  "dns.${baseDomain}"."/dns-query" = dohReason;
  "_doh-ddr"."= /dns-query" = dohReason;
}
