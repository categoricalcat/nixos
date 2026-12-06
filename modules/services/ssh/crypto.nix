{
  kexAlgorithms = [
    "mlkem768x25519-sha256"
    "sntrup761x25519-sha512"
  ];
  ciphers = [
    "chacha20-poly1305@openssh.com"
    "aes256-gcm@openssh.com"
  ];
  macs = [
    "hmac-sha2-512-etm@openssh.com"
    "hmac-sha2-256-etm@openssh.com"
  ];
  # Stage 4e: fleet sshd offers only the PQ host key; the classical host key
  # file stays loaded for rollback but is never negotiated. User-key
  # acceptance keeps the dual-acceptance order below — the fleet still
  # authenticates with classical ed25519 user keys (mesh, forges), and the
  # client side still meets classical-only hosts.
  hostSignatureAlgorithms = [
    "ssh-mldsa44-ed25519"
  ];
  signatureAlgorithms = [
    "ssh-mldsa44-ed25519"
    "sk-ssh-ed25519@openssh.com"
    "ssh-ed25519"
  ];
}
