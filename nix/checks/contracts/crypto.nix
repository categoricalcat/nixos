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
