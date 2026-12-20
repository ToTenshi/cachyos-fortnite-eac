#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.fr.sh  –  Configurer Fortnite (Easy Anti-Cheat Linux v2) sur CachyOS
# =============================================================================
#  Décembre 2026. Basé sur le guide officiel du wiki CachyOS :
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  Ce que fait le script (résumé) :
#    1. check     – vérifier matériel/firmware/système selon les exigences d'EAC v2
#                   (s'il ne manque que 'intel_iommu=on' sur Intel, 'setup' l'ajoute)
#    2. backup    – sauvegarder entrées de démarrage, clés Secure Boot, config du chargeur
#    3. setup     – mettre à jour le système, lancer le "eac-setup" officiel de CachyOS,
#                   installer les modules NVIDIA/ZFS/r8125 adaptés au noyau EAC
#    4. boot      – démarrer une fois sur le noyau EAC signé ("eac-setup boot")
#    5. status    – lancer "eac-status" dans le noyau EAC (tout doit être OK)
#    6. launcher  – installer Epic Games Launcher (Linux Preview)
#    rescue       – restaurer l'ordre de démarrage/la config depuis la sauvegarde
#    remove       – désinstaller le noyau EAC et ses modules
#
#  Sans argument, un assistant détecte à quelle étape vous en êtes.
#  Option --dry-run : affiche seulement ce qui se passerait.
#
#  Journal :     /var/log/fortnite-eac/fortnite-eac-<date>.log
#  Sauvegarde :  /var/backups/fortnite-eac/<date>/
#  Notes d'urgence : /root/FORTNITE-EAC-EMERGENCY.txt  (+ copie sur la partition EFI)
# =============================================================================

set -u   # volontairement sans pipefail : "grep -q" dans les tubes donnerait des résultats faux au hasard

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
# Affichage et journal
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

_log_file() { [[ -n "${LOG:-}" && -w "$(dirname "$LOG")" ]] && printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG"; }
info()  { printf '%s[INFO]%s  %s\n' "$C_BLU" "$C_RST" "$*"; _log_file INFO "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; _log_file OK "$*"; }
warn()  { printf '%s[ATTENTION]%s %s\n' "$C_YEL" "$C_RST" "$*"; _log_file ATTENTION "$*"; }
fail()  { printf '%s[ERREUR]%s %s\n' "$C_RED" "$C_RST" "$*"; _log_file ERREUR "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file SECTION "$*"; }

# Question oui/non. $1 = question, $2 = valeur par défaut (y/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "y" ]] && hint="[O/n]" || hint="[o/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      o|oui|y|yes) _log_file QUESTION "$q -> oui"; return 0 ;;
      n|non|no)    _log_file QUESTION "$q -> non"; return 1 ;;
    esac
  done
}

# Exécuter une commande, afficher la sortie en direct ET l'écrire dans le journal.
# "script" garde le terminal pour que les programmes interactifs (pacman, eac-setup) fonctionnent.
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file COMMANDE "$cmd"
  if (( DRY_RUN )); then
    printf '%s[SIMULATION]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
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

# Comme run(), mais en cas d'échec demande s'il faut continuer ou arrêter.
run_or_ask() {
  if ! run "$@"; then
    fail "Échec de la commande : $*"
    fail "Détails dans le journal : $LOG"
    if ask "Continuer quand même ? (Non = arrêter proprement)" n; then
      return 0
    fi
    rescue_hint
    exit 1
  fi
}

# Lecture seule + journal (diagnostic, ne modifie jamais rien)
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "Interrompu avec Ctrl+C."
  rescue_hint
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# Fonctions utilitaires : détecter l'état
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Lancez-le avec sudo :  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.fr.sh v${VERSION}  –  Début : $(date)"
    echo " Appel : $0 ${ARGS_ORIG:-}"
    echo " Utilisateur : ${SUDO_USER:-root}   Noyau : $(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "Fichier journal : $LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # Lit l'octet de données d'une variable EFI globale (SecureBoot, SetupMode). Sortie : 0/1/vide
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# Le noyau en cours appartient-il au paquet EAC ?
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
    echo "inconnu"
  fi
}

# -----------------------------------------------------------------------------
# Correction IOMMU : VT-d est activé dans le BIOS, mais le noyau n'active pas
# l'IOMMU Intel tout seul -> ajouter le paramètre "intel_iommu=on".
# Retour : 0 = rien à faire / fait sans redémarrage, 2 = modifié, redémarrage nécessaire
# -----------------------------------------------------------------------------
iommu_active() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_active && return 0
  title "Correction IOMMU"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "La ligne de commande du noyau contient 'intel_iommu=off' ou 'iommu=off' – il faut l'enlever (voir plus bas)."
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "Pas un processeur Intel. Sur AMD, l'IOMMU est normalement active automatiquement"
    warn "si elle est activée dans le BIOS ('IOMMU'/'AMD-Vi'). Vérifiez-y."
    return 0
  fi
  # La table ACPI DMAR n'existe que si VT-d est vraiment activé dans le BIOS.
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "Le firmware n'annonce PAS de VT-d (table ACPI DMAR absente)."
    fail "Le BIOS n'a probablement activé que 'Intel Virtualization Technology', pas 'VT-d'."
    info "Gigabyte : généralement Settings -> Miscellaneous -> VT-d -> Enabled. Relancez ensuite le script."
    return 0
  fi
  ok "VT-d est actif dans le BIOS (DMAR présente). Il ne manque que le paramètre noyau 'intel_iommu=on'."
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' est déjà présent, mais l'IOMMU reste désactivée. Vérifiez 'sudo dmesg | grep -iE \"DMAR|IOMMU\"'."
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local file="" regen_cmd=()
  case "$bl" in
    limine)
      file="/etc/default/limine"
      [[ -f "$file" ]] || { fail "$file introuvable."; return 0; }
      if command -v limine-update >/dev/null; then regen_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then regen_cmd=(limine-mkinitcpio)
      else fail "Ni limine-update ni limine-mkinitcpio trouvés."; return 0; fi ;;
    grub)
      file="/etc/default/grub"; regen_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then file="/etc/sdboot-manage.conf"; regen_cmd=(sdboot-manage gen)
      else fail "systemd-boot sans sdboot-manage : ajoutez 'intel_iommu=on' à la main dans les entrées de <ESP>/loader/entries/."; return 0; fi ;;
    *)
      fail "Chargeur '$bl' : ajoutez 'intel_iommu=on' à la main à la ligne de commande du noyau."; return 0 ;;
  esac

  info "Le script va maintenant :"
  info "  1. sauvegarder $file (dans $BACKUP_ROOT/)"
  info "  2. ajouter 'intel_iommu=on' à la ligne de commande du noyau dans $file"
  info "  3. régénérer les entrées de démarrage : ${regen_cmd[*]}"
  info "  4. proposer un redémarrage – ensuite relancez simplement le script"
  ask "Activer l'IOMMU de cette façon ?" y || return 0

  if (( DRY_RUN )); then info "[SIMULATION] aucune modification."; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$file").before-iommu-${STAMP}"
  cp -a "$file" "$bak" && ok "Sauvegarde : $bak"

  case "$bl" in
    limine)
      # /etc/default/limine est lu comme du Bash ; "+=" ajoute à la ligne existante.
      printf '\n# ajouté par fortnite-eac (%s) : IOMMU pour Easy Anti-Cheat v2\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$file" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
  esac
  _log_file MODIFICATION "intel_iommu=on ajouté à $file (sauvegarde : $bak)"
  if ! grep -q 'intel_iommu=on' "$file"; then
    fail "La modification n'a pas fonctionné – restauration du fichier."
    cp -a "$bak" "$file"; return 0
  fi
  run_or_ask "${regen_cmd[@]}"
  ok "Paramètre IOMMU ajouté. Pour annuler :  sudo cp -a '$bak' '$file' && sudo ${regen_cmd[*]}"
  if ask "Redémarrer maintenant ? (Ensuite : sudo ${SELF_NAME} setup)" y; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# Reprise automatique après redémarrage (démarrage automatique KDE)
# Après la connexion, une Konsole s'ouvre avec l'assistant ; vous saisissez
# seulement votre mot de passe sudo. Supprimé dès que tout est terminé.
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_file() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_on() {
  (( DRY_RUN )) && { info "[SIMULATION] configurerait le démarrage automatique après redémarrage"; return 0; }
  local f u g; f="$(autostart_file)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "Konsole introuvable – après le redémarrage, lancez vous-même 'sudo ${SELF_NAME}'."; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=Poursuivre la configuration Fortnite EAC
Comment=Créé par fortnite-eac et supprimé automatiquement
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "créé : $f"
  info "Après le redémarrage, la suite se lance automatiquement (Konsole s'ouvre, saisissez juste votre mot de passe sudo)."
}

autostart_off() {
  local f; f="$(autostart_file)" || return 0
  # Filet de sécurité : uniquement ce fichier précis, jamais un dossier
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "supprimé : $f"
  info "Reprise automatique terminée (démarrage automatique supprimé)."
}

# -----------------------------------------------------------------------------
# 1) VÉRIFIER
# -----------------------------------------------------------------------------
CHECK_ERRORS=0
check_fail() { fail "$1"; CHECK_ERRORS=$((CHECK_ERRORS+1)); }

cmd_check() {
  title "Vérification du système"
  CHECK_ERRORS=0

  # Steam Deck : selon le wiki CachyOS, NE PAS utiliser (peut ne plus démarrer)
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "Steam Deck détecté ($product). Non pris en charge selon le wiki CachyOS – l'appareil peut ne plus démarrer. ARRÊT."
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "CachyOS détecté"; else check_fail "Pas CachyOS (ID=${ID:-?}). Ce script est uniquement pour CachyOS."; fi

  if [[ -d /sys/firmware/efi ]]; then ok "Démarrage UEFI"; else check_fail "Pas de démarrage UEFI (legacy/BIOS). EAC v2 exige UEFI + Secure Boot."; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "TPM 2.0 présent"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "TPM 2.0 présent (/dev/tpmrm0)"
  else
    check_fail "Aucun TPM 2.0 trouvé. Activez-le dans le BIOS/UEFI (Intel : 'PTT', AMD : 'fTPM')."
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU active"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "IOMMU inactive bien que VT-d soit activé dans le BIOS -> paramètre 'intel_iommu=on' manquant ('setup' corrige cela)."
    else
      check_fail "IOMMU inactive. Activez-la dans le BIOS (Intel : 'VT-d', AMD : 'AMD-Vi'/'IOMMU')."
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "Le paramètre 'iommu=pt' est défini. EAC exige l'IOMMU SANS passthrough – supprimez ce paramètre."
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot : ${sb:-?} (1=actif)   Setup Mode : ${sm:-?} (1=actif)"
  if sbctl_has_keys; then info "Des clés sbctl existent déjà."; fi

  # Chargeur de démarrage
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "Chargeur : $bl (pris en charge)";;
    grub) warn "Chargeur : GRUB – seulement EXPÉRIMENTAL selon CachyOS. /boot chiffré non autorisé.";;
    *)    check_fail "Chargeur de démarrage non détecté.";;
  esac

  # Espace sur l'ESP
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "Partition EFI : $esp  (libre : ${free_mb} Mio)"
    if (( free_mb < 100 )); then warn "Peu d'espace sur la partition EFI (<100 Mio). Le noyau + l'initramfs ont besoin de place."; fi
  else
    check_fail "Partition EFI introuvable."
  fi

  # GPU / modules
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "NVIDIA (pilote 580xx) détectée -> nécessite linux-cachyos-eac-nvidia-580xx"
    else
      info "NVIDIA détectée -> nécessite linux-cachyos-eac-nvidia-open (Turing/RTX 20 et plus récentes)"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "Paquets DKMS installés : $(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "Ils ne se chargent PAS dans le noyau EAC (p. ex. VirtualBox). Ils fonctionnent toujours dans le noyau normal."
  fi

  # Chiffrement / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "Chiffrement LUKS détecté. S'il est déverrouillé par TPM : gardez votre phrase de passe à portée – elle sera demandée après le changement de clés."
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "Windows détecté sur cette partition EFI. GARDEZ VOTRE CLÉ DE RÉCUPÉRATION BITLOCKER À PORTÉE !"
    warn "Disponible sur : https://account.microsoft.com/devices/recoverykey"
  fi

  # Fabricant de la carte mère (remarque ASUS/Gigabyte du wiki)
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "Carte mère : ${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "ASUS/Gigabyte : selon le wiki, '--firmware-builtin' peut provoquer 'Secure Boot Violation' lors de l'inscription des clés."
    warn "Le script inscrit donc les clés automatiquement SANS --firmware-builtin."
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( CHECK_ERRORS > 0 )); then
    fail "$CHECK_ERRORS problème(s) trouvé(s). Corrigez-les d'abord (généralement dans le BIOS/UEFI)."
    return 1
  fi
  ok "Exigences de base remplies."
  return 0
}

# -----------------------------------------------------------------------------
# 2) SAUVEGARDE
# -----------------------------------------------------------------------------
cmd_backup() {
  title "Création de la sauvegarde"
  if (( DRY_RUN )); then info "[SIMULATION] sauvegarderait dans $BACKUP_DIR"; return 0; fi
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

  # Variables Secure Boot (documentation uniquement – la restauration se fait dans le BIOS : "clés d'usine")
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # Configuration du chargeur
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" pointe toujours vers la PREMIÈRE sauvegarde (état d'origine) et n'est jamais écrasé.
  # "neueste" (= la plus récente) est partagé avec les autres versions.
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "Sauvegarde : $BACKUP_DIR"
  info "L'état d'origine reste lié à : $BACKUP_ROOT/original"

  # Instantané Btrfs si snapper est configuré
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "avant fortnite-eac ${STAMP}" >> "$LOG" 2>&1; then
      ok "Instantané snapper créé (restaurable p. ex. via le menu d'instantanés de Limine)."
    fi
  fi
}

# -----------------------------------------------------------------------------
# Notes d'urgence
# -----------------------------------------------------------------------------
write_notes() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTES_FILE" <<EOF
=====================================================================
 NOTES D'URGENCE – Configuration Fortnite/EAC sur CachyOS   (${STAMP})
=====================================================================
Sauvegarde : ${BACKUP_ROOT}/original   (état d'origine)
Journaux :   ${LOG_DIR}/

1) Le PC démarre, mais directement sur le noyau EAC / mauvaise entrée
   - systemd-boot : maintenez la touche ESPACE au démarrage -> le menu apparaît
     -> choisissez l'entrée normale "CachyOS".
   - Limine/rEFInd/GRUB : un simple redémarrage suffit (EAC n'était qu'une fois).
   - Ensuite :  sudo ${INSTALL_PATH} rescue

2) "Secure Boot Violation" / "Invalid signature" / le PC ne démarre pas
   - Entrez dans le BIOS/UEFI (généralement SUPPR, F2 ou F12 au démarrage)
   - Secure Boot -> DÉSACTIVER -> enregistrer -> redémarrer
   - Linux redémarre alors normalement.
   - Ensuite :  sudo ${INSTALL_PATH} rescue
   - Si cela ne marche pas non plus : dans le BIOS, choisissez "Restore Factory Keys" /
     "Install default Secure Boot keys", puis désactivez Secure Boot.
   - ASUS/Gigabyte : problème connu avec "--firmware-builtin".
     Réinscrivez les clés sans cette option :
       sudo sbctl enroll-keys --microsoft --custom   (Setup Mode dans le BIOS avant)

3) Windows demande la clé de récupération BitLocker
   - Clé sur https://account.microsoft.com/devices/recoverykey
     (téléphone/autre PC). C'est normal après des changements de Secure Boot.

4) Le chiffrement du disque (LUKS avec TPM) demande la phrase de passe
   - Saisissez votre phrase LUKS habituelle. Puis reliez à nouveau le TPM :
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <PÉRIPHÉRIQUE>

5) Plus rien ne démarre (secours par clé USB)
   - Démarrez une clé USB live CachyOS (désactivez d'abord Secure Boot dans le BIOS)
   - Montez la partition racine, p. ex. (Btrfs) :
       sudo mount -o subvol=@ /dev/<RACINE> /mnt
       sudo mount /dev/<PARTITION-EFI> /mnt/boot      (ou /mnt/boot/efi)
       sudo arch-chroot /mnt
       ${INSTALL_PATH} rescue
   - Ou supprimez le noyau EAC :   ${INSTALL_PATH} remove

6) Fortnite indique "système non pris en charge"
   - Généralement la mauvaise entrée de démarrage. Démarrez avec "sudo ${INSTALL_PATH} boot",
     puis "sudo eac-status" – tout doit être [ OK ].
   - Avertissement "2 signatures"/"Database Key" : sbctl a re-signé les fichiers EAC.
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTES_FILE"
  ok "Notes d'urgence : $NOTES_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTES_FILE" "$esp/FORTNITE-EAC-EMERGENCY.txt" 2>/dev/null \
      && info "Copie sur la partition EFI (lisible aussi depuis une clé live/Windows) : $esp/FORTNITE-EAC-EMERGENCY.txt"
  fi
  warn "Astuce : prenez une photo de $NOTES_FILE avec votre téléphone – en cas d'urgence vous n'aurez pas Linux à l'écran."
}

rescue_hint() {
  echo
  printf '%s>>> En cas d'"'"'urgence :%s  sudo %s rescue   |  Notes : %s  |  Journal : %s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTES_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "Script installé dans $INSTALL_PATH (appelable partout avec 'sudo ${SELF_NAME}')."
  fi
}

# -----------------------------------------------------------------------------
# 3) CONFIGURER
# -----------------------------------------------------------------------------
cmd_setup() {
  title "Configuration (étape 1)"
  fix_iommu; [[ $? -eq 2 ]] && { info "Relancez après le redémarrage : sudo ${SELF_NAME} setup"; exit 0; }
  cmd_check || { ask "La vérification a trouvé des problèmes. Continuer quand même ?" n || exit 1; }

  cmd_backup
  self_install
  write_notes

  # Setup Mode nécessaire s'il n'existe pas encore de clés sbctl
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "Setup Mode requis"
    cat <<EOF
Votre firmware n'est PAS en "Setup Mode" et vous n'avez pas encore vos propres clés.
CachyOS doit inscrire vos propres clés Secure Boot + le certificat "CachyOS EAC CA".
Pour cela il faut le Setup Mode. Voici comment :

  1. Le PC va redémarrer dans le BIOS/UEFI.
  2. Sous "Secure Boot" (souvent sous Boot/Security/Advanced) :
       - Secure Boot : laisser DÉSACTIVÉ ou le désactiver
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         ou "Reset to Setup Mode"
         (PAS "Restore Factory Keys" – c'est l'inverse)
  3. Enregistrez, démarrez CachyOS, puis à nouveau :  sudo ${SELF_NAME} setup

Pas d'inquiétude : les clés Microsoft sont réinscrites ensuite
(Windows, le firmware de la carte graphique, etc. continuent de fonctionner).
EOF
    if ask "Redémarrer maintenant dans le BIOS/UEFI ?" y; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "Le firmware est en Setup Mode."
  sbctl_has_keys && ok "Les clés sbctl existantes seront réutilisées."

  title "Mise à jour du système"
  info "eac-setup nécessite cachyos-settings >= 1.4.4 – d'où une mise à jour complète d'abord."
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "'eac-setup' introuvable – cachyos-settings trop ancien ?"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "eac-setup toujours absent. Arrêt."; rescue_hint; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # ASUS/Gigabyte : selon le wiki CachyOS, inscrire les clés SANS --firmware-builtin
  # (sinon entrées en double / "Secure Boot Violation"). eac-setup détecte ensuite
  # les clés sbctl existantes et fait le reste.
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "Inscription des clés (voie ASUS/Gigabyte)"
    cat <<EOF
Carte mère : ${vendor}
Selon le wiki CachyOS, les cartes ASUS et Gigabyte doivent inscrire les clés avec
  sbctl enroll-keys --microsoft --custom
c'est-à-dire SANS --firmware-builtin. Le script va maintenant :
  1. installer sbctl + cachyos-eac-signing-key (certificat EAC pour sbctl)
  2. sbctl create-keys          (créer vos propres clés)
  3. sbctl enroll-keys --microsoft --custom
     (vos clés + Microsoft + CachyOS EAC CA dans le firmware)
eac-setup continue ensuite avec les clés existantes.
EOF
    ask "Inscrire les clés ainsi maintenant ?" y || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA inscrit."
      else
        fail "CachyOS EAC CA absent de la liste. Vérifiez la sortie ci-dessus et le journal, ne continuez pas."
        rescue_hint; exit 1
      fi
      if setup_mode_on; then
        # Gigabyte (AMI) n'applique les nouvelles clés qu'après un redémarrage.
        # Sinon eac-setup tenterait de les inscrire à nouveau et échouerait sur les
        # variables EFI verrouillées. Après le redémarrage, eac-setup voit que le
        # certificat est déjà là et saute l'inscription.
        title "Redémarrage nécessaire"
        info "Les clés sont inscrites, mais votre firmware ne les applique qu'après un redémarrage"
        info "(il indique encore 'Setup Mode'). Ensuite la suite reprend automatiquement avec eac-setup."
        info "Secure Boot reste DÉSACTIVÉ – rien à faire dans le BIOS pour l'instant."
        autostart_on
        ask "Redémarrer maintenant ?" y && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # Sécurité : clés + certificat présents, mais le firmware reste en Setup Mode.
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "Les clés sont inscrites, mais le firmware indique toujours 'Setup Mode' même après le redémarrage."
    fail "eac-setup tenterait alors de les inscrire à nouveau et échouerait. Arrêt ici."
    info "Prenez une photo de Boot -> Secure Boot dans le BIOS (surtout 'System Mode' / 'Secure Boot Mode')."
    rescue_hint; exit 1
  fi

  title "eac-setup officiel de CachyOS"
  cat <<EOF
Selon le wiki CachyOS, eac-setup :
  - inscrit "CachyOS EAC CA" dans la base Secure Boot (vos clés restent)
  - installe linux-cachyos-eac (noyau signé) + systemd-boot-cachyos-signed
  - signe vos noyaux normaux avec votre propre clé
  - crée une entrée de démarrage dédiée "CachyOS (EAC)"
Vos entrées de démarrage normales sont conservées.
EOF
  ask "Lancer eac-setup maintenant ?" y || exit 0
  run_or_ask eac-setup

  # Modules supplémentaires pour le noyau EAC (DKMS n'y fonctionne pas)
  title "Modules de pilotes pour le noyau EAC"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "Nécessaires : ${pk[*]}"
    info "(NVIDIA : -open = Turing/RTX 20+ ; -580xx = Maxwell/Pascal/Volta, p. ex. GTX 900/1000)"
    if ask "Installer ces paquets ?" y; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "Aucun module supplémentaire nécessaire."
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "linux-cachyos-eac-headers est installé – selon le wiki, à NE PAS installer (DKMS tenterait de compiler)."
    ask "Supprimer linux-cachyos-eac-headers ?" y && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "Vérification"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$count" == "1" ]]; then
      ok "CachyOS EAC CA figure exactement une fois dans la base Secure Boot."
    elif [[ "$count" == "0" ]]; then
      fail "CachyOS EAC CA est absent. N'activez PAS Secure Boot. Vérifiez le journal, relancez éventuellement 'sudo eac-setup'."
      rescue_hint; exit 1
    else
      fail "CachyOS EAC CA figure ${count} fois dans la base (problème connu Gigabyte/ASUS)."
      fail "N'activez PAS Secure Boot. Merci de partager le journal."
      rescue_hint; exit 1
    fi
  fi

  title "Étape suivante"
  if secure_boot_on; then
    ok "Secure Boot est déjà activé."
    if ask "Démarrer maintenant une fois sur le noyau EAC ?" y; then cmd_boot; fi
  else
    cat <<EOF
Maintenant, ACTIVEZ Secure Boot dans le BIOS/UEFI :
  1. Le PC va redémarrer dans le BIOS/UEFI
  2. Secure Boot -> ACTIVÉ  (le mode "Custom/User" convient)
  3. Enregistrez. CachyOS normal démarre.
  4. Puis :  sudo ${SELF_NAME}      (l'assistant continue)

Si plus rien ne démarre ensuite -> point 2 des notes d'urgence (désactiver Secure Boot).
EOF
    autostart_on
    ask "Redémarrer maintenant dans le BIOS/UEFI ?" y && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) DÉMARRER (sur le noyau EAC)
# -----------------------------------------------------------------------------
cmd_boot() {
  title "Démarrage sur le noyau EAC"
  secure_boot_on || { fail "Secure Boot est désactivé. Activez-le d'abord dans le BIOS."; return 1; }
  info "Important : ne choisissez PAS le noyau EAC dans le menu Limine/GRUB – les vérifications échoueront."
  info "Après le redémarrage : ouvrez un terminal ->  sudo ${SELF_NAME} status"
  ask "Redémarrer maintenant (eac-setup boot) ?" y || return 0
  autostart_on
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) ÉTAT
# -----------------------------------------------------------------------------
cmd_status() {
  title "État d'EAC"
  info "Noyau : $(uname -r)"
  info "Secure Boot : $(secure_boot_on && echo actif || echo DÉSACTIVÉ)   Lockdown : $(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "Le noyau en cours est le noyau EAC."; else warn "Vous n'êtes PAS sur le noyau EAC (eac-status affichera des erreurs)."; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "Toutes les vérifications sont passées – Fortnite devrait démarrer."
      return 0
    fi
    warn "Toutes les vérifications ne sont pas passées. Voir la sortie ci-dessus et le point 6 des notes d'urgence."
    return 1
  else
    fail "eac-status introuvable (nécessite cachyos-settings >= 1.4.2)."
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) LAUNCHER
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher (Linux Preview)"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "Lancez-le avec sudo en tant qu'utilisateur normal (pas directement en root)."; return 1; }
  cat <<EOF
Epic ne propose officiellement qu'un .deb (Ubuntu/Debian). Pour CachyOS il existe
deux paquets non officiels maintenus par la communauté :
  1) AUR : epic-games-launcher-bin   (utilise l'AppImage officielle d'Epic)
  2) Flatpak : com.epicgames.launcher (Flathub)
Ensuite : ouvrez le launcher, connectez-vous, installez Fortnite – EAC v2 est
installé automatiquement. Les tournois sont actuellement bloqués sous Linux.
EOF
  local choice
  read -r -p "Choix [1=AUR (par défaut), 2=Flatpak, 0=passer] : " choice </dev/tty
  _log_file QUESTION "Choix du launcher : ${choice:-1}"
  case "${choice:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "Ni paru ni yay trouvés. Installez-en un d'abord :  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "Ignoré." ;;
  esac
}

# -----------------------------------------------------------------------------
# SECOURS
# -----------------------------------------------------------------------------
cmd_rescue() {
  title "Mode SECOURS"
  autostart_off
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "Aucune sauvegarde trouvée dans $BACKUP_ROOT."
    info "Aide manuelle : $NOTES_FILE  (ou désactivez Secure Boot dans le BIOS)"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "Sauvegarde utilisée : $src"
  info "Ce qui se passe maintenant (chaque étape demande confirmation) :"
  info "  a) supprimer le 'BootNext' à usage unique"
  info "  b) restaurer l'ordre de démarrage d'origine"
  info "  c) restaurer la configuration du chargeur (systemd-boot loader.conf / limine.conf)"
  info "  d) optionnel : désinstaller le noyau EAC"
  info "Les clés Secure Boot ne sont PAS touchées (ce n'est sûr que dans le BIOS)."

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) Supprimer BootNext ?" y && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # Ne garder que les entrées qui existent encore
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neworder; neworder="$(IFS=,; echo "${valid[*]}")"
      info "Actuel : $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   Origine : $neworder"
      ask "b) Rétablir l'ordre de démarrage d'origine ?" y && run efibootmgr -o "$neworder"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) Restaurer loader.conf de systemd-boot depuis la sauvegarde (entrée par défaut/délai) ?" y; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.before-rescue-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf restauré (délai/défaut comme avant). L'entrée EAC reste sélectionnable dans le menu."
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) Restaurer $dst depuis la sauvegarde ?" n && {
        run cp -a "$dst" "${dst}.before-rescue-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) Supprimer complètement le noyau EAC ?" n; then
    cmd_remove
  fi
  ok "Étapes de secours terminées. Après redémarrage, votre CachyOS normal devrait démarrer."
  info "En cas de 'Secure Boot Violation' : désactivez Secure Boot dans le BIOS – voir $NOTES_FILE"
}

# -----------------------------------------------------------------------------
# SUPPRIMER
# -----------------------------------------------------------------------------
cmd_remove() {
  title "Suppression du noyau EAC"
  autostart_off
  if running_eac_kernel; then
    fail "Vous êtes actuellement sur le noyau EAC. Démarrez normalement d'abord, puis supprimez."
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "Aucun paquet du noyau EAC installé."; return 0; fi
  info "Sera supprimé : ${pk[*]}"
  info "Conservé : systemd-boot-cachyos-signed, vos clés Secure Boot et CachyOS EAC CA"
  info "(tout est inoffensif ; retirer le chargeur signé pourrait empêcher le démarrage avec Secure Boot actif)."
  ask "Continuer ?" n || return 0
  cmd_backup
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "Entrées de démarrage restantes : $stale  (peuvent être supprimées)"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "L'entrée firmware 'CachyOS EAC' existe toujours. Supprimez-la avec : sudo efibootmgr -b <NUMÉRO> -B"
  ok "Noyau EAC supprimé."
}

# -----------------------------------------------------------------------------
# ASSISTANT
# -----------------------------------------------------------------------------
cmd_wizard() {
  title "Assistant Fortnite sur CachyOS"
  if ! pkg_installed linux-cachyos-eac; then
    info "Étape : pas encore configuré."
    cmd_setup
  elif ! secure_boot_on; then
    info "Étape : EAC installé, mais Secure Boot est DÉSACTIVÉ."
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$count" != "1" ]]; then
        fail "CachyOS EAC CA figure ${count} fois dans la base Secure Boot (devrait être exactement 1)."
        fail "N'activez PAS Secure Boot. Merci de partager le journal : $LOG"
        rescue_hint; return 1
      fi
      ok "CachyOS EAC CA figure exactement une fois dans la base – Secure Boot peut être activé."
    fi
    info "-> Dans le BIOS/UEFI : Boot -> Secure Boot -> Secure Boot : Enabled -> enregistrer avec F10."
    autostart_on
    ask "Redémarrer maintenant dans le BIOS/UEFI ?" y && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "Étape : tout est configuré, vous êtes sur le noyau normal."
    cmd_boot
  else
    info "Étape : vous êtes sur le noyau EAC."
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "Installer Epic Games Launcher maintenant ?" y && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_off
        ok "Configuration terminée. Ouvrez le launcher, connectez-vous, installez Fortnite – bon jeu !"
        info "La prochaine fois : dans CachyOS normal, lancez 'sudo ${SELF_NAME}' -> démarre sur le noyau EAC."
      fi
      info "Après avoir joué, redémarrez simplement -> retour à votre CachyOS normal."
    fi
  fi
  rescue_hint
}

show_help() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

Utilisation :  sudo $0 [commande] [--dry-run]
  (aucune)    assistant – détecte l'étape automatiquement
  check       vérifier seulement, ne change rien
  backup      créer seulement une sauvegarde
  setup       configuration complète (étape 1)
  boot        démarrer une fois sur le noyau EAC
  status      eac-status dans le noyau EAC
  launcher    installer Epic Games Launcher
  rescue      restaurer la configuration de démarrage depuis la sauvegarde
  remove      désinstaller le noyau EAC
  notes       (ré)écrire les notes d'urgence
  help        cette aide
EOF
}

# -----------------------------------------------------------------------------
# Programme principal
# -----------------------------------------------------------------------------
ARGS_ORIG="$*"
COMMAND=""
for a in "$@"; do
  case "$a" in
    --dry-run|--probelauf|-n) DRY_RUN=1 ;;
    -h|--help|help|aide|hilfe) show_help; exit 0 ;;
    *) COMMAND="$a" ;;
  esac
done

need_root "$@"
setup_logging
(( DRY_RUN )) && warn "SIMULATION : rien ne sera modifié."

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
  *) fail "Commande inconnue : $COMMAND"; show_help; exit 1 ;;
esac
rc=$?
info "Terminé (code de sortie $rc). Journal : $LOG"
exit $rc
