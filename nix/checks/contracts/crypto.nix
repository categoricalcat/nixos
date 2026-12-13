{
  self,
  lib,
  contractIssues,
  lines,
  ...
}:
let
  # Independent policy predicates: every expectation below is a literal,
  # never a value imported from modules/services/ssh/crypto.nix or the mtls
  # SSOT — the contract must catch those drifting, not inherit them.
  pqKex = k: lib.match "^(mlkem768|sntrup761)[a-z0-9@.-]*$" k != null;
  pqCipher = c: c == "chacha20-poly1305@openssh.com" || c == "aes256-gcm@openssh.com";
  csvAfter =
    key: text:
    lib.concatMap (
      l:
      if lib.hasPrefix "${key} " l then
        lib.splitString "," (lib.concatStrings (lib.match " *[^ ]+ (.*)" l))
      else
        [ ]
    ) (lines text);

  # Every "PasswordAuthentication yes"/"KbdInteractiveAuthentication yes" in a
  # rendered sshd extraConfig must sit inside a `Match Address` block, and at
  # least one such block must exist (the documented LAN exception).
  yesOutsideMatchAddress =
    text:
    let
      pairs =
        lib.foldl'
          (
            acc: l:
            if lib.hasPrefix "Match " l then
              acc // { cur = l; }
            else if l == "PasswordAuthentication yes" || l == "KbdInteractiveAuthentication yes" then
              acc
              // {
                pairs = acc.pairs ++ [
                  {
                    line = l;
                    match = acc.cur;
                  }
                ];
              }
            else
              acc
          )
          {
            cur = "";
            pairs = [ ];
          }
          (lines text);
    in
    pairs.pairs;

  rootIdentityFiles =
    text:
    (lib.foldl'
      (
        acc: l:
        if l == "Match localuser root User root" then
          acc // { inRoot = true; }
        else if lib.hasPrefix "Match " l || lib.hasPrefix "Host " l then
          acc // { inRoot = false; }
        else if acc.inRoot && lib.hasPrefix "IdentityFile " l then
          acc // { files = acc.files ++ [ l ]; }
        else
          acc
      )
      {
        inRoot = false;
        files = [ ];
      }
      (lines text)
    ).files;

  sshHosts = lib.filter (n: self.nixosConfigurations.${n}.config.services.openssh.enable) (
    lib.attrNames self.nixosConfigurations
  );
in
{
  ssh = lib.map (
    name:
    let
      o = self.nixosConfigurations.${name}.config.services.openssh;
      client = self.nixosConfigurations.${name}.config.programs.ssh.extraConfig;
      clientKex = csvAfter "KexAlgorithms" client;
      clientCiphers = csvAfter "Ciphers" client;
      yeses = yesOutsideMatchAddress o.extraConfig;
      issues =
        lib.optional (o.settings.KexAlgorithms == [ ]) "sshd KexAlgorithms unset"
        ++ lib.optional (!lib.all pqKex o.settings.KexAlgorithms) "sshd KexAlgorithms not all PQ hybrids"
        ++ lib.optional (clientKex == [ ]) "client KexAlgorithms unset"
        ++ lib.optional (!lib.all pqKex clientKex) "client KexAlgorithms not all PQ hybrids"
        ++ lib.optional (!lib.all pqCipher o.settings.Ciphers) "sshd Ciphers outside the 256-bit allowlist"
        ++ lib.optional (!lib.all pqCipher clientCiphers) "client Ciphers outside the 256-bit allowlist"
        ++ lib.optional (o.settings.Compression != "no") "sshd Compression must be off"
        ++ lib.optional (
          o.hostKeys == [ ] || !lib.all (k: k.type == "mldsa44-ed25519") o.hostKeys
        ) "sshd hostKeys must be PQ-only (mldsa44-ed25519)"
        ++ lib.optional (
          rootIdentityFiles client != [ "IdentityFile /persist/keys/ssh/ssh_host_mldsa44_ed25519_key" ]
        ) "root ssh Match block must select only the PQ host key"
        ++ lib.optional (lib.hasInfix "ssh_host_ed25519_key" client) "client ssh config must not reference classical ssh_host_ed25519_key"
        ++ lib.optional (
          o.settings.PasswordAuthentication || o.settings.KbdInteractiveAuthentication
        ) "global password paths must be off"
        ++ lib.optional (lib.any (
          p: !lib.hasPrefix "Match Address" p.match
        ) yeses) "password yes outside a Match Address block"
        ++ lib.optional (
          !lib.any (p: lib.hasPrefix "Match Address" p.match && p.line == "PasswordAuthentication yes") yeses
        ) "LAN Match Address password exception missing";
    in
    contractIssues "crypto-ssh" name issues
  ) sshHosts;

  # Both nginx roles TLSv1.3-only with recommendedTlsSettings off; :24120
  # ingress PQ-only groups; edge PQ-first groups + ACME P-384; upstream hop
  # pinned; cloudflared OCI container PQ tunnel.
  tls =
    let
      yirukou = self.nixosConfigurations.yirukou.config;
      yifuwuqi = self.nixosConfigurations.yifuwuqi.config;
      up = yirukou.yi.mtls.upstreamTls;
      nginxTlsIssues =
        role: expectedGroups: nginx:
        lib.optional (nginx.sslProtocols != "TLSv1.3") "${role} must be TLSv1.3-only"
        ++ lib.optional nginx.recommendedTlsSettings "${role} must keep recommendedTlsSettings off"
        ++ lib.optional (
          !lib.hasInfix expectedGroups nginx.appendHttpConfig
        ) "${role} missing expected PQ Groups"
        ++ lib.optional (
          !lib.hasInfix ''ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'' nginx.appendHttpConfig
        ) "${role} missing 256-bit Ciphersuites";
      cfHosts = lib.filter (
        n: self.nixosConfigurations.${n}.config.virtualisation.oci-containers.containers ? cloudflared
      ) (lib.attrNames self.nixosConfigurations);
    in
    [
      (contractIssues "crypto-tls" "yifuwuqi" (
        nginxTlsIssues "ingress" ''ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";''
          yifuwuqi.services.nginx
      ))
      (contractIssues "crypto-tls" "yirukou" (
        nginxTlsIssues "edge"
          ''ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768:secp384r1:X25519";''
          yirukou.services.nginx
        ++ lib.optional (!lib.hasInfix "proxy_ssl_protocols TLSv1.3;" up) "upstream hop not TLSv1.3-only"
        ++ lib.optional (
          !lib.hasInfix ''proxy_ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";'' up
        ) "upstream hop missing PQ Groups"
        ++ lib.optional (
          !lib.hasInfix ''proxy_ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'' up
        ) "upstream hop missing 256-bit Ciphersuites"
        ++ lib.optional (
          yirukou.security.acme.certs."aset.love".keyType != "ec384"
        ) "edge ACME leaf must be ec384"
      ))
      (contractIssues "crypto-tls" "cloudflared" (
        lib.optional (cfHosts == [ ]) "no host declares the cloudflared OCI container"
        ++ lib.concatMap (
          n:
          let
            env =
              self.nixosConfigurations.${n}.config.virtualisation.oci-containers.containers.cloudflared.environment
                or { };
          in
          lib.optional (
            env.TUNNEL_POST_QUANTUM or "" != "true"
          ) "${n} cloudflared must set TUNNEL_POST_QUANTUM=true"
        ) cfHosts
      ))
    ];

  # NFSv4.2 TCP-only over Tailscale (wg-v1-ts-pqh-v1), never plaintext on eno1; Samba & rpcbind retired.
  lan =
    let
      yifuwuqi = self.nixosConfigurations.yifuwuqi.config;
      nfsServer = yifuwuqi.services.nfs.server;
      nfsd = yifuwuqi.services.nfs.settings.nfsd or { };
      fw = yifuwuqi.networking.firewall;
      eno1 = fw.interfaces.eno1 or { };
      tsTcp = (fw.interfaces.tailscale0 or { }).allowedTCPPorts or [ ];
      exportLines = lib.filter (l: l != "" && !lib.hasPrefix "#" l) (lines nfsServer.exports);
      badExports = lib.filter (
        l: lib.match "^[^[:space:]]+[[:space:]]+100\\.64\\.0\\.0/10\\([^[:space:]]+\\)$" l == null
      ) exportLines;
      serverIssues =
        lib.optional (yifuwuqi.services.samba.enable or false) "Samba must be disabled"
        ++ lib.optional (!nfsServer.enable) "NFS server must be enabled"
        ++ lib.optional (nfsServer.hostName != "100.69.0.6") "nfsd must bind Tailscale IP 100.69.0.6 only"
        ++ lib.optional ((nfsd.udp or true) != false) "nfsd udp must be false"
        ++ lib.optional ((nfsd.vers3 or true) != false) "nfsd vers3 must be false"
        ++ lib.optional ((nfsd.vers4 or false) != true) "nfsd vers4 must be true"
        ++ lib.optional ((nfsd."vers4.0" or true) != false) "nfsd vers4.0 must be false"
        ++ lib.optional ((nfsd."vers4.2" or false) != true) "nfsd vers4.2 must be true"
        ++ lib.optional (exportLines == [ ]) "NFS exports must be non-empty"
        ++ lib.optional (badExports != [ ]) "NFS exports outside 100.64.0.0/10: ${toString badExports}"
        ++ lib.optional (yifuwuqi.services.rpcbind.enable or false
        ) "rpcbind must be disabled for NFSv4.2-only server"
        ++ lib.optional (
          lib.elem 2049 (fw.allowedTCPPorts or [ ]) || lib.elem 2049 (fw.allowedUDPPorts or [ ])
        ) "NFS port 2049 must not be opened globally"
        ++ lib.optional (
          lib.elem 2049 (eno1.allowedTCPPorts or [ ]) || lib.elem 2049 (eno1.allowedUDPPorts or [ ])
        ) "NFS port 2049 must not be exposed on eno1"
        ++ lib.optional (!lib.elem 2049 tsTcp) "NFS TCP 2049 must be allowed on tailscale0";
      isNfs = fsType: fsType == "nfs" || fsType == "nfs4";
      allMounts = lib.concatLists (
        lib.mapAttrsToList (
          name: hostCfg:
          lib.mapAttrsToList (mnt: e: {
            inherit name mnt e;
            rpcbind = hostCfg.config.services.rpcbind.enable or false;
          }) hostCfg.config.fileSystems
        ) self.nixosConfigurations
      );
      nfsMounts = lib.filter (m: isNfs m.e.fsType) allMounts;
      cifsMounts = lib.filter (m: m.e.fsType == "cifs") allMounts;
      nfsHostsWithRpcbind = lib.unique (map (m: m.name) (lib.filter (m: m.rpcbind) nfsMounts));
      mountIssues =
        lib.optional (nfsMounts == [ ]) "no host declares an nfs mount"
        ++ map (m: "${m.name}:${m.mnt} still uses cifs") cifsMounts
        ++ map (h: "${h} enables rpcbind despite NFSv4.2-only mounts") nfsHostsWithRpcbind
        ++ lib.concatMap (
          m:
          lib.optional (
            !lib.hasPrefix "100.69.0.6:" m.e.device
          ) "${m.name}:${m.mnt} nfs mount must target Tailscale IP 100.69.0.6"
          ++ lib.optional (!lib.elem "vers=4.2" m.e.options) "${m.name}:${m.mnt} nfs mount missing vers=4.2"
          ++ lib.optional (!lib.elem "proto=tcp" m.e.options) "${m.name}:${m.mnt} nfs mount missing proto=tcp"
        ) nfsMounts;
    in
    [
      (contractIssues "crypto-lan" "yifuwuqi" serverIssues)
      (contractIssues "crypto-lan" "nfs-clients" mountIssues)
    ];

  # SOPS decrypts with the PQ age key alone on every host, yichuang included.
  sops = lib.map (
    name:
    let
      sops = self.nixosConfigurations.${name}.config.sops;
      issues =
        lib.optional (sops.age.keyFile == null) "age keyFile must be set"
        ++ lib.optional (sops.age.sshKeyPaths != [ ]) "age sshKeyPaths must be empty";
    in
    contractIssues "crypto-sops" name issues
  ) (lib.attrNames self.nixosConfigurations);
}
