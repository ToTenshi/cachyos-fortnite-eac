#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.zh.sh  –  在 CachyOS 上配置 Fortnite（Easy Anti-Cheat Linux v2）
# =============================================================================
#  截至 2026 年 12 月。基于 CachyOS Wiki 官方指南：
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  脚本功能（概要）：
#    1. check     – 检查硬件/固件/系统是否满足 EAC v2 的要求
#                   （若 Intel 只缺少 'intel_iommu=on'，'setup' 会自动添加）
#    2. backup    – 备份启动项、Secure Boot 密钥、引导程序配置
#    3. setup     – 更新系统，运行 CachyOS 官方 "eac-setup"，
#                   为 EAC 内核安装对应的 NVIDIA/ZFS/r8125 模块
#    4. boot      – 一次性启动到已签名的 EAC 内核（"eac-setup boot"）
#    5. status    – 在 EAC 内核中运行 "eac-status"（所有检查都必须 OK）
#    6. launcher  – 安装 Epic Games Launcher（Linux Preview）
#    rescue       – 从备份恢复启动顺序/引导程序配置
#    remove       – 卸载 EAC 内核及其模块
#
#  不带参数运行时，会启动向导并自动识别你所处的阶段。
#  选项 --dry-run：只显示将会发生什么。
#
#  日志：      /var/log/fortnite-eac/fortnite-eac-<日期>.log
#  备份：      /var/backups/fortnite-eac/<日期>/
#  应急说明：  /root/FORTNITE-EAC-EMERGENCY.txt（EFI 分区上也有一份副本）
# =============================================================================

set -u   # 故意不用 pipefail：管道中的 "grep -q" 否则会随机返回错误结果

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
# 输出与日志
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

_log_file() { [[ -n "${LOG:-}" && -w "$(dirname "$LOG")" ]] && printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG"; }
info()  { printf '%s[信息]%s  %s\n' "$C_BLU" "$C_RST" "$*"; _log_file INFO "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; _log_file OK "$*"; }
warn()  { printf '%s[警告]%s  %s\n' "$C_YEL" "$C_RST" "$*"; _log_file WARN "$*"; }
fail()  { printf '%s[错误]%s  %s\n' "$C_RED" "$C_RST" "$*"; _log_file ERROR "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file SECTION "$*"; }

# 是/否问题。$1 = 问题，$2 = 默认值 (y/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "y" ]] && hint="[Y/n]" || hint="[y/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      y|yes|是) _log_file QUESTION "$q -> yes"; return 0 ;;
      n|no|否)  _log_file QUESTION "$q -> no";  return 1 ;;
    esac
  done
}

# 执行命令，实时显示输出，同时写入日志。
# "script" 保留终端，使交互式程序（pacman、eac-setup）正常工作。
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file COMMAND "$cmd"
  if (( DRY_RUN )); then
    printf '%s[演练]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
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

# 与 run() 相同，但失败时询问继续还是中止。
run_or_ask() {
  if ! run "$@"; then
    fail "命令执行失败：$*"
    fail "详情见日志：$LOG"
    if ask "仍然继续吗？（否 = 安全中止）" n; then
      return 0
    fi
    rescue_hint
    exit 1
  fi
}

# 只读 + 写入日志（用于诊断，从不修改任何内容）
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "已通过 Ctrl+C 中断。"
  rescue_hint
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# 辅助函数：检测状态
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "请使用 sudo 运行：  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.zh.sh v${VERSION}  –  开始：$(date)"
    echo " 调用：$0 ${ARGS_ORIG:-}"
    echo " 用户：${SUDO_USER:-root}   内核：$(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "日志文件：$LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # 读取全局 EFI 变量（SecureBoot、SetupMode）的数据字节。输出：0/1/空
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# 当前运行的内核是否属于 EAC 软件包？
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
    echo "未知"
  fi
}

# -----------------------------------------------------------------------------
# IOMMU 修复：BIOS 中已启用 VT-d，但内核不会自行开启 Intel IOMMU
# -> 添加内核参数 "intel_iommu=on"。
# 返回值：0 = 无需操作 / 无需重启即完成，2 = 已修改，需要重启
# -----------------------------------------------------------------------------
iommu_active() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_active && return 0
  title "IOMMU 修复"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "内核命令行中有 'intel_iommu=off' 或 'iommu=off' – 必须删除（见下文）。"
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "不是 Intel CPU。在 AMD 上，只要在 BIOS 中启用（'IOMMU'/'AMD-Vi'），"
    warn "IOMMU 通常会自动开启。请在 BIOS 中检查。"
    return 0
  fi
  # 只有在 BIOS 中真正启用了 VT-d，ACPI 表 DMAR 才会存在。
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "固件未报告 VT-d（缺少 ACPI 表 DMAR）。"
    fail "BIOS 中可能只启用了 'Intel Virtualization Technology'，而不是 'VT-d'。"
    info "技嘉（Gigabyte）：通常在 Settings -> Miscellaneous -> VT-d -> Enabled。然后重新运行脚本。"
    return 0
  fi
  ok "BIOS 中已启用 VT-d（存在 DMAR）。只缺少内核参数 'intel_iommu=on'。"
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' 已设置，但 IOMMU 仍未开启。请检查 'sudo dmesg | grep -iE \"DMAR|IOMMU\"'。"
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local file="" regen_cmd=()
  case "$bl" in
    limine)
      file="/etc/default/limine"
      [[ -f "$file" ]] || { fail "未找到 $file。"; return 0; }
      if command -v limine-update >/dev/null; then regen_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then regen_cmd=(limine-mkinitcpio)
      else fail "既未找到 limine-update，也未找到 limine-mkinitcpio。"; return 0; fi ;;
    grub)
      file="/etc/default/grub"; regen_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then file="/etc/sdboot-manage.conf"; regen_cmd=(sdboot-manage gen)
      else fail "没有 sdboot-manage 的 systemd-boot：请手动在 <ESP>/loader/entries/ 的启动项中添加 'intel_iommu=on'。"; return 0; fi ;;
    *)
      fail "引导程序 '$bl'：请手动将 'intel_iommu=on' 添加到内核命令行。"; return 0 ;;
  esac

  info "脚本接下来将会："
  info "  1. 备份 $file（到 $BACKUP_ROOT/）"
  info "  2. 在 $file 的内核命令行中添加 'intel_iommu=on'"
  info "  3. 重新生成启动项：${regen_cmd[*]}"
  info "  4. 提示重启 – 之后再次运行脚本即可"
  ask "以这种方式开启 IOMMU 吗？" y || return 0

  if (( DRY_RUN )); then info "[演练] 未做任何修改。"; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$file").before-iommu-${STAMP}"
  cp -a "$file" "$bak" && ok "备份：$bak"

  case "$bl" in
    limine)
      # /etc/default/limine 作为 Bash 读取；"+=" 会追加到已有的行。
      printf '\n# 由 fortnite-eac 添加 (%s)：用于 Easy Anti-Cheat v2 的 IOMMU\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$file" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
  esac
  _log_file CHANGE "已将 intel_iommu=on 添加到 $file（备份：$bak）"
  if ! grep -q 'intel_iommu=on' "$file"; then
    fail "修改未成功 – 正在恢复文件。"
    cp -a "$bak" "$file"; return 0
  fi
  run_or_ask "${regen_cmd[@]}"
  ok "IOMMU 参数已设置。撤销方法：  sudo cp -a '$bak' '$file' && sudo ${regen_cmd[*]}"
  if ask "现在重启吗？（之后：sudo ${SELF_NAME} setup）" y; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# 重启后自动继续（KDE 自动启动）
# 登录后会打开一个带向导的 Konsole；你只需输入 sudo 密码。
# 全部完成后会自动删除。
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_file() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_on() {
  (( DRY_RUN )) && { info "[演练] 将设置重启后的自动启动"; return 0; }
  local f u g; f="$(autostart_file)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "未找到 Konsole – 重启后请自行运行 'sudo ${SELF_NAME}'。"; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=继续 Fortnite EAC 配置
Comment=由 fortnite-eac 创建，并会自动删除
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "已创建：$f"
  info "重启后会自动继续（Konsole 打开后只需输入 sudo 密码）。"
}

autostart_off() {
  local f; f="$(autostart_file)" || return 0
  # 安全措施：只处理这一个文件，绝不处理目录
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "已删除：$f"
  info "自动继续已结束（已删除自动启动）。"
}

# -----------------------------------------------------------------------------
# 1) 检查
# -----------------------------------------------------------------------------
CHECK_ERRORS=0
check_fail() { fail "$1"; CHECK_ERRORS=$((CHECK_ERRORS+1)); }

cmd_check() {
  title "系统检查"
  CHECK_ERRORS=0

  # Steam Deck：根据 CachyOS Wiki，请勿使用（可能导致无法启动）
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "检测到 Steam Deck（$product）。根据 CachyOS Wiki 不受支持 – 设备可能无法启动。中止。"
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "已检测到 CachyOS"; else check_fail "不是 CachyOS（ID=${ID:-?}）。此脚本仅适用于 CachyOS。"; fi

  if [[ -d /sys/firmware/efi ]]; then ok "UEFI 启动"; else check_fail "不是 UEFI 启动（传统/BIOS）。EAC v2 需要 UEFI + Secure Boot。"; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "存在 TPM 2.0"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "存在 TPM 2.0（/dev/tpmrm0）"
  else
    check_fail "未找到 TPM 2.0。请在 BIOS/UEFI 中启用（Intel：'PTT'，AMD：'fTPM'）。"
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU 已开启"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "BIOS 中已启用 VT-d，但 IOMMU 未开启 -> 缺少内核参数 'intel_iommu=on'（'setup' 会修复）。"
    else
      check_fail "IOMMU 未开启。请在 BIOS 中启用（Intel：'VT-d'，AMD：'AMD-Vi'/'IOMMU'）。"
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "设置了内核参数 'iommu=pt'。EAC 要求 IOMMU 不使用直通模式 – 请删除该参数。"
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot：${sb:-?}（1=开启）   Setup Mode：${sm:-?}（1=开启）"
  if sbctl_has_keys; then info "sbctl 密钥已存在。"; fi

  # 引导程序
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "引导程序：$bl（受支持）";;
    grub) warn "引导程序：GRUB – 根据 CachyOS 仅为实验性支持。不允许加密的 /boot。";;
    *)    check_fail "未检测到引导程序。";;
  esac

  # ESP 空间
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "EFI 分区：$esp（可用：${free_mb} MiB）"
    if (( free_mb < 100 )); then warn "EFI 分区空间不足（<100 MiB）。内核 + initramfs 需要空间。"; fi
  else
    check_fail "未找到 EFI 分区。"
  fi

  # GPU / 模块
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "检测到 NVIDIA（580xx 驱动）-> 需要 linux-cachyos-eac-nvidia-580xx"
    else
      info "检测到 NVIDIA -> 需要 linux-cachyos-eac-nvidia-open（Turing/RTX 20 及更新）"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "已安装 DKMS 软件包：$(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "它们不会在 EAC 内核中加载（例如 VirtualBox）。在普通内核中仍可正常使用。"
  fi

  # 加密 / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "检测到 LUKS 加密。如果通过 TPM 解锁：请准备好密码 – 更换密钥后系统会要求输入。"
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "在此 EFI 分区上检测到 Windows。请准备好 BITLOCKER 恢复密钥！"
    warn "查看地址：https://account.microsoft.com/devices/recoverykey"
  fi

  # 主板厂商（Wiki 中关于华硕/技嘉的提示）
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "主板：${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "华硕/技嘉：根据 Wiki，登记密钥时使用 '--firmware-builtin' 可能导致 'Secure Boot Violation'。"
    warn "因此脚本会自动在不使用 '--firmware-builtin' 的情况下登记密钥。"
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( CHECK_ERRORS > 0 )); then
    fail "发现 $CHECK_ERRORS 个问题。请先解决（通常在 BIOS/UEFI 中）。"
    return 1
  fi
  ok "满足基本要求。"
  return 0
}

# -----------------------------------------------------------------------------
# 2) 备份
# -----------------------------------------------------------------------------
cmd_backup() {
  title "正在创建备份"
  if (( DRY_RUN )); then info "[演练] 将备份到 $BACKUP_DIR"; return 0; fi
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

  # Secure Boot 变量（仅作记录 – 恢复需在 BIOS 中使用"出厂默认密钥"）
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # 引导程序配置
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" 始终指向第一次备份（原始状态），永不覆盖。
  # "neueste"（= 最新）与其他语言版本共用。
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "备份：$BACKUP_DIR"
  info "原始状态保留在链接：$BACKUP_ROOT/original"

  # 若已配置 snapper，则创建 Btrfs 快照
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "fortnite-eac 之前 ${STAMP}" >> "$LOG" 2>&1; then
      ok "已创建 snapper 快照（可通过 Limine 快照菜单等方式恢复）。"
    fi
  fi
}

# -----------------------------------------------------------------------------
# 应急说明
# -----------------------------------------------------------------------------
write_notes() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTES_FILE" <<EOF
=====================================================================
 应急说明 – 在 CachyOS 上配置 Fortnite/EAC   (${STAMP})
=====================================================================
备份：  ${BACKUP_ROOT}/original   （原始状态）
日志：  ${LOG_DIR}/

1) 电脑能启动，但直接进入 EAC 内核 / 错误的启动项
   - systemd-boot：开机时按住 空格键 -> 出现菜单
     -> 选择普通的 "CachyOS" 启动项。
   - Limine/rEFInd/GRUB：直接重启即可（EAC 只是一次性的）。
   - 之后：  sudo ${INSTALL_PATH} rescue

2) "Secure Boot Violation" / "Invalid signature" / 电脑完全无法启动
   - 进入 BIOS/UEFI（开机时通常按 DEL、F2 或 F12）
   - Secure Boot -> 关闭 -> 保存 -> 重启
   - Linux 即可正常启动。
   - 之后：  sudo ${INSTALL_PATH} rescue
   - 如果仍然不行：在 BIOS 中选择 "Restore Factory Keys" /
     "Install default Secure Boot keys"，然后关闭 Secure Boot。
   - 华硕/技嘉：已知 "--firmware-builtin" 存在问题。
     不带该选项重新登记密钥：
       sudo sbctl enroll-keys --microsoft --custom   （先在 BIOS 中进入 Setup Mode）

3) Windows 要求输入 BitLocker 恢复密钥
   - 密钥位于 https://account.microsoft.com/devices/recoverykey
     （用手机/另一台电脑查看）。更改 Secure Boot 后出现这种情况是正常的。

4) 磁盘加密（带 TPM 的 LUKS）要求输入密码
   - 输入平常的 LUKS 密码。然后重新绑定 TPM：
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <设备>

5) 什么都无法启动（用 U 盘救援）
   - 用 CachyOS Live U 盘启动（先在 BIOS 中关闭 Secure Boot）
   - 挂载根分区，例如（Btrfs）：
       sudo mount -o subvol=@ /dev/<根分区> /mnt
       sudo mount /dev/<EFI分区> /mnt/boot      （或 /mnt/boot/efi）
       sudo arch-chroot /mnt
       ${INSTALL_PATH} rescue
   - 或删除 EAC 内核：   ${INSTALL_PATH} remove

6) Fortnite 提示"系统不受支持"
   - 通常是启动项不对。用 "sudo ${INSTALL_PATH} boot" 启动，
     然后运行 "sudo eac-status" – 所有项都必须是 [ OK ]。
   - "2 signatures"/"Database Key" 警告：sbctl 重新签名了 EAC 文件。
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTES_FILE"
  ok "应急说明：$NOTES_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTES_FILE" "$esp/FORTNITE-EAC-EMERGENCY.txt" 2>/dev/null \
      && info "EFI 分区上的副本（也可从 Live U 盘/Windows 读取）：$esp/FORTNITE-EAC-EMERGENCY.txt"
  fi
  warn "提示：用手机拍下 $NOTES_FILE – 紧急情况下你将无法看到 Linux 屏幕。"
}

rescue_hint() {
  echo
  printf '%s>>> 紧急情况：%s  sudo %s rescue   |  说明：%s  |  日志：%s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTES_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "脚本已安装到 $INSTALL_PATH（可在任意位置用 'sudo ${SELF_NAME}' 调用）。"
  fi
}

# -----------------------------------------------------------------------------
# 3) 配置
# -----------------------------------------------------------------------------
cmd_setup() {
  title "配置（第 1 阶段）"
  fix_iommu; [[ $? -eq 2 ]] && { info "重启后请再次运行：sudo ${SELF_NAME} setup"; exit 0; }
  cmd_check || { ask "检查发现了问题。仍然继续吗？" n || exit 1; }

  cmd_backup
  self_install
  write_notes

  # 如果还没有 sbctl 密钥，就需要 Setup Mode
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "需要 Setup Mode"
    cat <<EOF
你的固件不在 "Setup Mode"，而且你还没有自己的密钥。
CachyOS 需要登记你自己的 Secure Boot 密钥 + "CachyOS EAC CA" 证书。
为此需要 Setup Mode。操作方法：

  1. 电脑马上会重启进入 BIOS/UEFI。
  2. 在 "Secure Boot" 下（通常位于 Boot/Security/Advanced）：
       - Secure Boot：保持关闭或将其关闭
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         或 "Reset to Setup Mode"
         （不是 "Restore Factory Keys" – 那是相反的操作）
  3. 保存，启动 CachyOS，然后再次运行：  sudo ${SELF_NAME} setup

别担心：之后会重新登记微软的密钥
（Windows、显卡固件等都能继续正常工作）。
EOF
    if ask "现在重启进入 BIOS/UEFI 吗？" y; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "固件处于 Setup Mode。"
  sbctl_has_keys && ok "将继续使用已有的 sbctl 密钥。"

  title "正在更新系统"
  info "eac-setup 需要 cachyos-settings >= 1.4.4 – 因此先进行完整更新。"
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "未找到 'eac-setup' – cachyos-settings 版本过旧？"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "仍然没有 eac-setup。中止。"; rescue_hint; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # 华硕/技嘉：根据 CachyOS Wiki，登记密钥时不要使用 --firmware-builtin
  # （否则会出现重复条目 / "Secure Boot Violation"）。之后 eac-setup 会
  # 识别已有的 sbctl 密钥并完成其余步骤。
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "登记密钥（华硕/技嘉专用流程）"
    cat <<EOF
主板：${vendor}
根据 CachyOS Wiki，华硕和技嘉主板应使用以下命令登记密钥：
  sbctl enroll-keys --microsoft --custom
即不使用 --firmware-builtin。脚本接下来将：
  1. 安装 sbctl + cachyos-eac-signing-key（供 sbctl 使用的 EAC 证书）
  2. sbctl create-keys          （创建你自己的密钥）
  3. sbctl enroll-keys --microsoft --custom
     （将你的密钥 + 微软密钥 + CachyOS EAC CA 写入固件）
之后 eac-setup 会使用已有的密钥继续。
EOF
    ask "现在按此方式登记密钥吗？" y || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA 已登记。"
      else
        fail "列表中缺少 CachyOS EAC CA。请检查上方输出和日志，不要继续。"
        rescue_hint; exit 1
      fi
      if setup_mode_on; then
        # 技嘉（AMI）只有在重启后才会应用新密钥。
        # 否则 eac-setup 会尝试再次登记，并因 EFI 变量被锁定而失败。
        # 重启后，eac-setup 会发现证书已存在并跳过登记。
        title "需要重启"
        info "密钥已登记，但你的固件只有在重启后才会应用它们"
        info "（它仍然报告 'Setup Mode'）。之后会自动继续执行 eac-setup。"
        info "Secure Boot 保持关闭 – 现在无需在 BIOS 中做任何操作。"
        autostart_on
        ask "现在重启吗？" y && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # 保护措施：密钥和证书都在，但固件仍处于 Setup Mode。
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "密钥已登记，但重启后固件仍然报告 'Setup Mode'。"
    fail "这样 eac-setup 会尝试再次登记并失败。因此在此停止。"
    info "请拍下 BIOS 中 Boot -> Secure Boot 的页面（尤其是 'System Mode' / 'Secure Boot Mode'）。"
    rescue_hint; exit 1
  fi

  title "CachyOS 官方 eac-setup"
  cat <<EOF
根据 CachyOS Wiki，eac-setup 会：
  - 将 "CachyOS EAC CA" 登记到 Secure Boot 数据库（你的密钥保持不变）
  - 安装 linux-cachyos-eac（已签名内核）+ systemd-boot-cachyos-signed
  - 用你自己的密钥为普通内核签名
  - 创建独立的启动项 "CachyOS (EAC)"
你的普通启动项会保留。
EOF
  ask "现在运行 eac-setup 吗？" y || exit 0
  run_or_ask eac-setup

  # EAC 内核的额外模块（DKMS 在那里无法使用）
  title "EAC 内核的驱动模块"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "需要：${pk[*]}"
    info "（NVIDIA：-open = Turing/RTX 20 及更新；-580xx = Maxwell/Pascal/Volta，例如 GTX 900/1000）"
    if ask "安装这些软件包吗？" y; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "不需要额外模块。"
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "已安装 linux-cachyos-eac-headers – 根据 Wiki 不应安装（DKMS 会尝试编译）。"
    ask "删除 linux-cachyos-eac-headers 吗？" y && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "验证"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$count" == "1" ]]; then
      ok "CachyOS EAC CA 在 Secure Boot 数据库中恰好出现一次。"
    elif [[ "$count" == "0" ]]; then
      fail "缺少 CachyOS EAC CA。请勿开启 Secure Boot。检查日志，必要时重新运行 'sudo eac-setup'。"
      rescue_hint; exit 1
    else
      fail "CachyOS EAC CA 在数据库中出现了 ${count} 次（技嘉/华硕的已知问题）。"
      fail "请勿开启 Secure Boot。请分享日志。"
      rescue_hint; exit 1
    fi
  fi

  title "下一步"
  if secure_boot_on; then
    ok "Secure Boot 已开启。"
    if ask "现在一次性启动到 EAC 内核吗？" y; then cmd_boot; fi
  else
    cat <<EOF
现在请在 BIOS/UEFI 中开启 Secure Boot：
  1. 电脑会重启进入 BIOS/UEFI
  2. Secure Boot -> 开启  （"Custom/User" 模式即可）
  3. 保存。普通的 CachyOS 会启动。
  4. 然后：  sudo ${SELF_NAME}      （向导会继续）

如果之后无法启动 -> 见应急说明第 2 项（再次关闭 Secure Boot）。
EOF
    autostart_on
    ask "现在重启进入 BIOS/UEFI 吗？" y && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) 启动（到 EAC 内核）
# -----------------------------------------------------------------------------
cmd_boot() {
  title "启动到 EAC 内核"
  secure_boot_on || { fail "Secure Boot 已关闭。请先在 BIOS 中开启。"; return 1; }
  info "重要：不要从 Limine/GRUB 菜单中选择 EAC 内核 – 检查会失败。"
  info "重启后：打开终端 ->  sudo ${SELF_NAME} status"
  ask "现在重启吗（eac-setup boot）？" y || return 0
  autostart_on
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) 状态
# -----------------------------------------------------------------------------
cmd_status() {
  title "EAC 状态"
  info "内核：$(uname -r)"
  info "Secure Boot：$(secure_boot_on && echo 开启 || echo 关闭)   Lockdown：$(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "当前运行的是 EAC 内核。"; else warn "当前不是 EAC 内核（eac-status 会显示错误）。"; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "所有检查均已通过 – Fortnite 应该可以启动。"
      return 0
    fi
    warn "并非所有检查都通过。请查看上方输出和应急说明第 6 项。"
    return 1
  else
    fail "未找到 eac-status（需要 cachyos-settings >= 1.4.2）。"
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) 启动器
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher（Linux Preview）"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "请以普通用户身份用 sudo 运行（不要直接以 root 运行）。"; return 1; }
  cat <<EOF
Epic 官方只提供 .deb（Ubuntu/Debian）。对于 CachyOS，有两个由社区维护的
非官方软件包：
  1) AUR：epic-games-launcher-bin   （使用 Epic 官方的 AppImage）
  2) Flatpak：com.epicgames.launcher（Flathub）
然后：打开启动器，登录，安装 Fortnite – EAC v2 会自动安装。
目前在 Linux 上无法参加锦标赛。
EOF
  local choice
  read -r -p "选择 [1=AUR（默认），2=Flatpak，0=跳过]：" choice </dev/tty
  _log_file QUESTION "启动器选择：${choice:-1}"
  case "${choice:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "既没有 paru 也没有 yay。请先安装一个：  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "已跳过。" ;;
  esac
}

# -----------------------------------------------------------------------------
# 救援
# -----------------------------------------------------------------------------
cmd_rescue() {
  title "救援模式"
  autostart_off
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "在 $BACKUP_ROOT 中未找到备份。"
    info "手动处理：$NOTES_FILE （或在 BIOS 中关闭 Secure Boot）"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "使用备份：$src"
  info "接下来会进行（每一步都会先询问）："
  info "  a) 删除一次性的 'BootNext'"
  info "  b) 恢复原来的启动顺序"
  info "  c) 恢复引导程序配置（systemd-boot loader.conf / limine.conf）"
  info "  d) 可选：卸载 EAC 内核"
  info "不会改动 Secure Boot 密钥（只有在 BIOS 中操作才安全）。"

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) 删除 BootNext 吗？" y && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # 只保留仍然存在的启动项
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neworder; neworder="$(IFS=,; echo "${valid[*]}")"
      info "当前：$(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   原始：$neworder"
      ask "b) 恢复原来的启动顺序吗？" y && run efibootmgr -o "$neworder"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) 从备份恢复 systemd-boot 的 loader.conf 吗（默认启动项/超时）？" y; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.before-rescue-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf 已恢复（超时/默认项与之前相同）。EAC 启动项仍可在菜单中选择。"
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) 从备份恢复 $dst 吗？" n && {
        run cp -a "$dst" "${dst}.before-rescue-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) 完全删除 EAC 内核吗？" n; then
    cmd_remove
  fi
  ok "救援步骤已完成。重启后应能启动你平常的 CachyOS。"
  info "如果出现 'Secure Boot Violation'：在 BIOS 中关闭 Secure Boot – 见 $NOTES_FILE"
}

# -----------------------------------------------------------------------------
# 删除
# -----------------------------------------------------------------------------
cmd_remove() {
  title "删除 EAC 内核"
  autostart_off
  if running_eac_kernel; then
    fail "你当前正在 EAC 内核中。请先正常启动，然后再删除。"
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "未安装 EAC 内核软件包。"; return 0; fi
  info "将被删除：${pk[*]}"
  info "保留：systemd-boot-cachyos-signed、你的 Secure Boot 密钥和 CachyOS EAC CA"
  info "（都无害；在 Secure Boot 开启时删除已签名的引导程序可能导致无法启动）。"
  ask "继续吗？" n || return 0
  cmd_backup
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "残留的启动项：$stale （可以删除）"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "固件启动项 'CachyOS EAC' 仍然存在。删除方法：sudo efibootmgr -b <编号> -B"
  ok "EAC 内核已删除。"
}

# -----------------------------------------------------------------------------
# 向导
# -----------------------------------------------------------------------------
cmd_wizard() {
  title "CachyOS 上的 Fortnite 向导"
  if ! pkg_installed linux-cachyos-eac; then
    info "阶段：尚未配置。"
    cmd_setup
  elif ! secure_boot_on; then
    info "阶段：EAC 已安装，但 Secure Boot 已关闭。"
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$count" != "1" ]]; then
        fail "CachyOS EAC CA 在 Secure Boot 数据库中出现了 ${count} 次（应恰好 1 次）。"
        fail "请勿开启 Secure Boot。请分享日志：$LOG"
        rescue_hint; return 1
      fi
      ok "CachyOS EAC CA 在数据库中恰好出现一次 – 可以开启 Secure Boot。"
    fi
    info "-> 在 BIOS/UEFI 中：Boot -> Secure Boot -> Secure Boot: Enabled -> 按 F10 保存。"
    autostart_on
    ask "现在重启进入 BIOS/UEFI 吗？" y && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "阶段：全部配置完成，你当前在普通内核中。"
    cmd_boot
  else
    info "阶段：你当前在 EAC 内核中。"
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "现在安装 Epic Games Launcher 吗？" y && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_off
        ok "配置完成。打开启动器，登录，安装 Fortnite – 玩得开心！"
        info "下次：在普通 CachyOS 中运行 'sudo ${SELF_NAME}' -> 启动到 EAC 内核。"
      fi
      info "玩完后直接重启 -> 回到你平常的 CachyOS。"
    fi
  fi
  rescue_hint
}

show_help() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

用法：  sudo $0 [命令] [--dry-run]
  （无）      向导 – 自动识别阶段
  check       仅检查，不做任何修改
  backup      仅创建备份
  setup       完整配置（第 1 阶段）
  boot        一次性启动到 EAC 内核
  status      在 EAC 内核中运行 eac-status
  launcher    安装 Epic Games Launcher
  rescue      从备份恢复启动配置
  remove      卸载 EAC 内核
  notes       （重新）生成应急说明
  help        本帮助
EOF
}

# -----------------------------------------------------------------------------
# 主程序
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
(( DRY_RUN )) && warn "演练：不会做任何修改。"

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
  *) fail "未知命令：$COMMAND"; show_help; exit 1 ;;
esac
rc=$?
info "完成（退出码 $rc）。日志：$LOG"
exit $rc
