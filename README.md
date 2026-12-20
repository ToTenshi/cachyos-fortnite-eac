# cachyos-fortnite-eac

**English** · [Deutsch](#deutsch) · [Español](README.es.md) · [Français](README.fr.md) · [日本語](README.ja.md) · [中文](README.zh.md)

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

## License

[MIT](LICENSE) – anyone may use, modify and share this script, including commercially, as long as the license notice is kept.

## Disclaimer

This script changes Secure Boot keys and the boot configuration. It makes backups and asks before risky steps, but there is **no warranty**. Fortnite and Easy Anti-Cheat are trademarks of Epic Games, Inc.

---

<a id="deutsch"></a>

# Deutsch

[English](#cachyos-fortnite-eac) · **Deutsch** · [Español](README.es.md) · [Français](README.fr.md) · [日本語](README.ja.md) · [中文](README.zh.md)

Ein Bash-Skript, das **CachyOS** für **Fortnite unter Linux** vorbereitet: Secure Boot, TPM, IOMMU und der signierte EAC-Kernel. Dazu kommen ein Log, Sicherungen und ein Notfallmodus.

> **Inoffiziell.** Dieses Projekt gehört weder zu Epic Games noch zu CachyOS. Es ruft die offiziellen CachyOS-Werkzeuge (`eac-setup`, `eac-status`) auf und ergänzt Prüfungen, Sicherungen und Notfallhilfen. Benutzung auf eigene Gefahr.

---

## Sprachen

Alle Fassungen haben dieselbe Logik und nutzen dieselben Log- und Sicherungsordner. Du kannst sie also auch mischen.

| Sprache | Datei | Befehle |
|---|---|---|
| Deutsch | `fortnite-eac.sh` | `pruefen`, `einrichten`, `starten`, `notfall` … |
| English | `fortnite-eac.en.sh` | `check`, `setup`, `boot`, `rescue` … |
| Español | `fortnite-eac.es.sh` | wie Englisch |
| Français | `fortnite-eac.fr.sh` | wie Englisch |
| 日本語 | `fortnite-eac.ja.sh` | wie Englisch |
| 中文（简体） | `fortnite-eac.zh.sh` | wie Englisch |

Die deutschen Befehlsnamen funktionieren in allen Fassungen.

---

## Hintergrund

Fortnite läuft seit Dezember 2026 als **Beta unter Linux**, über Proton und den neuen Epic Games Launcher. Möglich macht das **Easy Anti-Cheat Linux v2 (EAC v2)**. EAC v2 lässt das Spiel aber nur starten, wenn der PC nachweislich sicher gestartet wurde:

- Secure Boot an, mit einem Schlüssel, dem Epic vertraut
- TPM 2.0 mit Measured Boot
- IOMMU an (kein Passthrough)
- Kernel im Lockdown-Modus, der nur signierte Module lädt
- kexec aus, BPF-LSM aktiv

CachyOS liefert dafür einen eigenen, signierten Kernel (`linux-cachyos-eac`) mit eigenem Boot-Eintrag. **Dein normales System bleibt unverändert.** In den EAC-Kernel bootest du nur, wenn du spielen willst.

Turniere sind unter Linux derzeit gesperrt. Steam Deck und Steam Machine werden nicht unterstützt.

---

## Voraussetzungen

| | |
|---|---|
| Betriebssystem | **CachyOS** (aktuell; `cachyos-settings` ≥ 1.4.4) |
| Firmware | UEFI (kein Legacy/CSM), **TPM 2.0** |
| Bootloader | Limine, systemd-boot oder rEFInd (GRUB nur experimentell) |
| Grafik | NVIDIA ab GTX 900, AMD, Intel |
| Desktop | beliebig; das automatische Weitermachen nach einem Neustart funktioniert nur mit KDE/Konsole |

**Bereithalten, falls vorhanden:**
- den **BitLocker-Wiederherstellungsschlüssel**, wenn Windows auf dem PC ist → https://account.microsoft.com/devices/recoverykey
- das **LUKS-Passwort**, wenn die Festplatte verschlüsselt ist und per TPM entsperrt wird

---

## Schnellstart

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

# 1. Nur prüfen – ändert nichts
sudo bash fortnite-eac.sh pruefen

# 2. Assistent starten – führt durch alle Schritte
sudo bash fortnite-eac.sh
```

Beim ersten Lauf installiert sich das Skript nach `/usr/local/sbin/fortnite-eac`. Danach geht überall:

```bash
sudo fortnite-eac
```

Update:

```bash
cd cachyos-fortnite-eac && git pull && sudo bash fortnite-eac.sh
```

Wenn du die neue Version auf diese Weise startest, ersetzt sie die installierte Kopie automatisch.

---

## Ablauf

Der Assistent erkennt selbst, in welcher Phase du bist. Mit KDE öffnet sich nach jedem Neustart automatisch eine Konsole, und es geht weiter. Du gibst nur dein sudo-Passwort ein.

```
 ┌─ 1. BIOS vorbereiten ──────────── (du)
 │     TPM an, VT-d/IOMMU an, CSM aus, Setup Mode
 ├─ 2. IOMMU-Korrektur ───────────── (Skript, nur Intel, nur wenn nötig)
 │     intel_iommu=on setzen → Neustart
 ├─ 3. Prüfen + Sichern ──────────── (Skript)
 ├─ 4. Schlüssel eintragen ───────── (Skript)
 │     eigene Schlüssel + Microsoft + CachyOS EAC CA
 │     ASUS/Gigabyte: ohne --firmware-builtin, danach Neustart
 ├─ 5. eac-setup ─────────────────── (Skript)
 │     EAC-Kernel, signiertes systemd-boot, Boot-Eintrag, NVIDIA-Modul
 ├─ 6. Secure Boot einschalten ───── (du, im BIOS)
 ├─ 7. In den EAC-Kernel booten ──── (Skript: eac-setup boot)
 ├─ 8. eac-status ────────────────── (Skript, alle Checks müssen OK sein)
 └─ 9. Epic Games Launcher ───────── (Skript installiert, du meldest dich an)
```

**Danach, zum Spielen:** Im normalen CachyOS `sudo fortnite-eac` starten. Das bootet in den EAC-Kernel. Dort den Launcher öffnen und Fortnite starten. **Nach dem Spielen neu starten**, dann bist du wieder im normalen System.

> Wähl den EAC-Kernel **nicht selbst** im Limine-, GRUB- oder rEFInd-Menü aus. Dann scheitern die EAC-Prüfungen.

---

## BIOS-Einstellungen

Die Namen unterscheiden sich je nach Hersteller. Beispiel: **Gigabyte (Intel, B660)**, Advanced Mode mit `F2`:

| Einstellung | Wo (typisch) | Wert |
|---|---|---|
| Intel PTT / AMD fTPM (TPM 2.0) | Settings → Miscellaneous | Enabled |
| VT-d (Intel) / IOMMU (AMD) | Settings → Miscellaneous | Enabled |
| CSM Support | Boot | **Disabled** |
| Secure Boot Mode | Boot → Secure Boot | Custom |
| Setup Mode | Boot → Secure Boot → Key Management | „Reset to Setup Mode“ bzw. „Delete All Secure Boot Variables“ |
| Secure Boot | Boot → Secure Boot | erst **Disabled**, nach `eac-setup` **Enabled** |

Mit `F10` speichern. Das Skript startet bei Bedarf mit `systemctl reboot --firmware-setup` direkt ins BIOS.

**Nicht verwechseln:** „Intel Virtualization Technology“ (VT-x) ist ein anderer Schalter als **VT-d**.

---

## Befehle

| Befehl | Funktion | Ändert etwas? |
|---|---|---|
| `sudo fortnite-eac` | Assistent – erkennt die Phase automatisch | je nach Phase |
| `sudo fortnite-eac pruefen` | prüft alle Voraussetzungen | nein |
| `sudo fortnite-eac sichern` | legt eine Sicherung an | nur Sicherung |
| `sudo fortnite-eac einrichten` | komplette Einrichtung | **ja** |
| `sudo fortnite-eac starten` | bootet einmalig in den EAC-Kernel | Neustart |
| `sudo fortnite-eac status` | `eac-status` im EAC-Kernel | nein |
| `sudo fortnite-eac launcher` | installiert den Epic Games Launcher | **ja** |
| `sudo fortnite-eac notfall` | stellt die Boot-Konfiguration aus der Sicherung wieder her | **ja**, mit Rückfragen |
| `sudo fortnite-eac entfernen` | deinstalliert den EAC-Kernel | **ja** |
| `sudo fortnite-eac zettel` | schreibt den Notfallzettel neu | nur Datei |
| `fortnite-eac hilfe` | Hilfe | nein |

Die Option **`--probelauf`** (oder `--dry-run`) zeigt bei jedem Befehl nur an, was passieren würde.

### Systembefehle, die das Skript ausführt

| Phase | Befehle |
|---|---|
| IOMMU-Korrektur | Zeile in `/etc/default/limine` anhängen, `limine-update` (bzw. `grub-mkconfig` / `sdboot-manage gen`) |
| einrichten | `pacman -Syu`, `pacman -S sbctl cachyos-eac-signing-key`, `sbctl create-keys`, `sbctl enroll-keys --microsoft --custom` (nur ASUS/Gigabyte), `eac-setup`, `pacman -S linux-cachyos-eac-nvidia-open` (o. ä.), `sbctl verify` |
| starten | `eac-setup boot` |
| status | `eac-status` |
| launcher | `paru -S epic-games-launcher-bin` **oder** `flatpak install flathub com.epicgames.launcher` |
| notfall | `efibootmgr -N`, `efibootmgr -o <alte Reihenfolge>`, Bootloader-Konfiguration zurückkopieren |
| entfernen | `pacman -Rns linux-cachyos-eac…`, `sbctl verify` |

Der Epic Games Launcher kommt für Arch/CachyOS nur aus **inoffiziellen Community-Paketen** (AUR bzw. Flathub). Epic selbst bietet bisher nur ein `.deb` an.

---

## Log, Sicherungen, Notfallzettel

| Was | Wo |
|---|---|
| Log (jeder Lauf, mit Zeitstempel, Befehlen und Rückgabewerten) | `/var/log/fortnite-eac/fortnite-eac-<Datum>.log` |
| Sicherung (Boot-Reihenfolge, Secure-Boot-Variablen, Bootloader-Konfiguration, Paketliste) | `/var/backups/fortnite-eac/<Datum>/` |
| Originalzustand (erste Sicherung, wird nie überschrieben) | `/var/backups/fortnite-eac/original` |
| Notfallzettel | `/root/FORTNITE-EAC-NOTFALL.txt` und `<EFI-Partition>/FORTNITE-EAC-NOTFALL.txt` |

Wenn Snapper eingerichtet ist, legt das Skript vor Änderungen zusätzlich einen Snapshot an.

**Tipp:** Mach ein Handyfoto vom Notfallzettel. Wenn der PC nicht startet, kannst du ihn sonst nicht lesen.

---

## Notfall

| Problem | Lösung |
|---|---|
| PC startet in den falschen Eintrag | systemd-boot: beim Start **Leertaste** halten. Limine/rEFInd/GRUB: einfach neu starten. Danach `sudo fortnite-eac notfall` |
| „Secure Boot Violation“ / PC startet nicht | BIOS → **Secure Boot aus** → Linux startet wieder. Danach `sudo fortnite-eac notfall` |
| Auch das hilft nicht | BIOS → „Restore Factory Keys“, Secure Boot aus |
| Windows fragt nach dem BitLocker-Schlüssel | Schlüssel unter https://account.microsoft.com/devices/recoverykey, das ist normal |
| LUKS fragt nach dem Passwort | Passwort eingeben, danach `systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <Gerät>` |
| Gar nichts startet | CachyOS-Live-USB → einhängen → `arch-chroot` → `fortnite-eac notfall` (Details im Notfallzettel) |
| Fortnite: „System nicht unterstützt“ | Meist der falsche Boot-Eintrag. `sudo fortnite-eac starten`, dann `sudo eac-status` |

---

## Bekannte Besonderheiten

- **ASUS/Gigabyte:** `--firmware-builtin` führt dort zu doppelten Schlüsseleinträgen. Das Skript trägt die Schlüssel deshalb mit `sbctl enroll-keys --microsoft --custom` ein, wie es das CachyOS-Wiki vorschreibt.
- **Gigabyte meldet nach dem Eintragen weiter „Setup Mode“:** Die Firmware übernimmt die Schlüssel erst nach einem Neustart. Das Skript startet deshalb vor `eac-setup` neu. Danach erkennt `eac-setup` das vorhandene Zertifikat und trägt es nicht doppelt ein.
- **Intel: VT-d an, aber IOMMU aus:** Der Kernel braucht `intel_iommu=on`. Das Skript erkennt das an der ACPI-Tabelle `DMAR` und setzt den Parameter automatisch.
- **DKMS-Treiber** (z. B. VirtualBox) laden im EAC-Kernel nicht. Im normalen Kernel funktionieren sie weiter. `linux-cachyos-eac-headers` nicht installieren.
- **Kontrolle vor Secure Boot:** Das Skript prüft, dass „CachyOS EAC CA“ **genau einmal** in der Datenbank steht. Sonst hält es an.

---

## Rückgängig machen

```bash
sudo fortnite-eac entfernen      # EAC-Kernel und -Module deinstallieren
sudo fortnite-eac notfall        # Boot-Reihenfolge/-Konfiguration zurücksetzen
```

Die eigenen Secure-Boot-Schlüssel und das CachyOS-Zertifikat bleiben eingetragen, sie stören nicht. Wer sie loswerden will, macht das im BIOS (Secure Boot aus, „Restore Factory Keys“).

---

## Quellen

- CachyOS Wiki – Easy Anti-Cheat (Linux v2): https://wiki.cachyos.org/configuration/easy_anti_cheat/
- CachyOS Wiki – Secure Boot Setup: https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2: https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## Lizenz

[MIT](LICENSE) – jeder darf das Skript nutzen, verändern und weitergeben, auch kommerziell, solange der Lizenzhinweis erhalten bleibt.

## Haftungsausschluss

Dieses Skript verändert Secure-Boot-Schlüssel und die Boot-Konfiguration. Es legt Sicherungen an und fragt vor riskanten Schritten nach, trotzdem gibt es **keine Garantie**. Lies den Notfallzettel, bevor du startest. Fortnite und Easy Anti-Cheat sind Marken von Epic Games, Inc.
