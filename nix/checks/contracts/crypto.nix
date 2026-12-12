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

  # :24120 ingress TLSv1.3-only + PQ groups; edge ACME P-384; upstream hop
  # pinned; cloudflared PQ tunnel.
  tls =
    let
      yirukou = self.nixosConfigurations.yirukou.config;
      yifuwuqi = self.nixosConfigurations.yifuwuqi.config;
      up = yirukou.yi.mtls.upstreamTls;
      groupsLine = ''ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";'';
      suitesLine = ''ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'';
      upGroupsLine = ''proxy_ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";'';
      upSuitesLine = ''proxy_ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'';
      cfHosts = lib.filter (
        n: self.nixosConfigurations.${n}.config.services.cloudflared.enable or false
      ) (lib.attrNames self.nixosConfigurations);
      cfIssues = lib.concatMap (
        n:
        let
          env = self.nixosConfigurations.${n}.config.systemd.services.cloudflared.environment or { };
        in
        lib.optional (
          env.TUNNEL_POST_QUANTUM or "" != "true"
        ) "cloudflared must set TUNNEL_POST_QUANTUM=true"
      ) cfHosts;
      ingressIssues =
        lib.optional (yifuwuqi.services.nginx.sslProtocols != "TLSv1.3") "ingress must be TLSv1.3-only"
        ++ lib.optional (
          !lib.hasInfix groupsLine yifuwuqi.services.nginx.appendHttpConfig
        ) "ingress missing PQ Groups"
        ++ lib.optional (
          !lib.hasInfix suitesLine yifuwuqi.services.nginx.appendHttpConfig
        ) "ingress missing 256-bit Ciphersuites";
      edgeIssues =
        lib.optional (!lib.hasInfix "proxy_ssl_protocols TLSv1.3;" up) "upstream hop not TLSv1.3-only"
        ++ lib.optional (!lib.hasInfix upGroupsLine up) "upstream hop missing PQ Groups"
        ++ lib.optional (!lib.hasInfix upSuitesLine up) "upstream hop missing 256-bit Ciphersuites"
        ++ lib.optional (
          yirukou.security.acme.certs."aset.love".keyType != "ec384"
        ) "edge ACME leaf must be ec384";
    in
    [
      (contractIssues "crypto-tls" "yifuwuqi" ingressIssues)
      (contractIssues "crypto-tls" "yirukou" edgeIssues)
      (contractIssues "crypto-tls" "cloudflared" cfIssues)
    ];

  # SMB3_11 with mandatory 256-bit encryption server-side, sealed cifs mounts.
  lan =
    let
      sambaSettings = self.nixosConfigurations.yifuwuqi.config.services.samba.settings.global or { };
      algs =
        let
          raw = sambaSettings."server smb3 encryption algorithms" or "";
        in
        if raw == "" then [ ] else lib.splitString "," raw;
      serverIssues =
        lib.optional (
          sambaSettings."server min protocol" or "" != "SMB3_11"
        ) "server min protocol must be SMB3_11"
        ++ lib.optional (
          sambaSettings."server smb encrypt" or "" != "required"
        ) "smb encrypt must be required"
        ++ lib.optional (
          algs == [ ] || !lib.all (a: lib.match "AES-256-[A-Z]+" (lib.trim a) != null) algs
        ) "smb3 encryption algorithms must all be AES-256";
      mountIssues = lib.concatMap (
        name:
        let
          fs = self.nixosConfigurations.${name}.config.fileSystems;
        in
        lib.concatMap (
          mnt:
          let
            e = fs.${mnt};
          in
          lib.optional (e.fsType == "cifs" && !lib.elem "seal" e.options) "${mnt} cifs mount missing seal"
        ) (lib.attrNames fs)
      ) (lib.attrNames self.nixosConfigurations);
    in
    [
      (contractIssues "crypto-lan" "yifuwuqi" serverIssues)
      (contractIssues "crypto-lan" "cifs-clients" mountIssues)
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
