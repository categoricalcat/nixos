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
  # Dual-acceptance order for host and user key algorithms alike; split into
  # separate lists only when Stage 4d/4e policies actually diverge.
  signatureAlgorithms = [
    "ssh-mldsa44-ed25519"
    "sk-ssh-ed25519@openssh.com"
    "ssh-ed25519"
  ];
}
