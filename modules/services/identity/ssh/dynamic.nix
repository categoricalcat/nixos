{
  lib,
  allAddresses,
  keys,
}:
let
  mkSshRewrite =
    host: record:
    lib.optionalString ((host.ssh.listenPort or null) != null) ''
      Host ${record.fqdn}
          HostName ${record.ip}
          Port ${toString host.ssh.listenPort}
    '';

  # Bare-name routing so `ai-ssh <host> <command>` resolves. Prefer the LAN
  # address when the host has one (yifuwuqi, yirukou), otherwise fall back to
  # the tailscale address (yitaishi, yixiaoqing accept ssh only via VPN).
  mkBareRewrite =
    host:
    let
      lanIp = lib.attrByPath [ "network" "lan" "ipv4" "host" ] null host;
      ip = if lanIp != null then lanIp else host.network.vpn.ipv4.host;
    in
    lib.optionalString ((host.ssh.listenPort or null) != null) ''
      Host ${host.hostName}
          HostName ${ip}
          Port ${toString host.ssh.listenPort}
    '';

  # Group by fqdn and take the first record (IPv6 for dual-stack `.lan`, IPv4
  # for `.ts`) so OpenSSH never receives duplicate `Host <fqdn>` stanzas.
  primaryRecordsFor =
    hostName:
    let
      byFqdn = lib.groupBy (r: r.fqdn) (lib.filter (r: r.hostName == hostName) allAddresses.hostRecords);
    in
    lib.mapAttrsToList (_: builtins.head) byFqdn;

  dynamicSshConfig = lib.concatStringsSep "\n" (
    builtins.concatMap (
      host: [ (mkBareRewrite host) ] ++ (map (mkSshRewrite host) (primaryRecordsFor host.hostName))
    ) (builtins.attrValues allAddresses.hosts)
  );

  yifuwuqi = allAddresses.hosts.yifuwuqi;
  yifuwuqiLanIp = yifuwuqi.network.lan.ipv4.host;
  yifuwuqiPort = yifuwuqi.ssh.listenPort;

  mkYifuwuqiRewrite =
    domain:
    lib.optionalString (domain != null && yifuwuqiLanIp != null && yifuwuqiPort != null) ''
      Host ${domain}
          HostName ${yifuwuqiLanIp}
          Port ${toString yifuwuqiPort}
          HostKeyAlias ${yifuwuqi.hostName}
    '';

  yifuwuqiRewrites = lib.concatMapStrings mkYifuwuqiRewrite [
    (yifuwuqi.services.forgejo.domain or null)
    (yifuwuqi.ssh.domain or null)
  ];
in
''
  Match localuser root User root
      IdentityFile ${keys.paths.sshHostPqKey}

  ${dynamicSshConfig}
  ${yifuwuqiRewrites}
''
