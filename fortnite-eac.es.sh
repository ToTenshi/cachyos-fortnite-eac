#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.es.sh  –  Configurar Fortnite (Easy Anti-Cheat Linux v2) en CachyOS
# =============================================================================
#  Diciembre de 2026. Basado en la guía oficial de la wiki de CachyOS:
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  Qué hace el script (resumen):
#    1. check     – comprobar hardware/firmware/sistema según los requisitos de EAC v2
#                   (si en Intel solo falta 'intel_iommu=on', 'setup' lo añade solo)
#    2. backup    – copia de seguridad de entradas de arranque, claves Secure Boot, config.
#    3. setup     – actualizar el sistema, ejecutar el "eac-setup" oficial de CachyOS,
#                   instalar los módulos NVIDIA/ZFS/r8125 adecuados para el kernel EAC
#    4. boot      – arrancar una vez en el kernel EAC firmado ("eac-setup boot")
#    5. status    – ejecutar "eac-status" en el kernel EAC (todo debe estar OK)
#    6. launcher  – instalar Epic Games Launcher (Linux Preview)
#    rescue       – restaurar orden de arranque/config. del gestor desde la copia
#    remove       – desinstalar el kernel EAC y sus módulos
#
#  Sin argumentos se inicia un asistente que detecta en qué fase estás.
#  Opción --dry-run: solo muestra lo que pasaría.
#
#  Registro:   /var/log/fortnite-eac/fortnite-eac-<fecha>.log
#  Copias:     /var/backups/fortnite-eac/<fecha>/
#  Notas de emergencia: /root/FORTNITE-EAC-EMERGENCY.txt  (+ copia en la partición EFI)
# =============================================================================

set -u   # sin pipefail a propósito: "grep -q" en tuberías daría resultados erróneos al azar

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
# Salida y registro
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

_log_file() { [[ -n "${LOG:-}" && -w "$(dirname "$LOG")" ]] && printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG"; }
info()  { printf '%s[INFO]%s  %s\n' "$C_BLU" "$C_RST" "$*"; _log_file INFO "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; _log_file OK "$*"; }
warn()  { printf '%s[AVISO]%s %s\n' "$C_YEL" "$C_RST" "$*"; _log_file AVISO "$*"; }
fail()  { printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RST" "$*"; _log_file ERROR "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file SECCION "$*"; }

# Pregunta sí/no. $1 = pregunta, $2 = valor por defecto (y/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "y" ]] && hint="[S/n]" || hint="[s/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      s|si|sí|y|yes) _log_file PREGUNTA "$q -> sí"; return 0 ;;
      n|no)          _log_file PREGUNTA "$q -> no"; return 1 ;;
    esac
  done
}

# Ejecutar un comando, mostrar la salida en directo Y guardarla en el registro.
# "script" mantiene el terminal para que los programas interactivos (pacman, eac-setup) funcionen.
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file COMANDO "$cmd"
  if (( DRY_RUN )); then
    printf '%s[SIMULACIÓN]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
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

# Como run(), pero si falla pregunta si continuar o abortar.
run_or_ask() {
  if ! run "$@"; then
    fail "Falló el comando: $*"
    fail "Detalles en el registro: $LOG"
    if ask "¿Continuar de todos modos? (No = abortar limpiamente)" n; then
      return 0
    fi
    rescue_hint
    exit 1
  fi
}

# Solo lectura + registro (diagnóstico, nunca cambia nada)
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "Cancelado con Ctrl+C."
  rescue_hint
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# Funciones auxiliares: detectar el estado
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Ejecútalo con sudo:  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.es.sh v${VERSION}  –  Inicio: $(date)"
    echo " Llamada: $0 ${ARGS_ORIG:-}"
    echo " Usuario: ${SUDO_USER:-root}   Kernel: $(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "Archivo de registro: $LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # Lee el byte de datos de una variable EFI global (SecureBoot, SetupMode). Salida: 0/1/vacío
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# ¿El kernel en ejecución pertenece al paquete EAC?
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
    echo "desconocido"
  fi
}

# -----------------------------------------------------------------------------
# Corrección de IOMMU: VT-d está activado en la BIOS, pero el kernel no activa
# la IOMMU de Intel por sí solo -> añadir el parámetro "intel_iommu=on".
# Devuelve: 0 = nada que hacer / hecho sin reinicio, 2 = cambiado, hace falta reiniciar
# -----------------------------------------------------------------------------
iommu_active() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_active && return 0
  title "Corrección de IOMMU"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "La línea de comandos del kernel contiene 'intel_iommu=off' o 'iommu=off' – hay que quitarlo (ver abajo)."
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "No es una CPU Intel. En AMD la IOMMU suele activarse sola"
    warn "si está habilitada en la BIOS ('IOMMU'/'AMD-Vi'). Compruébalo allí."
    return 0
  fi
  # La tabla ACPI DMAR solo existe si VT-d está realmente activado en la BIOS.
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "El firmware NO informa de VT-d (falta la tabla ACPI DMAR)."
    fail "Probablemente en la BIOS solo está activada 'Intel Virtualization Technology', no 'VT-d'."
    info "Gigabyte: normalmente Settings -> Miscellaneous -> VT-d -> Enabled. Luego vuelve a ejecutar el script."
    return 0
  fi
  ok "VT-d está activo en la BIOS (DMAR presente). Solo falta el parámetro del kernel 'intel_iommu=on'."
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' ya está puesto, pero la IOMMU sigue desactivada. Revisa 'sudo dmesg | grep -iE \"DMAR|IOMMU\"'."
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local file="" regen_cmd=()
  case "$bl" in
    limine)
      file="/etc/default/limine"
      [[ -f "$file" ]] || { fail "No se encontró $file."; return 0; }
      if command -v limine-update >/dev/null; then regen_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then regen_cmd=(limine-mkinitcpio)
      else fail "No se encontró ni limine-update ni limine-mkinitcpio."; return 0; fi ;;
    grub)
      file="/etc/default/grub"; regen_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then file="/etc/sdboot-manage.conf"; regen_cmd=(sdboot-manage gen)
      else fail "systemd-boot sin sdboot-manage: añade 'intel_iommu=on' a mano en las entradas de <ESP>/loader/entries/."; return 0; fi ;;
    *)
      fail "Gestor de arranque '$bl': añade 'intel_iommu=on' a mano a la línea de comandos del kernel."; return 0 ;;
  esac

  info "El script haría ahora:"
  info "  1. copia de seguridad de $file (en $BACKUP_ROOT/)"
  info "  2. añadir 'intel_iommu=on' a la línea de comandos del kernel en $file"
  info "  3. regenerar las entradas de arranque: ${regen_cmd[*]}"
  info "  4. ofrecer un reinicio – después simplemente vuelve a ejecutar el script"
  ask "¿Activar la IOMMU de esta forma?" y || return 0

  if (( DRY_RUN )); then info "[SIMULACIÓN] sin cambios."; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$file").before-iommu-${STAMP}"
  cp -a "$file" "$bak" && ok "Copia: $bak"

  case "$bl" in
    limine)
      # /etc/default/limine se lee como Bash; "+=" añade a la línea existente.
      printf '\n# añadido por fortnite-eac (%s): IOMMU para Easy Anti-Cheat v2\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$file" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
  esac
  _log_file CAMBIO "intel_iommu=on añadido a $file (copia: $bak)"
  if ! grep -q 'intel_iommu=on' "$file"; then
    fail "El cambio no funcionó – se restaura el archivo."
    cp -a "$bak" "$file"; return 0
  fi
  run_or_ask "${regen_cmd[@]}"
  ok "Parámetro IOMMU añadido. Para deshacer:  sudo cp -a '$bak' '$file' && sudo ${regen_cmd[*]}"
  if ask "¿Reiniciar ahora? (Después: sudo ${SELF_NAME} setup)" y; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# Continuar automáticamente tras reiniciar (autoarranque de KDE)
# Al iniciar sesión se abre una Konsole con el asistente; solo introduces
# tu contraseña de sudo. Se elimina en cuanto todo está terminado.
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_file() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_on() {
  (( DRY_RUN )) && { info "[SIMULACIÓN] configuraría el autoarranque tras reiniciar"; return 0; }
  local f u g; f="$(autostart_file)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "No se encontró Konsole – tras reiniciar ejecuta tú mismo 'sudo ${SELF_NAME}'."; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=Continuar la configuración de Fortnite EAC
Comment=Creado por fortnite-eac y eliminado automáticamente
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "creado: $f"
  info "Tras reiniciar continúa automáticamente (se abre Konsole, solo introduce tu contraseña de sudo)."
}

autostart_off() {
  local f; f="$(autostart_file)" || return 0
  # Red de seguridad: solo exactamente este archivo, nunca un directorio
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "eliminado: $f"
  info "Continuación automática terminada (autoarranque eliminado)."
}

# -----------------------------------------------------------------------------
# 1) COMPROBAR
# -----------------------------------------------------------------------------
CHECK_ERRORS=0
check_fail() { fail "$1"; CHECK_ERRORS=$((CHECK_ERRORS+1)); }

cmd_check() {
  title "Comprobación del sistema"
  CHECK_ERRORS=0

  # Steam Deck: según la wiki de CachyOS NO usar (puede dejar de arrancar)
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "Steam Deck detectada ($product). No compatible según la wiki de CachyOS – el dispositivo puede dejar de arrancar. ABORTANDO."
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "CachyOS detectado"; else check_fail "No es CachyOS (ID=${ID:-?}). Este script es solo para CachyOS."; fi

  if [[ -d /sys/firmware/efi ]]; then ok "Arranque UEFI"; else check_fail "No es arranque UEFI (legacy/BIOS). EAC v2 necesita UEFI + Secure Boot."; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "TPM 2.0 presente"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "TPM 2.0 presente (/dev/tpmrm0)"
  else
    check_fail "No se encontró TPM 2.0. Actívalo en la BIOS/UEFI (Intel: 'PTT', AMD: 'fTPM')."
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU activa"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "IOMMU no activa aunque VT-d está activado en la BIOS -> falta el parámetro 'intel_iommu=on' ('setup' lo corrige)."
    else
      check_fail "IOMMU no activa. Actívala en la BIOS (Intel: 'VT-d', AMD: 'AMD-Vi'/'IOMMU')."
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "El parámetro 'iommu=pt' está puesto. EAC exige la IOMMU SIN passthrough – quita el parámetro."
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot: ${sb:-?} (1=activo)   Setup Mode: ${sm:-?} (1=activo)"
  if sbctl_has_keys; then info "Ya existen claves de sbctl."; fi

  # Gestor de arranque
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "Gestor de arranque: $bl (compatible)";;
    grub) warn "Gestor de arranque: GRUB – solo EXPERIMENTAL según CachyOS. No se permite /boot cifrado.";;
    *)    check_fail "No se detectó el gestor de arranque.";;
  esac

  # Espacio en la ESP
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "Partición EFI: $esp  (libre: ${free_mb} MiB)"
    if (( free_mb < 100 )); then warn "Poco espacio en la partición EFI (<100 MiB). El kernel + initramfs necesitan sitio."; fi
  else
    check_fail "No se encontró la partición EFI."
  fi

  # GPU / módulos
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "NVIDIA (driver 580xx) detectada -> necesita linux-cachyos-eac-nvidia-580xx"
    else
      info "NVIDIA detectada -> necesita linux-cachyos-eac-nvidia-open (Turing/RTX 20 y posteriores)"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "Paquetes DKMS instalados: $(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "NO se cargan en el kernel EAC (p. ej. VirtualBox). En el kernel normal siguen funcionando."
  fi

  # Cifrado / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "Cifrado LUKS detectado. Si se desbloquea con TPM: ten a mano la contraseña – el sistema la pedirá tras el cambio de claves."
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "Windows detectado en esta partición EFI. ¡TEN A MANO LA CLAVE DE RECUPERACIÓN DE BITLOCKER!"
    warn "Está en: https://account.microsoft.com/devices/recoverykey"
  fi

  # Fabricante de la placa base (aviso ASUS/Gigabyte de la wiki)
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "Placa base: ${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "ASUS/Gigabyte: según la wiki, '--firmware-builtin' puede provocar 'Secure Boot Violation' al registrar las claves."
    warn "Por eso el script registra las claves automáticamente SIN --firmware-builtin."
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( CHECK_ERRORS > 0 )); then
    fail "Se encontraron $CHECK_ERRORS problema(s). Corrígelos primero (normalmente en la BIOS/UEFI)."
    return 1
  fi
  ok "Requisitos básicos cumplidos."
  return 0
}

# -----------------------------------------------------------------------------
# 2) COPIA DE SEGURIDAD
# -----------------------------------------------------------------------------
cmd_backup() {
  title "Creando copia de seguridad"
  if (( DRY_RUN )); then info "[SIMULACIÓN] haría una copia en $BACKUP_DIR"; return 0; fi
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

  # Variables de Secure Boot (solo documentación – la restauración se hace en la BIOS: "claves de fábrica")
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # Configuración del gestor de arranque
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" siempre apunta a la PRIMERA copia (estado original) y nunca se sobrescribe.
  # "neueste" (= la más reciente) se comparte con las demás versiones.
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "Copia: $BACKUP_DIR"
  info "El estado original sigue enlazado en: $BACKUP_ROOT/original"

  # Instantánea Btrfs si snapper está configurado
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "antes de fortnite-eac ${STAMP}" >> "$LOG" 2>&1; then
      ok "Instantánea de snapper creada (se puede restaurar p. ej. desde el menú de instantáneas de Limine)."
    fi
  fi
}

# -----------------------------------------------------------------------------
# Notas de emergencia
# -----------------------------------------------------------------------------
write_notes() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTES_FILE" <<EOF
=====================================================================
 NOTAS DE EMERGENCIA – Configuración de Fortnite/EAC en CachyOS   (${STAMP})
=====================================================================
Copia:      ${BACKUP_ROOT}/original   (estado original)
Registros:  ${LOG_DIR}/

1) El PC arranca, pero directamente en el kernel EAC / entrada equivocada
   - systemd-boot: mantén pulsada la BARRA ESPACIADORA al arrancar -> aparece el menú
     -> elige la entrada normal "CachyOS".
   - Limine/rEFInd/GRUB: basta con reiniciar (EAC era de un solo uso).
   - Después:  sudo ${INSTALL_PATH} rescue

2) "Secure Boot Violation" / "Invalid signature" / el PC no arranca
   - Entra en la BIOS/UEFI (normalmente SUPR, F2 o F12 al arrancar)
   - Secure Boot -> DESACTIVAR -> guardar -> reiniciar
   - Linux vuelve a arrancar con normalidad.
   - Después:  sudo ${INSTALL_PATH} rescue
   - Si tampoco funciona: en la BIOS elige "Restore Factory Keys" /
     "Install default Secure Boot keys" y desactiva Secure Boot.
   - ASUS/Gigabyte: problema conocido con "--firmware-builtin".
     Vuelve a registrar las claves sin esa opción:
       sudo sbctl enroll-keys --microsoft --custom   (antes, Setup Mode en la BIOS)

3) Windows pide la clave de recuperación de BitLocker
   - Clave en https://account.microsoft.com/devices/recoverykey
     (móvil/otro PC). Es normal tras cambios en Secure Boot.

4) El cifrado de disco (LUKS con TPM) pide la contraseña
   - Introduce tu contraseña LUKS normal. Después vuelve a vincular el TPM:
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <DISPOSITIVO>

5) No arranca nada (rescate con memoria USB)
   - Arranca un USB live de CachyOS (antes desactiva Secure Boot en la BIOS)
   - Monta la partición raíz, p. ej. (Btrfs):
       sudo mount -o subvol=@ /dev/<RAÍZ> /mnt
       sudo mount /dev/<PARTICIÓN-EFI> /mnt/boot      (o /mnt/boot/efi)
       sudo arch-chroot /mnt
       ${INSTALL_PATH} rescue
   - O elimina el kernel EAC:   ${INSTALL_PATH} remove

6) Fortnite dice "sistema no compatible"
   - Normalmente es la entrada de arranque equivocada. Arranca con "sudo ${INSTALL_PATH} boot",
     luego "sudo eac-status" – todo debe estar [ OK ].
   - Aviso "2 signatures"/"Database Key": sbctl volvió a firmar los archivos EAC.
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTES_FILE"
  ok "Notas de emergencia: $NOTES_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTES_FILE" "$esp/FORTNITE-EAC-EMERGENCY.txt" 2>/dev/null \
      && info "Copia en la partición EFI (también legible desde un USB live/Windows): $esp/FORTNITE-EAC-EMERGENCY.txt"
  fi
  warn "Consejo: haz una foto con el móvil de $NOTES_FILE – en una emergencia no tendrás Linux en pantalla."
}

rescue_hint() {
  echo
  printf '%s>>> En caso de emergencia:%s  sudo %s rescue   |  Notas: %s  |  Registro: %s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTES_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "Script instalado en $INSTALL_PATH (se puede llamar desde cualquier sitio con 'sudo ${SELF_NAME}')."
  fi
}

# -----------------------------------------------------------------------------
# 3) CONFIGURAR
# -----------------------------------------------------------------------------
cmd_setup() {
  title "Configuración (fase 1)"
  fix_iommu; [[ $? -eq 2 ]] && { info "Vuelve a ejecutarlo tras reiniciar: sudo ${SELF_NAME} setup"; exit 0; }
  cmd_check || { ask "La comprobación encontró problemas. ¿Continuar de todos modos?" n || exit 1; }

  cmd_backup
  self_install
  write_notes

  # Hace falta Setup Mode si aún no existen claves de sbctl
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "Se necesita Setup Mode"
    cat <<EOF
Tu firmware NO está en "Setup Mode" y todavía no tienes claves propias.
CachyOS tiene que registrar tus propias claves de Secure Boot + el certificado "CachyOS EAC CA".
Para eso necesitas Setup Mode. Así se hace:

  1. El PC se reiniciará ahora en la BIOS/UEFI.
  2. En "Secure Boot" (a menudo en Boot/Security/Advanced):
       - Secure Boot: déjalo DESACTIVADO o desactívalo
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         o "Reset to Setup Mode"
         (NO "Restore Factory Keys" – eso es lo contrario)
  3. Guarda, arranca CachyOS y de nuevo:  sudo ${SELF_NAME} setup

No te preocupes: las claves de Microsoft se vuelven a registrar después
(Windows, el firmware de la tarjeta gráfica, etc. siguen funcionando).
EOF
    if ask "¿Reiniciar ahora en la BIOS/UEFI?" y; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "El firmware está en Setup Mode."
  sbctl_has_keys && ok "Se reutilizarán las claves de sbctl existentes."

  title "Actualizando el sistema"
  info "eac-setup necesita cachyos-settings >= 1.4.4 – por eso primero una actualización completa."
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "No se encontró 'eac-setup' – ¿cachyos-settings demasiado antiguo?"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "eac-setup sigue sin estar. Abortando."; rescue_hint; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # ASUS/Gigabyte: según la wiki de CachyOS registrar las claves SIN --firmware-builtin
  # (si no, entradas duplicadas / "Secure Boot Violation"). Después eac-setup
  # detecta las claves de sbctl existentes y hace el resto.
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "Registrando claves (vía ASUS/Gigabyte)"
    cat <<EOF
Placa base: ${vendor}
Según la wiki de CachyOS, las placas ASUS y Gigabyte deben registrar las claves con
  sbctl enroll-keys --microsoft --custom
es decir, SIN --firmware-builtin. El script hará ahora:
  1. instalar sbctl + cachyos-eac-signing-key (certificado EAC para sbctl)
  2. sbctl create-keys          (crear tus propias claves)
  3. sbctl enroll-keys --microsoft --custom
     (tus claves + Microsoft + CachyOS EAC CA en el firmware)
Después eac-setup continúa con las claves existentes.
EOF
    ask "¿Registrar las claves así ahora?" y || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA registrado."
      else
        fail "Falta CachyOS EAC CA en la lista. Revisa la salida de arriba y el registro, no continúes."
        rescue_hint; exit 1
      fi
      if setup_mode_on; then
        # Gigabyte (AMI) solo aplica las claves nuevas tras un reinicio.
        # Si no, eac-setup intentaría registrarlas otra vez y fallaría con las
        # variables EFI bloqueadas. Tras reiniciar, eac-setup ve que el certificado
        # ya está y se salta el registro.
        title "Hace falta reiniciar"
        info "Las claves están registradas, pero tu firmware solo las aplica tras reiniciar"
        info "(todavía informa de 'Setup Mode'). Después continúa automáticamente con eac-setup."
        info "Secure Boot sigue DESACTIVADO – ahora no hay que hacer nada en la BIOS."
        autostart_on
        ask "¿Reiniciar ahora?" y && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # Protección: las claves y el certificado están, pero el firmware sigue en Setup Mode.
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "Las claves están registradas, pero el firmware sigue informando de 'Setup Mode' incluso tras reiniciar."
    fail "eac-setup intentaría registrarlas otra vez y fallaría. Se detiene aquí."
    info "Haz una foto de Boot -> Secure Boot en la BIOS (sobre todo 'System Mode' / 'Secure Boot Mode')."
    rescue_hint; exit 1
  fi

  title "eac-setup oficial de CachyOS"
  cat <<EOF
Según la wiki de CachyOS, eac-setup:
  - registra "CachyOS EAC CA" en la base de datos de Secure Boot (tus claves se mantienen)
  - instala linux-cachyos-eac (kernel firmado) + systemd-boot-cachyos-signed
  - firma tus kernels normales con tu propia clave
  - crea una entrada de arranque propia "CachyOS (EAC)"
Tus entradas de arranque normales se mantienen.
EOF
  ask "¿Ejecutar eac-setup ahora?" y || exit 0
  run_or_ask eac-setup

  # Módulos extra para el kernel EAC (DKMS no funciona ahí)
  title "Módulos de controladores para el kernel EAC"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "Necesarios: ${pk[*]}"
    info "(NVIDIA: -open = Turing/RTX 20+ ; -580xx = Maxwell/Pascal/Volta, p. ej. GTX 900/1000)"
    if ask "¿Instalar estos paquetes?" y; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "No hacen falta módulos extra."
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "linux-cachyos-eac-headers está instalado – según la wiki NO se debe instalar (DKMS intentaría compilar)."
    ask "¿Eliminar linux-cachyos-eac-headers?" y && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "Verificación"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$count" == "1" ]]; then
      ok "CachyOS EAC CA está exactamente una vez en la base de datos de Secure Boot."
    elif [[ "$count" == "0" ]]; then
      fail "Falta CachyOS EAC CA. NO actives Secure Boot. Revisa el registro, quizá ejecuta de nuevo 'sudo eac-setup'."
      rescue_hint; exit 1
    else
      fail "CachyOS EAC CA aparece ${count} veces en la base de datos (problema conocido de Gigabyte/ASUS)."
      fail "NO actives Secure Boot. Comparte el registro, por favor."
      rescue_hint; exit 1
    fi
  fi

  title "Siguiente paso"
  if secure_boot_on; then
    ok "Secure Boot ya está activado."
    if ask "¿Arrancar ahora una vez en el kernel EAC?" y; then cmd_boot; fi
  else
    cat <<EOF
Ahora ACTIVA Secure Boot en la BIOS/UEFI:
  1. El PC se reiniciará en la BIOS/UEFI
  2. Secure Boot -> ACTIVADO  (el modo "Custom/User" está bien)
  3. Guarda. Arranca CachyOS normal.
  4. Luego:  sudo ${SELF_NAME}      (el asistente continúa)

Si después no arranca nada -> punto 2 de las notas de emergencia (desactivar Secure Boot).
EOF
    autostart_on
    ask "¿Reiniciar ahora en la BIOS/UEFI?" y && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) ARRANCAR (en el kernel EAC)
# -----------------------------------------------------------------------------
cmd_boot() {
  title "Arrancando en el kernel EAC"
  secure_boot_on || { fail "Secure Boot está desactivado. Actívalo primero en la BIOS."; return 1; }
  info "Importante: NO elijas el kernel EAC en el menú de Limine/GRUB – las comprobaciones fallarán."
  info "Tras reiniciar: abre un terminal ->  sudo ${SELF_NAME} status"
  ask "¿Reiniciar ahora (eac-setup boot)?" y || return 0
  autostart_on
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) ESTADO
# -----------------------------------------------------------------------------
cmd_status() {
  title "Estado de EAC"
  info "Kernel: $(uname -r)"
  info "Secure Boot: $(secure_boot_on && echo activo || echo DESACTIVADO)   Lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "El kernel en ejecución es el kernel EAC."; else warn "NO estás en el kernel EAC (eac-status mostrará errores)."; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "Todas las comprobaciones superadas – Fortnite debería arrancar."
      return 0
    fi
    warn "No se superaron todas las comprobaciones. Mira la salida de arriba y el punto 6 de las notas de emergencia."
    return 1
  else
    fail "No se encontró eac-status (necesita cachyos-settings >= 1.4.2)."
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) LAUNCHER
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher (Linux Preview)"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "Ejecútalo con sudo como usuario normal (no directamente como root)."; return 1; }
  cat <<EOF
Epic solo ofrece oficialmente un .deb (Ubuntu/Debian). Para CachyOS hay dos
paquetes no oficiales mantenidos por la comunidad:
  1) AUR: epic-games-launcher-bin   (usa el AppImage oficial de Epic)
  2) Flatpak: com.epicgames.launcher (Flathub)
Después: abre el launcher, inicia sesión, instala Fortnite – EAC v2 se instala
automáticamente. Los torneos están bloqueados en Linux por ahora.
EOF
  local choice
  read -r -p "Opción [1=AUR (por defecto), 2=Flatpak, 0=omitir]: " choice </dev/tty
  _log_file PREGUNTA "Opción de launcher: ${choice:-1}"
  case "${choice:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "No se encontró ni paru ni yay. Instala uno primero:  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "Omitido." ;;
  esac
}

# -----------------------------------------------------------------------------
# RESCATE
# -----------------------------------------------------------------------------
cmd_rescue() {
  title "Modo RESCATE"
  autostart_off
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "No se encontró ninguna copia en $BACKUP_ROOT."
    info "Ayuda manual: $NOTES_FILE  (o desactiva Secure Boot en la BIOS)"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "Usando la copia: $src"
  info "Qué ocurre ahora (cada paso pregunta antes):"
  info "  a) borrar el 'BootNext' de un solo uso"
  info "  b) restaurar el orden de arranque original"
  info "  c) restaurar la configuración del gestor (systemd-boot loader.conf / limine.conf)"
  info "  d) opcional: desinstalar el kernel EAC"
  info "Las claves de Secure Boot NO se tocan (eso solo es seguro desde la BIOS)."

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) ¿Borrar BootNext?" y && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # Solo mantener entradas que todavía existen
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neworder; neworder="$(IFS=,; echo "${valid[*]}")"
      info "Actual: $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   Original: $neworder"
      ask "b) ¿Establecer el orden de arranque original?" y && run efibootmgr -o "$neworder"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) ¿Restaurar loader.conf de systemd-boot desde la copia (entrada por defecto/tiempo)?" y; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.before-rescue-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf restaurado (tiempo/por defecto como antes). La entrada EAC sigue disponible en el menú."
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) ¿Restaurar $dst desde la copia?" n && {
        run cp -a "$dst" "${dst}.before-rescue-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) ¿Eliminar por completo el kernel EAC?" n; then
    cmd_remove
  fi
  ok "Pasos de rescate hechos. Tras reiniciar debería arrancar tu CachyOS normal."
  info "Si aparece 'Secure Boot Violation': desactiva Secure Boot en la BIOS – ver $NOTES_FILE"
}

# -----------------------------------------------------------------------------
# ELIMINAR
# -----------------------------------------------------------------------------
cmd_remove() {
  title "Eliminando el kernel EAC"
  autostart_off
  if running_eac_kernel; then
    fail "Ahora mismo estás en el kernel EAC. Arranca primero con normalidad y luego elimínalo."
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "No hay paquetes del kernel EAC instalados."; return 0; fi
  info "Se eliminará: ${pk[*]}"
  info "Se mantiene: systemd-boot-cachyos-signed, tus claves de Secure Boot y CachyOS EAC CA"
  info "(todo inofensivo; quitar el gestor firmado podría impedir arrancar con Secure Boot activo)."
  ask "¿Continuar?" n || return 0
  cmd_backup
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "Entradas de arranque sobrantes: $stale  (se pueden borrar)"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "La entrada de firmware 'CachyOS EAC' sigue existiendo. Bórrala con: sudo efibootmgr -b <NÚMERO> -B"
  ok "Kernel EAC eliminado."
}

# -----------------------------------------------------------------------------
# ASISTENTE
# -----------------------------------------------------------------------------
cmd_wizard() {
  title "Asistente de Fortnite en CachyOS"
  if ! pkg_installed linux-cachyos-eac; then
    info "Fase: aún no configurado."
    cmd_setup
  elif ! secure_boot_on; then
    info "Fase: EAC instalado, pero Secure Boot está DESACTIVADO."
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$count" != "1" ]]; then
        fail "CachyOS EAC CA aparece ${count} veces en la base de datos de Secure Boot (debería ser exactamente 1)."
        fail "NO actives Secure Boot. Comparte el registro: $LOG"
        rescue_hint; return 1
      fi
      ok "CachyOS EAC CA está exactamente una vez en la base de datos – se puede activar Secure Boot."
    fi
    info "-> En la BIOS/UEFI: Boot -> Secure Boot -> Secure Boot: Enabled -> guardar con F10."
    autostart_on
    ask "¿Reiniciar ahora en la BIOS/UEFI?" y && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "Fase: todo configurado, estás en el kernel normal."
    cmd_boot
  else
    info "Fase: estás en el kernel EAC."
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "¿Instalar ahora Epic Games Launcher?" y && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_off
        ok "Configuración completa. Abre el launcher, inicia sesión, instala Fortnite – ¡a disfrutar!"
        info "La próxima vez: en CachyOS normal ejecuta 'sudo ${SELF_NAME}' -> arranca en el kernel EAC."
      fi
      info "Después de jugar, simplemente reinicia -> vuelves a tu CachyOS normal."
    fi
  fi
  rescue_hint
}

show_help() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

Uso:  sudo $0 [comando] [--dry-run]
  (ninguno)   asistente – detecta la fase automáticamente
  check       solo comprobar, no cambia nada
  backup      solo crear una copia de seguridad
  setup       configuración completa (fase 1)
  boot        arrancar una vez en el kernel EAC
  status      eac-status en el kernel EAC
  launcher    instalar Epic Games Launcher
  rescue      restaurar la configuración de arranque desde la copia
  remove      desinstalar el kernel EAC
  notes       (re)escribir las notas de emergencia
  help        esta ayuda
EOF
}

# -----------------------------------------------------------------------------
# Programa principal
# -----------------------------------------------------------------------------
ARGS_ORIG="$*"
COMMAND=""
for a in "$@"; do
  case "$a" in
    --dry-run|--probelauf|-n) DRY_RUN=1 ;;
    -h|--help|help|ayuda|hilfe) show_help; exit 0 ;;
    *) COMMAND="$a" ;;
  esac
done

need_root "$@"
setup_logging
(( DRY_RUN )) && warn "SIMULACIÓN: no se cambiará nada."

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
  *) fail "Comando desconocido: $COMMAND"; show_help; exit 1 ;;
esac
rc=$?
info "Terminado (código de salida $rc). Registro: $LOG"
exit $rc
