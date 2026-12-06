{
  lib,
  allAddresses,
  keys,
}:
let
  mkSshRewrite =
    host: alias:
    let
      ip = lib.attrByPath alias.path null host;
    in
    lib.optionalString (ip != null && (host.ssh.listenPort or null) != null) ''
      Host ${host.hostName}.${alias.suffix}
          HostName ${ip}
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

  dynamicSshConfig = lib.concatStringsSep "\n" (
    builtins.concatMap (
      host: [ (mkBareRewrite host) ] ++ (map (alias: mkSshRewrite host alias) allAddresses.aliases)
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
      # Transitional until 4e-final soaks: pre-switch hosts still authorize
      # the classical rootAdmins host key, so keep it as the fallback lane.
      IdentityFile ${keys.paths.sshHostKey}

  ${dynamicSshConfig}
  ${yifuwuqiRewrites}
''
