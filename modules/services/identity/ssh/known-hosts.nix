{
  config,
  lib,
  allAddresses,
  ...
}:
let
  keys = import ../../../../secrets/keys.nix;

  # Regenerate the pinned global known_hosts from the key registry and the
  # canonical hostRecords projection. Covers the bare name, every reachable
  # alias (.lan/.ts) and the underlying IPs for defense-in-depth.
  # For non-standard ports (e.g. 24212), OpenSSH requires '[name]:port' in
  # known_hosts to match.
  knownHostFor =
    name: publicKey:
    let
      host = allAddresses.hosts.${name};
      records = lib.filter (r: r.hostName == name) allAddresses.hostRecords;
      port = host.ssh.listenPort or null;
      serviceDomains = lib.filter (domain: domain != null) [
        (host.services.forgejo.domain or null)
        (host.ssh.domain or null)
      ];
      rawNames = lib.unique (
        [ name ] ++ serviceDomains ++ (map (r: r.fqdn) records) ++ (map (r: r.ip) records)
      );
      portNames = if port != null && port != 22 then map (n: "[${n}]:${toString port}") rawNames else [ ];
    in
    {
      hostNames = rawNames ++ portNames;
      inherit publicKey;
    };

  # One pin per host: its PQ identity. 4e-final collapsed the classical +
  # "-pq" dual pins once sshd stopped loading the classical host key.
  pinEntries =
    key:
    lib.mapAttrs' (name: host: {
      inherit name;
      value = knownHostFor name host.${key};
    }) (lib.filterAttrs (_: host: host.${key} != null) keys.hosts);
in
{
  config = lib.mkIf config.services.openssh.enable {
    programs.ssh.knownHosts = pinEntries "sshPqPublicKey";
  };
}
