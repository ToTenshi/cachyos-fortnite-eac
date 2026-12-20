# cachyos-fortnite-eac

A Bash script that prepares **CachyOS** for **Fortnite on Linux**: Secure Boot, TPM, IOMMU and the signed EAC kernel. It also keeps a log, makes backups and has a rescue mode.

> **Unofficial.** This project is not affiliated with Epic Games or CachyOS. It runs CachyOS's official tools (`eac-setup`, `eac-status`) and adds checks, backups and emergency help around them. Use at your own risk.

## Languages

| Language | File |
|---|---|
| Deutsch | `fortnite-eac.sh` |
| English | `fortnite-eac.en.sh` |
| Español | `fortnite-eac.es.sh` |
| Français | `fortnite-eac.fr.sh` |
| 日本語 | `fortnite-eac.ja.sh` |
| 中文（简体） | `fortnite-eac.zh.sh` |

All versions share the same logic, log folder and backup folder.

## Background

Since December 2026, Fortnite runs on Linux as a **beta** through Proton and the new Epic Games Launcher. **Easy Anti-Cheat Linux v2** only lets the game start on a verifiably secure boot:

- Secure Boot with a key Epic trusts
- TPM 2.0 with measured boot
- IOMMU on (no passthrough)
- Kernel in lockdown mode, loading only signed modules
- kexec off, BPF LSM active

CachyOS ships a signed kernel (`linux-cachyos-eac`) with its own boot entry for this. **Your normal system stays untouched.** You only boot the EAC kernel to play.

Tournaments are currently blocked on Linux. Steam Deck and Steam Machine are not supported.

## Requirements

- **CachyOS**, up to date (`cachyos-settings` ≥ 1.4.4)
- UEFI (no legacy/CSM), **TPM 2.0**
- Limine, systemd-boot or rEFInd (GRUB is experimental only)
- NVIDIA GTX 900 or newer, AMD or Intel graphics
- Automatic continuation after a reboot needs KDE/Konsole

Have ready: your **BitLocker recovery key** if Windows is installed, and your **LUKS passphrase** if your disk unlocks via TPM.

## Quick start

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

sudo bash fortnite-eac.en.sh check     # check only, changes nothing
sudo bash fortnite-eac.en.sh           # wizard, guides you through everything
```

After the first run the script installs itself as `/usr/local/sbin/fortnite-eac`, so `sudo fortnite-eac` works anywhere.

## Flow

1. **BIOS** (you): TPM on, VT-d/IOMMU on, CSM off, Setup Mode
2. **IOMMU fix** (script, Intel only, when needed): adds `intel_iommu=on`
3. **Check + backup** (script)
4. **Enroll keys** (script): your keys + Microsoft + CachyOS EAC CA. ASUS/Gigabyte: without `--firmware-builtin`, followed by a reboot
5. **eac-setup** (script): EAC kernel, signed systemd-boot, boot entry, NVIDIA module
6. **Enable Secure Boot** (you, in the BIOS)
7. **Boot the EAC kernel** (script: `eac-setup boot`)
8. **eac-status** (script): every check must pass
9. **Epic Games Launcher** (script installs it, you sign in)

**To play:** in normal CachyOS run `sudo fortnite-eac`, which boots into the EAC kernel. Play, then **reboot** to return to your normal system. Don't pick the EAC kernel yourself from the Limine, GRUB or rEFInd menu, or the checks fail.

## Commands

| Command | Purpose |
|---|---|
| *(none)* | Wizard, detects the phase |
| `check` | Check requirements (no changes) |
| `backup` | Create a backup |
| `setup` | Full setup |
| `boot` | Boot once into the EAC kernel |
| `status` | `eac-status` in the EAC kernel |
| `launcher` | Install the Epic Games Launcher |
| `rescue` | Restore the boot configuration from the backup |
| `remove` | Uninstall the EAC kernel |
| `notes` | Rewrite the emergency notes |

Add `--dry-run` to any command to only see what would happen.

## Log, backups, emergency notes

- Log: `/var/log/fortnite-eac/fortnite-eac-<date>.log`
- Backup: `/var/backups/fortnite-eac/<date>/`, with the first one kept as `/var/backups/fortnite-eac/original`
- Emergency notes: `/root/FORTNITE-EAC-EMERGENCY.txt`, plus a copy on the EFI partition

## Emergency

- **Wrong boot entry:** systemd-boot: hold **Space** at startup. Limine/rEFInd/GRUB: just reboot.
- **"Secure Boot Violation" / no boot:** turn **Secure Boot off** in the BIOS, then run `sudo fortnite-eac rescue`.
- **BitLocker key requested:** https://account.microsoft.com/devices/recoverykey
- **Nothing boots:** CachyOS live USB → mount → `arch-chroot` → `fortnite-eac rescue`

## Sources

- CachyOS Wiki – Easy Anti-Cheat (Linux v2): https://wiki.cachyos.org/configuration/easy_anti_cheat/
- CachyOS Wiki – Secure Boot Setup: https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2: https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## Disclaimer

This script changes Secure Boot keys and the boot configuration. It makes backups and asks before risky steps, but there is **no warranty**. Fortnite and Easy Anti-Cheat are trademarks of Epic Games, Inc.
