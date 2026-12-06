{
  lib,
  allAddresses,
  ...
}:
let
  keys = import ../../../secrets/keys.nix;

  ipFor = host: alias: lib.attrByPath alias.path null host;

  # Regenerate the pinned global known_hosts from secrets/keys.nix ×
  # modules/addresses.nix. Covers the bare name, every reachable alias
  # (.lan/.local/.ts) and the underlying IPs for defense-in-depth.
  # For non-standard ports (e.g. 24212), OpenSSH requires '[name]:port' in
  # known_hosts to match.
  knownHostFor =
    name: publicKey:
    let
      host = allAddresses.hosts.${name};
      resolvedAliases = lib.filter (a: (ipFor host a) != null) allAddresses.aliases;
      port = host.ssh.listenPort or null;
      serviceDomains = lib.filter (domain: domain != null) [
        (host.services.forgejo.domain or null)
        (host.ssh.domain or null)
      ];
      rawNames = lib.unique (
        [ name ]
        ++ serviceDomains
        ++ (map (a: "${name}.${a.suffix}") resolvedAliases)
        ++ (map (a: ipFor host a) resolvedAliases)
      );
      portNames = if port != null && port != 22 then map (n: "[${n}]:${toString port}") rawNames else [ ];
    in
    {
      hostNames = rawNames ++ portNames;
      inherit publicKey;
    };

  # One pinned entry per registered host key: the classical pin always, the
  # PQ pin once the host has minted and registered its sshPq identity.
  pinEntries =
    key: suffix:
    lib.mapAttrs' (name: host: {
      name = "${name}${suffix}";
      value = knownHostFor name host.${key};
    }) (lib.filterAttrs (_: host: host.${key} != null) keys.hosts);
in
{
  programs.ssh.knownHosts = (pinEntries "sshPublicKey" "") // (pinEntries "sshPqPublicKey" "-pq");
}
