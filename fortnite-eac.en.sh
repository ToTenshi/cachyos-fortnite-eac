#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.en.sh  –  Set up Fortnite (Easy Anti-Cheat Linux v2) on CachyOS
# =============================================================================
#  As of December 2026. Based on the official CachyOS wiki guide:
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  What the script does (summary):
#    1. check     – check hardware/firmware/system against the EAC v2 requirements
#                   (if Intel only lacks 'intel_iommu=on', 'setup' adds it automatically)
#    2. backup    – back up boot entries, Secure Boot keys, bootloader config
#    3. setup     – update the system, run CachyOS's official "eac-setup",
#                   install the matching NVIDIA/ZFS/r8125 modules for the EAC kernel
#    4. boot      – boot once into the signed EAC kernel ("eac-setup boot")
#    5. status    – run "eac-status" in the EAC kernel (every check must be OK)
#    6. launcher  – install the Epic Games Launcher (Linux Preview)
#    rescue       – restore boot order/bootloader config from the backup
#    remove       – uninstall the EAC kernel and its modules
#
#  Without an argument, a wizard starts that detects which phase you are in.
#  Option --dry-run: only shows what would happen.
#
#  Log:            /var/log/fortnite-eac/fortnite-eac-<date>.log
#  Backup:         /var/backups/fortnite-eac/<date>/
#  Emergency notes: /root/FORTNITE-EAC-EMERGENCY.txt  (+ copy on the EFI partition)
# =============================================================================

set -u   # deliberately without pipefail: "grep -q" in pipes would otherwise report randomly wrong results

VERSION="1.4"
SELF_NAME="fortnite-eac"
INSTALL_PATH="/usr/local/sbin/${SELF_NAME}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG_DIR="/var/log/fortnite-eac"
LOG="${LOG_DIR}/fortnite-eac-${STAMP}.log"
BACKUP_ROOT="/var/backups/fortnite-eac"
BACKUP_DIR="${BACKUP_ROOT}/${STAMP}"
NOTES_FILE="/root/FORTNITE-EAC-EMERGENCY.txt"
DRY_RUN=0

EFI_GLOBAL_GUID="8be4df61-93ca-11d2-aa0d-00e098032b8c"

# -----------------------------------------------------------------------------
# Output & log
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
fail()  { printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RST" "$*"; _log_file ERROR "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file SECTION "$*"; }

# Yes/no question. $1 = question, $2 = default (y/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "y" ]] && hint="[Y/n]" || hint="[y/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      y|yes|j|ja) _log_file QUESTION "$q -> yes"; return 0 ;;
      n|no|nein)  _log_file QUESTION "$q -> no";  return 1 ;;
    esac
  done
}

# Run a command, show output live AND write it to the log.
# "script" keeps the terminal so interactive programs (pacman, eac-setup) work normally.
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file COMMAND "$cmd"
  if (( DRY_RUN )); then
    printf '%s[DRY RUN]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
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

# Like run(), but asks on failure whether to continue or abort.
run_or_ask() {
  if ! run "$@"; then
    fail "Command failed: $*"
    fail "Details in the log: $LOG"
    if ask "Continue anyway? (No = abort cleanly)" n; then
      return 0
    fi
    rescue_hint
    exit 1
  fi
}

# Read only + write to the log (for diagnostics, never changes anything)
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "Aborted with Ctrl+C."
  rescue_hint
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# Helpers: detect state
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo:  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.en.sh v${VERSION}  –  Start: $(date)"
    echo " Invocation: $0 ${ARGS_ORIG:-}"
    echo " User: ${SUDO_USER:-root}   Kernel: $(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "Log file: $LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # Reads the data byte of a global EFI variable (SecureBoot, SetupMode). Output: 0/1/empty
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# Does the running kernel belong to the EAC package?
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
    echo "unknown"
  fi
}

# -----------------------------------------------------------------------------
# IOMMU fix: VT-d is enabled in the BIOS, but the kernel does not turn on the
# Intel IOMMU by itself -> add the kernel parameter "intel_iommu=on".
# Returns: 0 = nothing to do / done without reboot, 2 = changed, reboot needed
# -----------------------------------------------------------------------------
iommu_active() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_active && return 0
  title "IOMMU fix"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "The kernel command line contains 'intel_iommu=off' or 'iommu=off' – that has to go (see below)."
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "Not an Intel CPU. On AMD the IOMMU is normally on automatically"
    warn "when it is enabled in the BIOS ('IOMMU'/'AMD-Vi'). Please check there."
    return 0
  fi
  # The ACPI table DMAR only exists when VT-d is really enabled in the BIOS.
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "The firmware reports NO VT-d (ACPI table DMAR is missing)."
    fail "Probably only 'Intel Virtualization Technology' is enabled in the BIOS, not 'VT-d'."
    info "Gigabyte: usually Settings -> Miscellaneous -> VT-d -> Enabled. Then run the script again."
    return 0
  fi
  ok "VT-d is enabled in the BIOS (DMAR present). Only the kernel parameter 'intel_iommu=on' is missing."
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' is already set, but the IOMMU is still off. Please check 'sudo dmesg | grep -iE \"DMAR|IOMMU\"'."
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local file="" regen_cmd=()
  case "$bl" in
    limine)
      file="/etc/default/limine"
      [[ -f "$file" ]] || { fail "$file not found."; return 0; }
      if command -v limine-update >/dev/null; then regen_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then regen_cmd=(limine-mkinitcpio)
      else fail "Neither limine-update nor limine-mkinitcpio found."; return 0; fi ;;
    grub)
      file="/etc/default/grub"; regen_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then file="/etc/sdboot-manage.conf"; regen_cmd=(sdboot-manage gen)
      else fail "systemd-boot without sdboot-manage: please add 'intel_iommu=on' manually to the entries in <ESP>/loader/entries/."; return 0; fi ;;
    *)
      fail "Bootloader '$bl': please add 'intel_iommu=on' to the kernel command line manually."; return 0 ;;
  esac

  info "The script would now:"
  info "  1. back up $file (to $BACKUP_ROOT/)"
  info "  2. add 'intel_iommu=on' to the kernel command line in $file"
  info "  3. regenerate the boot entries: ${regen_cmd[*]}"
  info "  4. offer a reboot – afterwards just run the script again"
  ask "Enable the IOMMU this way?" y || return 0

  if (( DRY_RUN )); then info "[DRY RUN] no change."; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$file").before-iommu-${STAMP}"
  cp -a "$file" "$bak" && ok "Backup: $bak"

  case "$bl" in
    limine)
      # /etc/default/limine is sourced as Bash; "+=" appends to the existing line.
      printf '\n# added by fortnite-eac (%s): IOMMU for Easy Anti-Cheat v2\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$file" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
  esac
  _log_file CHANGE "added intel_iommu=on to $file (backup: $bak)"
  if ! grep -q 'intel_iommu=on' "$file"; then
    fail "The change did not work – restoring the file."
    cp -a "$bak" "$file"; return 0
  fi
  run_or_ask "${regen_cmd[@]}"
  ok "IOMMU parameter set. To undo:  sudo cp -a '$bak' '$file' && sudo ${regen_cmd[*]}"
  if ask "Reboot now? (Afterwards: sudo ${SELF_NAME} setup)" y; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# Continue automatically after reboot (KDE autostart)
# After logging in, a Konsole window with the wizard opens; you only enter
# your sudo password. Removed as soon as everything is done.
# (Same file name as the German version so both can clean up after each other.)
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_file() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_on() {
  (( DRY_RUN )) && { info "[DRY RUN] would set up autostart after reboot"; return 0; }
  local f u g; f="$(autostart_file)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "Konsole not found – after the reboot please run 'sudo ${SELF_NAME}' yourself."; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=Continue Fortnite EAC setup
Comment=Created by fortnite-eac and removed automatically
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "created: $f"
  info "After the reboot it continues automatically (Konsole opens, just enter your sudo password)."
}

autostart_off() {
  local f; f="$(autostart_file)" || return 0
  # Safety net: only exactly this one file, never a directory
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "removed: $f"
  info "Automatic continuation ended (autostart removed)."
}

# -----------------------------------------------------------------------------
# 1) CHECK
# -----------------------------------------------------------------------------
CHECK_ERRORS=0
check_fail() { fail "$1"; CHECK_ERRORS=$((CHECK_ERRORS+1)); }

cmd_check() {
  title "System check"
  CHECK_ERRORS=0

  # Steam Deck: per the CachyOS wiki do NOT use (can become unbootable)
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "Steam Deck detected ($product). Not supported per the CachyOS wiki – the device can become unbootable. ABORTING."
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "CachyOS detected"; else check_fail "Not CachyOS (ID=${ID:-?}). This script is for CachyOS only."; fi

  if [[ -d /sys/firmware/efi ]]; then ok "UEFI boot"; else check_fail "No UEFI boot (legacy/BIOS). EAC v2 needs UEFI + Secure Boot."; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "TPM 2.0 present"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "TPM 2.0 present (/dev/tpmrm0)"
  else
    check_fail "No TPM 2.0 found. Enable it in the BIOS/UEFI (Intel: 'PTT', AMD: 'fTPM')."
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU active"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "IOMMU not active although VT-d is on in the BIOS -> kernel parameter 'intel_iommu=on' is missing ('setup' fixes this)."
    else
      check_fail "IOMMU not active. Enable it in the BIOS (Intel: 'VT-d', AMD: 'AMD-Vi'/'IOMMU')."
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "Kernel parameter 'iommu=pt' is set. EAC requires the IOMMU WITHOUT passthrough – remove the parameter."
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot: ${sb:-?} (1=on)   Setup Mode: ${sm:-?} (1=on)"
  if sbctl_has_keys; then info "sbctl keys already exist."; fi

  # Bootloader
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "Bootloader: $bl (supported)";;
    grub) warn "Bootloader: GRUB – only EXPERIMENTAL per CachyOS. Encrypted /boot not allowed.";;
    *)    check_fail "Bootloader not detected.";;
  esac

  # ESP space
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "EFI partition: $esp  (free: ${free_mb} MiB)"
    if (( free_mb < 100 )); then warn "Little space on the EFI partition (<100 MiB). Kernel + initramfs need room."; fi
  else
    check_fail "EFI partition not found."
  fi

  # GPU / modules
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "NVIDIA (580xx driver) detected -> needs linux-cachyos-eac-nvidia-580xx"
    else
      info "NVIDIA detected -> needs linux-cachyos-eac-nvidia-open (Turing/RTX 20 and newer)"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "DKMS packages installed: $(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "These do NOT load in the EAC kernel (e.g. VirtualBox). They keep working in the normal kernel."
  fi

  # Encryption / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "LUKS encryption detected. If unlocked via TPM: have your passphrase ready – the system will ask for it after the key change."
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "Windows detected on this EFI partition. HAVE YOUR BITLOCKER RECOVERY KEY READY!"
    warn "Find it at: https://account.microsoft.com/devices/recoverykey"
  fi

  # Mainboard vendor (ASUS/Gigabyte note from the wiki)
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "Mainboard: ${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "ASUS/Gigabyte: per the wiki, '--firmware-builtin' can cause 'Secure Boot Violation' when enrolling keys."
    warn "The script therefore enrolls the keys automatically WITHOUT --firmware-builtin."
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( CHECK_ERRORS > 0 )); then
    fail "$CHECK_ERRORS problem(s) found. Please fix them first (usually in the BIOS/UEFI)."
    return 1
  fi
  ok "Basic requirements met."
  return 0
}

# -----------------------------------------------------------------------------
# 2) BACKUP
# -----------------------------------------------------------------------------
cmd_backup() {
  title "Creating backup"
  if (( DRY_RUN )); then info "[DRY RUN] would back up to $BACKUP_DIR"; return 0; fi
  mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
  local esp; esp="$(esp_path)"

  efibootmgr -v            > "$BACKUP_DIR/efibootmgr-v.txt" 2>&1
  efibootmgr | awk -F': ' '/^BootOrder/{print $2}' > "$BACKUP_DIR/bootorder.txt"
  cat /proc/cmdline        > "$BACKUP_DIR/cmdline.txt"
  uname -r                 > "$BACKUP_DIR/kernel.txt"
  pacman -Q                > "$BACKUP_DIR/packages.txt"
  lsblk -f                 > "$BACKUP_DIR/lsblk.txt" 2>&1
  detect_bootloader        > "$BACKUP_DIR/bootloader.txt"
  echo "$esp"              > "$BACKUP_DIR/esp.txt"

  # Secure Boot variables (documentation only – restoring works in the BIOS: "factory default keys")
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # Bootloader configuration
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" always points to the FIRST backup (original state) and is never overwritten.
  # "neueste" (= latest) is shared with the German version.
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "Backup: $BACKUP_DIR"
  info "Original state stays linked at: $BACKUP_ROOT/original"

  # Btrfs snapshot if snapper is set up
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "before fortnite-eac ${STAMP}" >> "$LOG" 2>&1; then
      ok "Snapper snapshot created (can be restored e.g. via the Limine snapshot menu)."
    fi
  fi
}

# -----------------------------------------------------------------------------
# Emergency notes
# -----------------------------------------------------------------------------
write_notes() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTES_FILE" <<EOF
=====================================================================
 EMERGENCY NOTES – Fortnite/EAC setup on CachyOS   (${STAMP})
=====================================================================
Backup:  ${BACKUP_ROOT}/original   (original state)
Logs:    ${LOG_DIR}/

1) PC boots, but straight into the EAC kernel / wrong entry
   - systemd-boot: hold SPACE during startup -> menu appears
     -> choose the normal "CachyOS" entry.
   - Limine/rEFInd/GRUB: a simple reboot is enough (EAC was one-time only).
   - Afterwards:  sudo ${INSTALL_PATH} rescue

2) "Secure Boot Violation" / "Invalid signature" / PC does not boot at all
   - Enter the BIOS/UEFI (usually DEL, F2 or F12 during startup)
   - Secure Boot -> DISABLE -> save -> reboot
   - Linux then boots normally again.
   - Afterwards:  sudo ${INSTALL_PATH} rescue
   - If that does not work either: in the BIOS choose "Restore Factory Keys" /
     "Install default Secure Boot keys", then Secure Boot off.
   - ASUS/Gigabyte: known issue with "--firmware-builtin".
     Re-enroll the keys without that option:
       sudo sbctl enroll-keys --microsoft --custom   (Setup Mode in the BIOS first)

3) Windows asks for the BitLocker recovery key
   - Get the key at https://account.microsoft.com/devices/recoverykey
     (phone/other PC). This is normal after Secure Boot changes.

4) Disk encryption (LUKS with TPM) asks for a passphrase
   - Enter your normal LUKS passphrase. Then re-bind the TPM:
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <DEVICE>

5) Nothing boots any more (rescue via USB stick)
   - Boot a CachyOS live USB (disable Secure Boot in the BIOS first)
   - Mount the root partition, e.g. (Btrfs):
       sudo mount -o subvol=@ /dev/<ROOT> /mnt
       sudo mount /dev/<EFI-PARTITION> /mnt/boot      (or /mnt/boot/efi)
       sudo arch-chroot /mnt
       ${INSTALL_PATH} rescue
   - Or remove the EAC kernel:   ${INSTALL_PATH} remove

6) Fortnite says "system not supported"
   - Usually the wrong boot entry. Boot with "sudo ${INSTALL_PATH} boot",
     then "sudo eac-status" – everything must be [ OK ].
   - "2 signatures"/"Database Key" warning: sbctl re-signed the EAC files.
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTES_FILE"
  ok "Emergency notes: $NOTES_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTES_FILE" "$esp/FORTNITE-EAC-EMERGENCY.txt" 2>/dev/null \
      && info "Copy on the EFI partition (readable from a live USB/Windows too): $esp/FORTNITE-EAC-EMERGENCY.txt"
  fi
  warn "Tip: take a phone photo of $NOTES_FILE – in an emergency you won't have a working Linux screen."
}

rescue_hint() {
  echo
  printf '%s>>> In an emergency:%s  sudo %s rescue   |  Notes: %s  |  Log: %s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTES_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "Script installed to $INSTALL_PATH (callable anywhere as 'sudo ${SELF_NAME}')."
  fi
}

# -----------------------------------------------------------------------------
# 3) SETUP
# -----------------------------------------------------------------------------
cmd_setup() {
  title "Setup (phase 1)"
  fix_iommu; [[ $? -eq 2 ]] && { info "Please run again after the reboot: sudo ${SELF_NAME} setup"; exit 0; }
  cmd_check || { ask "The check found problems. Continue anyway?" n || exit 1; }

  cmd_backup
  self_install
  write_notes

  # Setup Mode needed if no sbctl keys exist yet
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "Setup Mode required"
    cat <<EOF
Your firmware is NOT in "Setup Mode" and you don't have your own keys yet.
CachyOS has to enroll your own Secure Boot keys + the "CachyOS EAC CA" certificate.
For that you need Setup Mode. Here's how:

  1. The PC will now reboot into the BIOS/UEFI.
  2. Under "Secure Boot" (often under Boot/Security/Advanced):
       - Secure Boot: leave OFF or turn it off
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         or "Reset to Setup Mode"
         (NOT "Restore Factory Keys" – that's the opposite)
  3. Save, boot CachyOS, then again:  sudo ${SELF_NAME} setup

Don't worry: Microsoft's keys are enrolled again afterwards
(Windows, graphics card firmware etc. keep working).
EOF
    if ask "Reboot into the BIOS/UEFI now?" y; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "Firmware is in Setup Mode."
  sbctl_has_keys && ok "Existing sbctl keys will be reused."

  title "Updating the system"
  info "eac-setup needs cachyos-settings >= 1.4.4 – so a full update comes first."
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "'eac-setup' not found – cachyos-settings too old?"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "eac-setup still missing. Aborting."; rescue_hint; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # ASUS/Gigabyte: per the CachyOS wiki enroll keys WITHOUT --firmware-builtin
  # (otherwise duplicate entries / "Secure Boot Violation"). eac-setup then
  # detects the existing sbctl keys and does the rest.
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "Enrolling keys (ASUS/Gigabyte path)"
    cat <<EOF
Mainboard: ${vendor}
Per the CachyOS wiki, ASUS and Gigabyte boards must enroll keys with
  sbctl enroll-keys --microsoft --custom
i.e. WITHOUT --firmware-builtin. The script will now:
  1. install sbctl + cachyos-eac-signing-key (EAC certificate for sbctl)
  2. sbctl create-keys          (create your own keys)
  3. sbctl enroll-keys --microsoft --custom
     (your keys + Microsoft + CachyOS EAC CA into the firmware)
eac-setup then continues with the existing keys.
EOF
    ask "Enroll the keys this way now?" y || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA enrolled."
      else
        fail "CachyOS EAC CA is missing from the list. Check the output above + the log, do not continue."
        rescue_hint; exit 1
      fi
      if setup_mode_on; then
        # Gigabyte (AMI) only applies the new keys after a reboot.
        # Otherwise eac-setup would try to enroll again and fail on the locked
        # EFI variables. After the reboot eac-setup sees that the certificate
        # is already there and skips enrolling.
        title "Reboot required"
        info "The keys are enrolled, but your firmware only applies them after a reboot"
        info "(it still reports 'Setup Mode'). Afterwards it continues automatically with eac-setup."
        info "Secure Boot stays OFF – nothing to do in the BIOS right now."
        autostart_on
        ask "Reboot now?" y && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # Safety: keys + certificate are there, but the firmware stays in Setup Mode.
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "The keys are enrolled, but the firmware still reports 'Setup Mode' even after the reboot."
    fail "eac-setup would then try to enroll again and fail. Stopping here."
    info "Please take a photo of Boot -> Secure Boot in the BIOS (especially 'System Mode' / 'Secure Boot Mode')."
    rescue_hint; exit 1
  fi

  title "Official CachyOS eac-setup"
  cat <<EOF
Per the CachyOS wiki, eac-setup:
  - enrolls "CachyOS EAC CA" in the Secure Boot database (your keys stay)
  - installs linux-cachyos-eac (signed kernel) + systemd-boot-cachyos-signed
  - signs your normal kernels with your own key
  - creates a separate boot entry "CachyOS (EAC)"
Your normal boot entries are kept.
EOF
  ask "Run eac-setup now?" y || exit 0
  run_or_ask eac-setup

  # Extra modules for the EAC kernel (DKMS does not work there)
  title "Driver modules for the EAC kernel"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "Needed: ${pk[*]}"
    info "(NVIDIA: -open = Turing/RTX 20+ ; -580xx = Maxwell/Pascal/Volta, e.g. GTX 900/1000)"
    if ask "Install these packages?" y; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "No extra modules needed."
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "linux-cachyos-eac-headers is installed – per the wiki do NOT install it (DKMS would try to build)."
    ask "Remove linux-cachyos-eac-headers?" y && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "Verification"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$count" == "1" ]]; then
      ok "CachyOS EAC CA is in the Secure Boot database exactly once."
    elif [[ "$count" == "0" ]]; then
      fail "CachyOS EAC CA is missing. Do NOT enable Secure Boot. Check the log, maybe run 'sudo eac-setup' again."
      rescue_hint; exit 1
    else
      fail "CachyOS EAC CA appears ${count}x in the database (known Gigabyte/ASUS issue)."
      fail "Do NOT enable Secure Boot. Please share the log."
      rescue_hint; exit 1
    fi
  fi

  title "Next step"
  if secure_boot_on; then
    ok "Secure Boot is already on."
    if ask "Boot once into the EAC kernel now?" y; then cmd_boot; fi
  else
    cat <<EOF
Now ENABLE Secure Boot in the BIOS/UEFI:
  1. The PC will reboot into the BIOS/UEFI
  2. Secure Boot -> ON  ("Custom/User" mode is fine)
  3. Save. Normal CachyOS boots.
  4. Then:  sudo ${SELF_NAME}      (the wizard continues)

If nothing boots afterwards -> emergency notes item 2 (Secure Boot off again).
EOF
    autostart_on
    ask "Reboot into the BIOS/UEFI now?" y && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) BOOT (into the EAC kernel)
# -----------------------------------------------------------------------------
cmd_boot() {
  title "Booting into the EAC kernel"
  secure_boot_on || { fail "Secure Boot is off. Enable it in the BIOS first."; return 1; }
  info "Important: do NOT pick the EAC kernel from the Limine/GRUB menu – the checks will fail."
  info "After the reboot: open a terminal ->  sudo ${SELF_NAME} status"
  ask "Reboot now (eac-setup boot)?" y || return 0
  autostart_on
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) STATUS
# -----------------------------------------------------------------------------
cmd_status() {
  title "EAC status"
  info "Kernel: $(uname -r)"
  info "Secure Boot: $(secure_boot_on && echo on || echo OFF)   Lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "The running kernel is the EAC kernel."; else warn "You are NOT in the EAC kernel (eac-status will show errors)."; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "All checks passed – Fortnite should start."
      return 0
    fi
    warn "Not all checks passed. See the output above and emergency notes item 6."
    return 1
  else
    fail "eac-status not found (needs cachyos-settings >= 1.4.2)."
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) LAUNCHER
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher (Linux Preview)"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "Please run with sudo as a normal user (not directly as root)."; return 1; }
  cat <<EOF
Epic officially only offers a .deb (Ubuntu/Debian). For CachyOS there are two
unofficial, community-maintained packages:
  1) AUR: epic-games-launcher-bin   (uses Epic's official AppImage)
  2) Flatpak: com.epicgames.launcher (Flathub)
Then: open the launcher, sign in, install Fortnite – EAC v2 is installed
automatically. Tournaments are currently blocked on Linux.
EOF
  local choice
  read -r -p "Choice [1=AUR (default), 2=Flatpak, 0=skip]: " choice </dev/tty
  _log_file QUESTION "Launcher choice: ${choice:-1}"
  case "${choice:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "Neither paru nor yay found. Install one first:  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "Skipped." ;;
  esac
}

# -----------------------------------------------------------------------------
# RESCUE
# -----------------------------------------------------------------------------
cmd_rescue() {
  title "RESCUE mode"
  autostart_off
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "No backup found in $BACKUP_ROOT."
    info "Manual help: $NOTES_FILE  (or disable Secure Boot in the BIOS)"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "Using backup: $src"
  info "What happens now (each step asks first):"
  info "  a) delete the one-time 'BootNext'"
  info "  b) restore the original boot order"
  info "  c) restore the bootloader configuration (systemd-boot loader.conf / limine.conf)"
  info "  d) optional: uninstall the EAC kernel"
  info "Secure Boot keys are NOT touched (that's only safe in the BIOS)."

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) Delete BootNext?" y && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # Only keep entries that still exist
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neworder; neworder="$(IFS=,; echo "${valid[*]}")"
      info "Current: $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   Original: $neworder"
      ask "b) Set the original boot order?" y && run efibootmgr -o "$neworder"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) Restore systemd-boot loader.conf from the backup (default entry/timeout)?" y; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.before-rescue-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf restored (timeout/default as before). The EAC entry stays selectable in the menu."
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) Restore $dst from the backup?" n && {
        run cp -a "$dst" "${dst}.before-rescue-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) Completely remove the EAC kernel?" n; then
    cmd_remove
  fi
  ok "Rescue steps done. After a reboot your normal CachyOS should start."
  info "If you get 'Secure Boot Violation': disable Secure Boot in the BIOS – see $NOTES_FILE"
}

# -----------------------------------------------------------------------------
# REMOVE
# -----------------------------------------------------------------------------
cmd_remove() {
  title "Removing the EAC kernel"
  autostart_off
  if running_eac_kernel; then
    fail "You are currently in the EAC kernel. Boot normally first, then remove."
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "No EAC kernel packages installed."; return 0; fi
  info "Will be removed: ${pk[*]}"
  info "Kept: systemd-boot-cachyos-signed, your Secure Boot keys and the CachyOS EAC CA"
  info "(all harmless; removing the signed bootloader could prevent booting while Secure Boot is on)."
  ask "Continue?" n || return 0
  cmd_backup
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "Leftover boot entries: $stale  (can be deleted)"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "Firmware entry 'CachyOS EAC' still exists. Remove with: sudo efibootmgr -b <NUMBER> -B"
  ok "EAC kernel removed."
}

# -----------------------------------------------------------------------------
# WIZARD
# -----------------------------------------------------------------------------
cmd_wizard() {
  title "Fortnite on CachyOS wizard"
  if ! pkg_installed linux-cachyos-eac; then
    info "Phase: not set up yet."
    cmd_setup
  elif ! secure_boot_on; then
    info "Phase: EAC installed, but Secure Boot is OFF."
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$count" != "1" ]]; then
        fail "CachyOS EAC CA appears ${count}x in the Secure Boot database (should be exactly 1x)."
        fail "Do NOT enable Secure Boot. Please share the log: $LOG"
        rescue_hint; return 1
      fi
      ok "CachyOS EAC CA is in the database exactly once – Secure Boot can be enabled."
    fi
    info "-> In the BIOS/UEFI: Boot -> Secure Boot -> Secure Boot: Enabled -> save with F10."
    autostart_on
    ask "Reboot into the BIOS/UEFI now?" y && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "Phase: everything set up, you are in the normal kernel."
    cmd_boot
  else
    info "Phase: you are in the EAC kernel."
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "Install the Epic Games Launcher now?" y && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_off
        ok "Setup complete. Open the launcher, sign in, install Fortnite – have fun!"
        info "Next time: in normal CachyOS run 'sudo ${SELF_NAME}' -> boots into the EAC kernel."
      fi
      info "After playing just reboot -> back to your normal CachyOS."
    fi
  fi
  rescue_hint
}

show_help() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

Usage:  sudo $0 [command] [--dry-run]
  (none)      wizard – detects the phase automatically
  check       check only, change nothing
  backup      create a backup only
  setup       full setup (phase 1)
  boot        boot once into the EAC kernel
  status      eac-status in the EAC kernel
  launcher    install the Epic Games Launcher
  rescue      restore the boot configuration from the backup
  remove      uninstall the EAC kernel
  notes       (re)write the emergency notes
  help        this help

The German command names (pruefen, sichern, einrichten, starten, notfall,
entfernen, zettel, hilfe) work as well.
EOF
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
ARGS_ORIG="$*"
COMMAND=""
for a in "$@"; do
  case "$a" in
    --dry-run|--probelauf|-n) DRY_RUN=1 ;;
    -h|--help|help|hilfe) show_help; exit 0 ;;
    *) COMMAND="$a" ;;
  esac
done

need_root "$@"
setup_logging
(( DRY_RUN )) && warn "DRY RUN: nothing will be changed."

case "${COMMAND:-wizard}" in
  wizard|assistent)    cmd_wizard ;;
  check|pruefen)       cmd_check ;;
  backup|sichern)      cmd_backup ;;
  setup|einrichten)    cmd_setup ;;
  boot|starten)        cmd_boot ;;
  status)              cmd_status ;;
  launcher)            cmd_launcher ;;
  rescue|notfall)      cmd_rescue ;;
  remove|entfernen)    cmd_remove ;;
  notes|zettel)        cmd_backup; write_notes ;;
  *) fail "Unknown command: $COMMAND"; show_help; exit 1 ;;
esac
rc=$?
info "Done (exit code $rc). Log: $LOG"
exit $rc
