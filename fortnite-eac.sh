#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.sh  –  Fortnite (Easy Anti-Cheat Linux v2) auf CachyOS einrichten
# =============================================================================
#  Stand: Dezember 2026. Grundlage: offizielle CachyOS-Wiki-Anleitung
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  Was das Skript macht (Kurzfassung):
#    1. prüfen    – Hardware/Firmware/System auf die EAC-v2-Anforderungen prüfen
#                   (fehlt bei Intel nur 'intel_iommu=on', setzt 'einrichten' ihn automatisch)
#    2. sichern   – Boot-Einträge, Secure-Boot-Schlüssel, Bootloader-Konfig sichern
#    3. einrichten– System aktualisieren, offizielles "eac-setup" von CachyOS ausführen,
#                   passende NVIDIA/ZFS/r8125-Module für den EAC-Kernel installieren
#    4. starten   – einmalig in den signierten EAC-Kernel booten ("eac-setup boot")
#    5. status    – im EAC-Kernel "eac-status" ausführen (alle Checks müssen OK sein)
#    6. launcher  – Epic Games Launcher (Linux Preview) installieren
#    notfall      – Boot-Reihenfolge/Bootloader-Konfig aus der Sicherung zurückholen
#    entfernen    – EAC-Kernel und -Module wieder deinstallieren
#
#  Ohne Argument startet ein Assistent, der erkennt, in welcher Phase du bist.
#  Option --probelauf (oder --dry-run): zeigt nur, was passieren würde.
#
#  Log:        /var/log/fortnite-eac/fortnite-eac-<Datum>.log
#  Sicherung:  /var/backups/fortnite-eac/<Datum>/
#  Notfallzettel: /root/FORTNITE-EAC-NOTFALL.txt  (+ Kopie auf der EFI-Partition)
# =============================================================================

set -u   # bewusst ohne pipefail: "grep -q" in Pipes würde sonst zufällig falsch melden

VERSION="1.4"
SELF_NAME="fortnite-eac"
INSTALL_PATH="/usr/local/sbin/${SELF_NAME}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG_DIR="/var/log/fortnite-eac"
LOG="${LOG_DIR}/fortnite-eac-${STAMP}.log"
BACKUP_ROOT="/var/backups/fortnite-eac"
BACKUP_DIR="${BACKUP_ROOT}/${STAMP}"
NOTFALL_FILE="/root/FORTNITE-EAC-NOTFALL.txt"
DRY_RUN=0

EFI_GLOBAL_GUID="8be4df61-93ca-11d2-aa0d-00e098032b8c"

# -----------------------------------------------------------------------------
# Ausgabe & Log
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

_log_file() { [[ -n "${LOG:-}" && -w "$(dirname "$LOG")" ]] && printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG"; }
info()  { printf '%s[INFO]%s  %s\n' "$C_BLU" "$C_RST" "$*"; _log_file INFO "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; _log_file OK "$*"; }
warn()  { printf '%s[WARN]%s  %s\n' "$C_YEL" "$C_RST" "$*"; _log_file WARN "$*"; }
fail()  { printf '%s[FEHLER]%s %s\n' "$C_RED" "$C_RST" "$*"; _log_file FEHLER "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file ABSCHNITT "$*"; }

# Ja/Nein-Frage. $1 = Frage, $2 = Standard (j/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "j" ]] && hint="[J/n]" || hint="[j/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      j|ja|y|yes) _log_file FRAGE "$q -> ja";  return 0 ;;
      n|nein|no)  _log_file FRAGE "$q -> nein"; return 1 ;;
    esac
  done
}

# Befehl ausführen, Ausgabe live zeigen UND ins Log schreiben.
# "script" behält das Terminal, damit interaktive Programme (pacman, eac-setup) normal funktionieren.
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file BEFEHL "$cmd"
  if (( DRY_RUN )); then
    printf '%s[PROBELAUF]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
    return 0
  fi
  printf '%s$ %s%s\n' "$C_BLD" "$cmd" "$C_RST"
  local rc
  if command -v script >/dev/null 2>&1; then
    script -q -e -f -a "$LOG" -c "$cmd"
    rc=$?
  else
    "$@" 2>&1 | tee -a "$LOG"
    rc=${PIPESTATUS[0]}
  fi
  _log_file RC "$rc  ($cmd)"
  return "$rc"
}

# Wie run(), aber bei Fehler fragen ob weiter / abbrechen.
run_or_ask() {
  if ! run "$@"; then
    fail "Befehl fehlgeschlagen: $*"
    fail "Details im Log: $LOG"
    if ask "Trotzdem weitermachen? (Nein = sauber abbrechen)" n; then
      return 0
    fi
    notfall_hinweis
    exit 1
  fi
}

# Nur lesen + ins Log (für Diagnoseausgaben, nie verändernd)
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "Abgebrochen mit Strg+C."
  notfall_hinweis
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# Hilfsfunktionen: Zustand erkennen
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Bitte mit sudo starten:  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.sh v${VERSION}  –  Start: $(date)"
    echo " Aufruf: $0 ${ARGS_ORIG:-}"
    echo " Benutzer: ${SUDO_USER:-root}   Kernel: $(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "Log-Datei: $LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # Liest das Datenbyte einer globalen EFI-Variable (SecureBoot, SetupMode). Ausgabe: 0/1/leer
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# Gehört der laufende Kernel zum EAC-Paket?
running_eac_kernel() {
  local owner
  owner="$(pacman -Qoq "/usr/lib/modules/$(uname -r)" 2>/dev/null | head -n1)"
  [[ "$owner" == linux-cachyos-eac* ]] || [[ "$(uname -r)" == *eac* ]]
}

sbctl_has_keys() {
  command -v sbctl >/dev/null 2>&1 && [[ -d /var/lib/sbctl/keys || -d /usr/share/secureboot/keys ]]
}

esp_path() {
  local p
  p="$(bootctl --print-esp-path 2>/dev/null)" && [[ -n "$p" ]] && { echo "$p"; return; }
  for p in /boot/efi /efi /boot; do
    if mountpoint -q "$p" 2>/dev/null && [[ "$(findmnt -no FSTYPE "$p")" == "vfat" ]]; then
      echo "$p"; return
    fi
  done
  echo ""
}

detect_bootloader() {
  local esp; esp="$(esp_path)"
  if [[ -f /boot/limine.conf || -f /boot/limine/limine.conf || -f "${esp}/limine.conf" || -f "${esp}/EFI/limine/limine.conf" ]] \
     || pkg_installed limine; then
    echo "limine"
  elif [[ -d "${esp}/EFI/refind" ]]; then
    echo "refind"
  elif [[ -d "${esp}/loader/entries" ]] && bootctl is-installed >/dev/null 2>&1; then
    echo "systemd-boot"
  elif [[ -f /boot/grub/grub.cfg ]] || pkg_installed grub; then
    echo "grub"
  else
    echo "unbekannt"
  fi
}

# -----------------------------------------------------------------------------
# IOMMU-Korrektur: VT-d ist im BIOS an, aber der Kernel schaltet die Intel-IOMMU
# nicht selbst ein -> Kernel-Parameter "intel_iommu=on" setzen.
# Rückgabe: 0 = nichts zu tun / erledigt ohne Neustart, 2 = geändert, Neustart nötig
# -----------------------------------------------------------------------------
iommu_aktiv() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_aktiv && return 0
  title "IOMMU-Korrektur"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "In der Kernel-Befehlszeile steht 'intel_iommu=off' bzw. 'iommu=off' – das muss raus (siehe unten)."
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "Keine Intel-CPU. Bei AMD ist die IOMMU normalerweise automatisch an,"
    warn "wenn sie im BIOS ('IOMMU'/'AMD-Vi') aktiviert ist. Bitte dort prüfen."
    return 0
  fi
  # Die ACPI-Tabelle DMAR gibt es nur, wenn VT-d im BIOS wirklich an ist.
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "Die Firmware meldet KEIN VT-d (ACPI-Tabelle DMAR fehlt)."
    fail "Im BIOS ist vermutlich nur 'Intel Virtualization Technology' an, nicht 'VT-d'."
    info "Gigabyte: meist Settings -> Miscellaneous -> VT-d -> Enabled. Danach Skript erneut starten."
    return 0
  fi
  ok "VT-d ist im BIOS aktiv (DMAR vorhanden). Es fehlt nur der Kernel-Parameter 'intel_iommu=on'."
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' ist schon gesetzt, IOMMU aber trotzdem aus. Bitte 'sudo dmesg | grep -iE \"DMAR|IOMMU\"' prüfen."
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local datei="" neu_cmd=()
  case "$bl" in
    limine)
      datei="/etc/default/limine"
      [[ -f "$datei" ]] || { fail "$datei nicht gefunden."; return 0; }
      if command -v limine-update >/dev/null; then neu_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then neu_cmd=(limine-mkinitcpio)
      else fail "Weder limine-update noch limine-mkinitcpio gefunden."; return 0; fi ;;
    grub)
      datei="/etc/default/grub"; neu_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then datei="/etc/sdboot-manage.conf"; neu_cmd=(sdboot-manage gen)
      else fail "systemd-boot ohne sdboot-manage: bitte 'intel_iommu=on' manuell in die Einträge unter <ESP>/loader/entries/ eintragen."; return 0; fi ;;
    *)
      fail "Bootloader '$bl': bitte 'intel_iommu=on' manuell zur Kernel-Befehlszeile hinzufügen."; return 0 ;;
  esac

  info "Das Skript würde jetzt:"
  info "  1. $datei sichern (nach $BACKUP_ROOT/)"
  info "  2. 'intel_iommu=on' zur Kernel-Befehlszeile in $datei hinzufügen"
  info "  3. Boot-Einträge neu erzeugen: ${neu_cmd[*]}"
  info "  4. Neustart anbieten – danach Skript einfach erneut starten"
  ask "IOMMU so einschalten?" j || return 0

  if (( DRY_RUN )); then info "[PROBELAUF] keine Änderung."; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$datei").vor-iommu-${STAMP}"
  cp -a "$datei" "$bak" && ok "Sicherung: $bak"

  case "$bl" in
    limine)
      # /etc/default/limine wird als Bash eingelesen; "+=" hängt an die vorhandene Zeile an.
      printf '\n# hinzugefügt von fortnite-eac.sh (%s): IOMMU für Easy Anti-Cheat v2\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$datei" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$datei" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$datei" ;;
  esac
  _log_file AENDERUNG "intel_iommu=on in $datei eingetragen (Sicherung: $bak)"
  if ! grep -q 'intel_iommu=on' "$datei"; then
    fail "Eintrag hat nicht geklappt – Datei wird zurückgesetzt."
    cp -a "$bak" "$datei"; return 0
  fi
  run_or_ask "${neu_cmd[@]}"
  ok "IOMMU-Parameter gesetzt. Rückgängig machen:  sudo cp -a '$bak' '$datei' && sudo ${neu_cmd[*]}"
  if ask "Jetzt neu starten? (Danach: sudo ${SELF_NAME} einrichten)" j; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# Automatisch weitermachen nach Neustart (KDE-Autostart)
# Nach dem Anmelden öffnet sich eine Konsole mit dem Assistenten; du gibst nur
# dein sudo-Passwort ein. Wird entfernt, sobald alles fertig ist.
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_datei() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_an() {
  (( DRY_RUN )) && { info "[PROBELAUF] würde Autostart nach Neustart einrichten"; return 0; }
  local f u g; f="$(autostart_datei)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "Konsole nicht gefunden – nach dem Neustart bitte selbst 'sudo ${SELF_NAME}' starten."; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=Fortnite-EAC Einrichtung fortsetzen
Comment=Wird von fortnite-eac.sh angelegt und automatisch wieder entfernt
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "angelegt: $f"
  info "Nach dem Neustart geht es automatisch weiter (Konsole öffnet sich, nur sudo-Passwort eingeben)."
}

autostart_aus() {
  local f; f="$(autostart_datei)" || return 0
  # Sicherheitsnetz: nur genau diese eine Datei, niemals ein Verzeichnis
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "entfernt: $f"
  info "Automatisches Weitermachen beendet (Autostart entfernt)."
}

# -----------------------------------------------------------------------------
# 1) PRÜFEN
# -----------------------------------------------------------------------------
PRUEF_FEHLER=0
check_fail() { fail "$1"; PRUEF_FEHLER=$((PRUEF_FEHLER+1)); }

cmd_pruefen() {
  title "Systemprüfung"
  PRUEF_FEHLER=0

  # Steam Deck: laut CachyOS-Wiki NICHT verwenden (kann unbootbar werden)
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "Steam Deck erkannt ($product). Laut CachyOS-Wiki nicht unterstützt – Gerät kann unbootbar werden. ABBRUCH."
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "CachyOS erkannt"; else check_fail "Kein CachyOS (ID=${ID:-?}). Dieses Skript ist nur für CachyOS."; fi

  if [[ -d /sys/firmware/efi ]]; then ok "UEFI-Boot"; else check_fail "Kein UEFI-Boot (Legacy/BIOS). EAC v2 braucht UEFI + Secure Boot."; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "TPM 2.0 vorhanden"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "TPM 2.0 vorhanden (/dev/tpmrm0)"
  else
    check_fail "Kein TPM 2.0 gefunden. Im BIOS/UEFI aktivieren (Intel: 'PTT', AMD: 'fTPM')."
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU aktiv"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "IOMMU nicht aktiv, obwohl VT-d im BIOS an ist -> Kernel-Parameter 'intel_iommu=on' fehlt ('einrichten' behebt das)."
    else
      check_fail "IOMMU nicht aktiv. Im BIOS aktivieren (Intel: 'VT-d', AMD: 'AMD-Vi'/'IOMMU')."
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "Kernel-Parameter 'iommu=pt' gesetzt. EAC verlangt IOMMU OHNE Passthrough – Parameter entfernen."
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot: ${sb:-?} (1=an)   Setup Mode: ${sm:-?} (1=an)"
  if sbctl_has_keys; then info "sbctl-Schlüssel sind bereits vorhanden."; fi

  # Bootloader
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "Bootloader: $bl (unterstützt)";;
    grub) warn "Bootloader: GRUB – laut CachyOS nur EXPERIMENTELL. Kein verschlüsseltes /boot erlaubt.";;
    *)    check_fail "Bootloader nicht erkannt.";;
  esac

  # ESP Platz
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "EFI-Partition: $esp  (frei: ${free_mb} MiB)"
    if (( free_mb < 100 )); then warn "Wenig Platz auf der EFI-Partition (<100 MiB). Kernel + Initramfs brauchen Platz."; fi
  else
    check_fail "EFI-Partition nicht gefunden."
  fi

  # GPU / Module
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "NVIDIA (Treiber 580xx) erkannt -> braucht linux-cachyos-eac-nvidia-580xx"
    else
      info "NVIDIA erkannt -> braucht linux-cachyos-eac-nvidia-open (Turing/RTX 20 und neuer)"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "DKMS-Pakete installiert: $(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "Diese laden im EAC-Kernel NICHT (z.B. VirtualBox). Im normalen Kernel gehen sie weiter."
  fi

  # Verschlüsselung / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "LUKS-Verschlüsselung erkannt. Falls per TPM entsperrt: Passwort bereithalten – nach Schlüsselwechsel fragt das System danach."
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "Windows auf dieser EFI-Partition erkannt. BITLOCKER-WIEDERHERSTELLUNGSSCHLÜSSEL BEREITHALTEN!"
    warn "Zu finden unter: https://account.microsoft.com/devices/recoverykey"
  fi

  # Mainboard-Hersteller (ASUS/Gigabyte-Hinweis aus dem Wiki)
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "Mainboard: ${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "ASUS/Gigabyte: Laut Wiki kann '--firmware-builtin' beim Schlüssel-Eintragen 'Secure Boot Violation' auslösen."
    warn "Das Skript trägt die Schlüssel deshalb automatisch OHNE --firmware-builtin ein."
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( PRUEF_FEHLER > 0 )); then
    fail "$PRUEF_FEHLER Problem(e) gefunden. Bitte erst beheben (meist im BIOS/UEFI)."
    return 1
  fi
  ok "Grundvoraussetzungen erfüllt."
  return 0
}

# -----------------------------------------------------------------------------
# 2) SICHERN
# -----------------------------------------------------------------------------
cmd_sichern() {
  title "Sicherung anlegen"
  if (( DRY_RUN )); then info "[PROBELAUF] würde sichern nach $BACKUP_DIR"; return 0; fi
  mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
  local esp; esp="$(esp_path)"

  efibootmgr -v            > "$BACKUP_DIR/efibootmgr-v.txt" 2>&1
  efibootmgr | awk -F': ' '/^BootOrder/{print $2}' > "$BACKUP_DIR/bootorder.txt"
  cat /proc/cmdline        > "$BACKUP_DIR/cmdline.txt"
  uname -r                 > "$BACKUP_DIR/kernel.txt"
  pacman -Q                > "$BACKUP_DIR/pakete.txt"
  lsblk -f                 > "$BACKUP_DIR/lsblk.txt" 2>&1
  detect_bootloader        > "$BACKUP_DIR/bootloader.txt"
  echo "$esp"              > "$BACKUP_DIR/esp.txt"

  # Secure-Boot-Variablen (nur zur Dokumentation – Wiederherstellung geht im BIOS: "Werkseinstellungen-Schlüssel")
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # Bootloader-Konfiguration
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" zeigt immer auf die ERSTE Sicherung (Originalzustand) und wird nie überschrieben
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "Sicherung: $BACKUP_DIR"
  info "Originalzustand bleibt verlinkt unter: $BACKUP_ROOT/original"

  # Btrfs-Snapshot, falls snapper eingerichtet ist
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "vor fortnite-eac ${STAMP}" >> "$LOG" 2>&1; then
      ok "Snapper-Snapshot angelegt (kann z.B. über Limine-Snapshot-Menü zurückgespielt werden)."
    fi
  fi
}

# -----------------------------------------------------------------------------
# Notfallzettel
# -----------------------------------------------------------------------------
notfall_zettel_schreiben() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTFALL_FILE" <<EOF
=====================================================================
 NOTFALLZETTEL – Fortnite/EAC-Einrichtung auf CachyOS   (${STAMP})
=====================================================================
Sicherung:  ${BACKUP_ROOT}/original   (Originalzustand)
Logs:       ${LOG_DIR}/

1) PC startet, aber direkt in den EAC-Kernel / falscher Eintrag
   - systemd-boot: Beim Start LEERTASTE gedrückt halten -> Menü erscheint
     -> normalen "CachyOS"-Eintrag wählen.
   - Limine/rEFInd/GRUB: Ein einfacher Neustart reicht (EAC war nur einmalig).
   - Danach:  sudo ${INSTALL_PATH} notfall

2) "Secure Boot Violation" / "Invalid signature" / PC startet gar nicht
   - Ins BIOS/UEFI (meist ENTF, F2 oder F12 beim Start)
   - Secure Boot -> AUSSCHALTEN -> speichern -> neu starten
   - Linux startet dann wieder normal.
   - Danach:  sudo ${INSTALL_PATH} notfall
   - Falls auch das nicht geht: Im BIOS "Restore Factory Keys" /
     "Install default Secure Boot keys" wählen, dann Secure Boot aus.
   - ASUS/Gigabyte: Bekanntes Problem mit "--firmware-builtin".
     Schlüssel neu eintragen ohne diese Option:
       sudo sbctl enroll-keys --microsoft --custom   (vorher Setup Mode im BIOS)

3) Windows fragt nach BitLocker-Wiederherstellungsschlüssel
   - Schlüssel unter https://account.microsoft.com/devices/recoverykey
     (Handy/anderer PC). Das ist normal nach Secure-Boot-Änderungen.

4) Festplattenverschlüsselung (LUKS mit TPM) fragt nach Passwort
   - Normales LUKS-Passwort eingeben. Danach TPM-Bindung neu:
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <GERÄT>

5) Gar nichts startet mehr (Rettung per USB-Stick)
   - CachyOS-Live-USB booten (Secure Boot im BIOS vorher aus)
   - Root-Partition einhängen, z.B. (Btrfs):
       sudo mount -o subvol=@ /dev/<ROOT> /mnt
       sudo mount /dev/<EFI-PARTITION> /mnt/boot      (bzw. /mnt/boot/efi)
       sudo arch-chroot /mnt
       ${INSTALL_PATH} notfall
   - Oder EAC-Kernel entfernen:   ${INSTALL_PATH} entfernen

6) Fortnite sagt "System nicht unterstützt"
   - Meist falscher Boot-Eintrag. Mit "sudo ${INSTALL_PATH} starten" booten,
     dann "sudo eac-status" – alles muss [ OK ] sein.
   - "2 signatures"/"Database Key"-Warnung: sbctl hat EAC-Dateien neu signiert.
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTFALL_FILE"
  ok "Notfallzettel: $NOTFALL_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTFALL_FILE" "$esp/FORTNITE-EAC-NOTFALL.txt" 2>/dev/null \
      && info "Kopie auf der EFI-Partition (auch vom Live-USB/Windows lesbar): $esp/FORTNITE-EAC-NOTFALL.txt"
  fi
  warn "Tipp: Mach ein Handyfoto von $NOTFALL_FILE – im Notfall hast du keinen Bildschirm mit Linux."
}

notfall_hinweis() {
  echo
  printf '%s>>> Im Notfall:%s  sudo %s notfall   |  Zettel: %s  |  Log: %s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTFALL_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "Skript installiert nach $INSTALL_PATH (überall aufrufbar als 'sudo ${SELF_NAME}')."
  fi
}

# -----------------------------------------------------------------------------
# 3) EINRICHTEN
# -----------------------------------------------------------------------------
cmd_einrichten() {
  title "Einrichtung (Phase 1)"
  fix_iommu; [[ $? -eq 2 ]] && { info "Bitte nach dem Neustart erneut starten: sudo ${SELF_NAME} einrichten"; exit 0; }
  cmd_pruefen || { ask "Prüfung hat Probleme gefunden. Trotzdem fortfahren?" n || exit 1; }

  cmd_sichern
  self_install
  notfall_zettel_schreiben

  # Setup Mode nötig, wenn noch keine sbctl-Schlüssel existieren
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "Setup Mode erforderlich"
    cat <<EOF
Deine Firmware ist NICHT im "Setup Mode" und es gibt noch keine eigenen Schlüssel.
CachyOS muss eigene Secure-Boot-Schlüssel + das "CachyOS EAC CA"-Zertifikat eintragen.
Dazu brauchst du den Setup Mode. So geht's:

  1. Gleich startet der PC ins BIOS/UEFI.
  2. Unter "Secure Boot" (oft unter Boot/Security/Advanced):
       - Secure Boot: AUS lassen bzw. ausschalten
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         oder "Reset to Setup Mode"
         (NICHT "Restore Factory Keys" – das ist die Gegenrichtung)
  3. Speichern, CachyOS starten, dann wieder:  sudo ${SELF_NAME} einrichten

Keine Sorge: Microsoft-Schlüssel werden danach wieder mit eingetragen
(Windows, Grafikkarten-Firmware usw. funktionieren weiter).
EOF
    if ask "Jetzt ins BIOS/UEFI neu starten?" j; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "Firmware ist im Setup Mode."
  sbctl_has_keys && ok "Vorhandene sbctl-Schlüssel werden weiterverwendet."

  title "System aktualisieren"
  info "eac-setup braucht cachyos-settings >= 1.4.4 – daher zuerst komplettes Update."
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "'eac-setup' nicht gefunden – cachyos-settings zu alt?"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "eac-setup weiterhin nicht da. Abbruch."; notfall_hinweis; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # ASUS/Gigabyte: laut CachyOS-Wiki Schlüssel OHNE --firmware-builtin eintragen
  # (sonst doppelte Einträge / "Secure Boot Violation"). Danach erkennt eac-setup
  # die vorhandenen sbctl-Schlüssel und übernimmt den Rest.
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "Schlüssel eintragen (Sonderweg ASUS/Gigabyte)"
    cat <<EOF
Mainboard: ${vendor}
Laut CachyOS-Wiki gilt für ASUS- und Gigabyte-Boards: Schlüssel mit
  sbctl enroll-keys --microsoft --custom
eintragen, also OHNE --firmware-builtin. Das Skript macht jetzt:
  1. sbctl + cachyos-eac-signing-key installieren (EAC-Zertifikat für sbctl)
  2. sbctl create-keys          (deine eigenen Schlüssel erzeugen)
  3. sbctl enroll-keys --microsoft --custom
     (deine Schlüssel + Microsoft + CachyOS EAC CA in die Firmware)
Danach läuft eac-setup mit den vorhandenen Schlüsseln weiter.
EOF
    ask "Schlüssel jetzt so eintragen?" j || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA eingetragen."
      else
        fail "CachyOS EAC CA fehlt in der Liste. Bitte Ausgabe oben + Log prüfen, nicht weitermachen."
        notfall_hinweis; exit 1
      fi
      if setup_mode_on; then
        # Gigabyte (AMI) übernimmt die neuen Schlüssel erst nach einem Neustart.
        # eac-setup würde sonst erneut eintragen wollen und an den gesperrten
        # EFI-Variablen scheitern. Nach dem Neustart erkennt eac-setup, dass das
        # Zertifikat schon da ist, und überspringt das Eintragen.
        title "Neustart nötig"
        info "Schlüssel sind eingetragen. Deine Firmware übernimmt sie aber erst nach einem Neustart"
        info "(sie meldet noch 'Setup Mode'). Danach geht es automatisch mit eac-setup weiter."
        info "Secure Boot bleibt dabei AUS – im BIOS ist jetzt nichts zu tun."
        autostart_an
        ask "Jetzt neu starten?" j && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # Schutz: Schlüssel + Zertifikat sind schon da, aber die Firmware bleibt im Setup Mode.
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "Die Schlüssel sind eingetragen, aber die Firmware meldet auch nach dem Neustart noch 'Setup Mode'."
    fail "eac-setup würde dann erneut eintragen wollen und scheitern. Darum hier Stopp."
    info "Bitte im BIOS unter Boot -> Secure Boot fotografieren (v.a. 'System Mode' / 'Secure Boot Mode') und schicken."
    notfall_hinweis; exit 1
  fi

  title "Offizielles CachyOS eac-setup"
  cat <<EOF
eac-setup macht laut CachyOS-Wiki:
  - "CachyOS EAC CA" in die Secure-Boot-Datenbank eintragen (deine Schlüssel bleiben)
  - linux-cachyos-eac (signierter Kernel) + systemd-boot-cachyos-signed installieren
  - deine normalen Kernel mit deinem eigenen Schlüssel signieren
  - einen eigenen Boot-Eintrag "CachyOS (EAC)" anlegen
Deine normalen Boot-Einträge bleiben erhalten.
EOF
  ask "eac-setup jetzt ausführen?" j || exit 0
  run_or_ask eac-setup

  # Zusatzmodule für den EAC-Kernel (DKMS geht dort nicht)
  title "Treibermodule für den EAC-Kernel"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "Benötigt: ${pk[*]}"
    info "(NVIDIA: -open = Turing/RTX 20+ ; -580xx = Maxwell/Pascal/Volta, z.B. GTX 900/1000)"
    if ask "Diese Pakete installieren?" j; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "Keine Zusatzmodule nötig."
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "linux-cachyos-eac-headers ist installiert – laut Wiki NICHT installieren (DKMS würde versuchen zu bauen)."
    ask "linux-cachyos-eac-headers entfernen?" j && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "Kontrolle"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local anzahl; anzahl="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$anzahl" == "1" ]]; then
      ok "CachyOS EAC CA steht genau einmal in der Secure-Boot-Datenbank."
    elif [[ "$anzahl" == "0" ]]; then
      fail "CachyOS EAC CA fehlt. Secure Boot NICHT einschalten. Log prüfen, ggf. 'sudo eac-setup' erneut."
      notfall_hinweis; exit 1
    else
      fail "CachyOS EAC CA steht ${anzahl}x in der Datenbank (bekanntes Gigabyte/ASUS-Problem)."
      fail "Secure Boot NICHT einschalten. Bitte das Log schicken."
      notfall_hinweis; exit 1
    fi
  fi

  title "Nächster Schritt"
  if secure_boot_on; then
    ok "Secure Boot ist bereits an."
    if ask "Jetzt einmalig in den EAC-Kernel booten?" j; then cmd_starten; fi
  else
    cat <<EOF
Jetzt Secure Boot im BIOS/UEFI EINSCHALTEN:
  1. PC startet gleich ins BIOS/UEFI
  2. Secure Boot -> AN  (Modus "Custom/User" ist ok)
  3. Speichern. Normales CachyOS startet.
  4. Dann:  sudo ${SELF_NAME}      (Assistent macht weiter)

Wenn danach nichts startet -> Notfallzettel Punkt 2 (Secure Boot wieder aus).
EOF
    autostart_an
    ask "Jetzt ins BIOS/UEFI neu starten?" j && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) STARTEN (in EAC-Kernel booten)
# -----------------------------------------------------------------------------
cmd_starten() {
  title "In den EAC-Kernel booten"
  secure_boot_on || { fail "Secure Boot ist aus. Erst im BIOS einschalten."; return 1; }
  info "Wichtig: EAC-Kernel NICHT aus dem Limine/GRUB-Menü wählen – dann scheitern die Checks."
  info "Nach dem Neustart: Terminal öffnen ->  sudo ${SELF_NAME} status"
  ask "Jetzt neu starten (eac-setup boot)?" j || return 0
  autostart_an
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) STATUS
# -----------------------------------------------------------------------------
cmd_status() {
  title "EAC-Status"
  info "Kernel: $(uname -r)"
  info "Secure Boot: $(secure_boot_on && echo an || echo AUS)   Lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "Laufender Kernel ist der EAC-Kernel."; else warn "Du bist NICHT im EAC-Kernel (eac-status wird Fehler zeigen)."; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "Alle Checks bestanden – Fortnite sollte starten."
      return 0
    fi
    warn "Nicht alle Checks bestanden. Siehe Ausgabe oben und Notfallzettel Punkt 6."
    return 1
  else
    fail "eac-status nicht gefunden (cachyos-settings >= 1.4.2 nötig)."
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) LAUNCHER
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher (Linux Preview)"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "Bitte mit sudo als normaler Benutzer starten (nicht direkt als root)."; return 1; }
  cat <<EOF
Epic bietet offiziell nur ein .deb (Ubuntu/Debian). Für CachyOS gibt es zwei
inoffizielle, von der Community gepflegte Pakete:
  1) AUR: epic-games-launcher-bin   (nimmt das offizielle Epic-AppImage)
  2) Flatpak: com.epicgames.launcher (Flathub)
Danach: Launcher öffnen, anmelden, Fortnite installieren – EAC v2 wird
automatisch mitinstalliert. Turniere sind unter Linux derzeit gesperrt.
EOF
  local wahl
  read -r -p "Auswahl [1=AUR (Standard), 2=Flatpak, 0=überspringen]: " wahl </dev/tty
  _log_file FRAGE "Launcher-Auswahl: ${wahl:-1}"
  case "${wahl:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "Weder paru noch yay gefunden. Installiere zuerst:  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "Übersprungen." ;;
  esac
}

# -----------------------------------------------------------------------------
# NOTFALL
# -----------------------------------------------------------------------------
cmd_notfall() {
  title "NOTFALL-Modus"
  autostart_aus
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "Keine Sicherung gefunden in $BACKUP_ROOT."
    info "Manuelle Hilfe: $NOTFALL_FILE  (bzw. Secure Boot im BIOS ausschalten)"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "Verwende Sicherung: $src"
  info "Was jetzt passiert (jeweils mit Rückfrage):"
  info "  a) einmaligen 'BootNext' löschen"
  info "  b) ursprüngliche Boot-Reihenfolge wiederherstellen"
  info "  c) Bootloader-Konfiguration (systemd-boot loader.conf / limine.conf) zurückspielen"
  info "  d) optional: EAC-Kernel deinstallieren"
  info "Secure-Boot-Schlüssel werden NICHT angefasst (das geht sicher nur im BIOS)."

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) BootNext löschen?" j && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # Nur Einträge übernehmen, die es noch gibt
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neu; neu="$(IFS=,; echo "${valid[*]}")"
      info "Aktuell: $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   Original: $neu"
      ask "b) Original-Boot-Reihenfolge setzen?" j && run efibootmgr -o "$neu"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) systemd-boot loader.conf aus Sicherung zurückspielen (Standard-Eintrag/Timeout)?" j; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.vor-notfall-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf wiederhergestellt (Timeout/Default wie vorher). EAC-Eintrag bleibt im Menü wählbar."
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) $dst aus Sicherung zurückspielen?" n && {
        run cp -a "$dst" "${dst}.vor-notfall-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) EAC-Kernel komplett entfernen?" n; then
    cmd_entfernen
  fi
  ok "Notfall-Schritte erledigt. Nach Neustart sollte dein normales CachyOS starten."
  info "Falls 'Secure Boot Violation': Secure Boot im BIOS aus – siehe $NOTFALL_FILE"
}

# -----------------------------------------------------------------------------
# ENTFERNEN
# -----------------------------------------------------------------------------
cmd_entfernen() {
  title "EAC-Kernel entfernen"
  autostart_aus
  if running_eac_kernel; then
    fail "Du bist gerade im EAC-Kernel. Erst normal booten, dann entfernen."
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "Keine EAC-Kernelpakete installiert."; return 0; fi
  info "Wird entfernt: ${pk[*]}"
  info "Bleibt: systemd-boot-cachyos-signed, deine Secure-Boot-Schlüssel und die CachyOS EAC CA"
  info "(alles harmlos; der signierte Bootloader zu entfernen könnte bei aktivem Secure Boot den Start verhindern)."
  ask "Fortfahren?" n || return 0
  cmd_sichern
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "Übrig gebliebene Boot-Einträge: $stale  (können gelöscht werden)"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "Firmware-Eintrag 'CachyOS EAC' existiert noch. Entfernen mit: sudo efibootmgr -b <NUMMER> -B"
  ok "EAC-Kernel entfernt."
}

# -----------------------------------------------------------------------------
# ASSISTENT
# -----------------------------------------------------------------------------
cmd_assistent() {
  title "Fortnite-auf-CachyOS-Assistent"
  if ! pkg_installed linux-cachyos-eac; then
    info "Phase: noch nicht eingerichtet."
    cmd_einrichten
  elif ! secure_boot_on; then
    info "Phase: EAC installiert, aber Secure Boot ist AUS."
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local anzahl; anzahl="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$anzahl" != "1" ]]; then
        fail "CachyOS EAC CA steht ${anzahl}x in der Secure-Boot-Datenbank (soll: genau 1x)."
        fail "Secure Boot NICHT einschalten. Bitte das Log schicken: $LOG"
        notfall_hinweis; return 1
      fi
      ok "CachyOS EAC CA steht genau einmal in der Datenbank – Secure Boot kann an."
    fi
    info "-> Im BIOS/UEFI: Boot -> Secure Boot -> Secure Boot: Enabled -> mit F10 speichern."
    autostart_an
    ask "Jetzt ins BIOS/UEFI neu starten?" j && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "Phase: alles eingerichtet, du bist im normalen Kernel."
    cmd_starten
  else
    info "Phase: du bist im EAC-Kernel."
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "Epic Games Launcher jetzt installieren?" j && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_aus
        ok "Einrichtung abgeschlossen. Launcher öffnen, anmelden, Fortnite installieren – viel Spaß!"
        info "Nächstes Mal: im normalen CachyOS 'sudo ${SELF_NAME}' -> bootet in den EAC-Kernel."
      fi
      info "Nach dem Spielen einfach neu starten -> zurück in dein normales CachyOS."
    fi
  fi
  notfall_hinweis
}

hilfe() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

Aufruf:  sudo $0 [befehl] [--probelauf]
  (ohne)      Assistent – erkennt die Phase automatisch
  pruefen     nur prüfen, nichts ändern
  sichern     nur Sicherung anlegen
  einrichten  komplette Einrichtung (Phase 1)
  starten     einmalig in den EAC-Kernel booten
  status      eac-status im EAC-Kernel
  launcher    Epic Games Launcher installieren
  notfall     Boot-Konfiguration aus Sicherung wiederherstellen
  entfernen   EAC-Kernel deinstallieren
  zettel      Notfallzettel (neu) schreiben
  hilfe       diese Hilfe
EOF
}

# -----------------------------------------------------------------------------
# Hauptprogramm
# -----------------------------------------------------------------------------
ARGS_ORIG="$*"
BEFEHL=""
for a in "$@"; do
  case "$a" in
    --probelauf|--dry-run|-n) DRY_RUN=1 ;;
    -h|--help|hilfe) hilfe; exit 0 ;;
    *) BEFEHL="$a" ;;
  esac
done

need_root "$@"
setup_logging
(( DRY_RUN )) && warn "PROBELAUF: Es wird nichts verändert."

case "${BEFEHL:-assistent}" in
  assistent)  cmd_assistent ;;
  pruefen)    cmd_pruefen ;;
  sichern)    cmd_sichern ;;
  einrichten) cmd_einrichten ;;
  starten)    cmd_starten ;;
  status)     cmd_status ;;
  launcher)   cmd_launcher ;;
  notfall)    cmd_notfall ;;
  entfernen)  cmd_entfernen ;;
  zettel)     cmd_sichern; notfall_zettel_schreiben ;;
  *) fail "Unbekannter Befehl: $BEFEHL"; hilfe; exit 1 ;;
esac
rc=$?
info "Fertig (Rückgabewert $rc). Log: $LOG"
exit $rc
