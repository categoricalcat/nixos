# Hardware Authentication & Token Bootstrap

This page provides the imperative initialization steps for biometric, hardware security token, and Secure Boot features across the gang.

______________________________________________________________________

## 1. Physical FIDO2 / U2F Authentication (`pam_u2f`)

Configured via `modules/fido2.nix` for hardware security keys (YubiKey, SoloKey, Nitrokey):

### 1.1 Enrolling Primary Key

```bash
mkdir -p ~/.config/Yubico
nix-shell -p pam_u2f --run "pamu2fcfg > ~/.config/Yubico/u2f_keys"
```

### 1.2 Enrolling Backup Keys (Append Mode)

```bash
pamu2fcfg -n >> ~/.config/Yubico/u2f_keys
```

______________________________________________________________________

## 2. Biometric Fingerprint Enrollment (`fprintd`)

Active on `yixiaoqing` via `services.fprintd.enable = true`:

```bash
# Enroll right index finger
fprintd-enroll

# Verify enrollment
fprintd-verify
```

______________________________________________________________________

## 3. TPM2 Virtual FIDO2 Token (`modules/services/identity/tpm-fido2.nix`)

Optional on `yixiaoqing` (disabled by default so Chrome defaults to QR-code passkeys). When enabled (`security.tpm-fido2.enable = true`), verify the user daemon and `/dev/uhid`:

```bash
# Verify the tpm-fido2 user daemon is active
systemctl --user status tpm-fido2.service

# Verify virtual token device creation
ls -l /dev/uhid
```

______________________________________________________________________

## 4. Lanzaboote Secure Boot Enrollment (`yitaishi`)

Active on `yitaishi` via `boot.lanzaboote.enable = true`:

```bash
su -

# 1. Generate Secure Boot keys (one-time)
sbctl create-keys

# 2. Build and switch to the Lanzaboote generation
nh os switch /home/yi/the.files/nixos

# 3. Reboot into UEFI Firmware Setup -> Set Secure Boot to "Setup Mode"
# 4. Enroll keys with Microsoft certs preserved (for dual-boot/GPU firmware compatibility)
sbctl enroll-keys --microsoft

# 5. Verify enrollment and EFI binary signatures
bootctl status
sbctl verify
```

______________________________________________________________________

## 5. Bitwarden System Auth & Keyring Verification

Verify D-Bus Secret Service and Polkit integrations:

```bash
# 1. Verify Polkit policy is registered
pkaction --action-id com.bitwarden.Bitwarden.unlock

# 2. Verify gnome-keyring exposes Secret Service on D-Bus
busctl --user list | grep -i secret

# 3. Verify a Polkit agent prompts (in-shell on DMS/Noctalia, polkit-gnome otherwise, built-in on GNOME)
pkexec true
```
