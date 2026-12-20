#!/usr/bin/env bash
# =============================================================================
#  fortnite-eac.ja.sh  –  CachyOS で Fortnite（Easy Anti-Cheat Linux v2）をセットアップ
# =============================================================================
#  2026年12月時点。CachyOS Wiki の公式ガイドに基づく:
#  https://wiki.cachyos.org/configuration/easy_anti_cheat/
#
#  スクリプトの内容（概要）:
#    1. check     – ハードウェア/ファームウェア/システムが EAC v2 の要件を満たすか確認
#                   （Intel で 'intel_iommu=on' だけが足りない場合、'setup' が自動で追加）
#    2. backup    – ブートエントリ、Secure Boot 鍵、ブートローダー設定をバックアップ
#    3. setup     – システム更新、CachyOS 公式の "eac-setup" を実行、
#                   EAC カーネル用の NVIDIA/ZFS/r8125 モジュールをインストール
#    4. boot      – 署名済み EAC カーネルで一度だけ起動（"eac-setup boot"）
#    5. status    – EAC カーネルで "eac-status" を実行（すべて OK である必要あり）
#    6. launcher  – Epic Games Launcher（Linux Preview）をインストール
#    rescue       – バックアップから起動順序/ブートローダー設定を復元
#    remove       – EAC カーネルとモジュールをアンインストール
#
#  引数なしで起動すると、現在の段階を自動判定するウィザードが始まります。
#  オプション --dry-run: 何が起こるかを表示するだけ。
#
#  ログ:         /var/log/fortnite-eac/fortnite-eac-<日時>.log
#  バックアップ: /var/backups/fortnite-eac/<日時>/
#  緊急メモ:     /root/FORTNITE-EAC-EMERGENCY.txt（EFI パーティションにもコピー）
# =============================================================================

set -u   # あえて pipefail なし: パイプ内の "grep -q" が偶発的に誤った結果を返すため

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
# 出力とログ
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_BLD=""; C_RST=""
fi

_log_file() { [[ -n "${LOG:-}" && -w "$(dirname "$LOG")" ]] && printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG"; }
info()  { printf '%s[情報]%s  %s\n' "$C_BLU" "$C_RST" "$*"; _log_file INFO "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$C_GRN" "$C_RST" "$*"; _log_file OK "$*"; }
warn()  { printf '%s[警告]%s  %s\n' "$C_YEL" "$C_RST" "$*"; _log_file WARN "$*"; }
fail()  { printf '%s[エラー]%s %s\n' "$C_RED" "$C_RST" "$*"; _log_file ERROR "$*"; }
title() { printf '\n%s==== %s ====%s\n' "$C_BLD" "$*" "$C_RST"; _log_file SECTION "$*"; }

# はい/いいえの質問。$1 = 質問、$2 = 既定値 (y/n)
ask() {
  local q="$1" def="${2:-n}" ans hint
  [[ "$def" == "y" ]] && hint="[Y/n]" || hint="[y/N]"
  while true; do
    read -r -p "$(printf '%s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint")" ans </dev/tty || ans=""
    ans="${ans:-$def}"
    case "${ans,,}" in
      y|yes|はい) _log_file QUESTION "$q -> yes"; return 0 ;;
      n|no|いいえ) _log_file QUESTION "$q -> no";  return 1 ;;
    esac
  done
}

# コマンドを実行し、出力をリアルタイムで表示しつつログにも記録。
# "script" で端末を保持するため、対話型プログラム（pacman、eac-setup）も普通に動作。
run() {
  local cmd; cmd="$(printf '%q ' "$@")"
  _log_file COMMAND "$cmd"
  if (( DRY_RUN )); then
    printf '%s[ドライラン]%s %s\n' "$C_YEL" "$C_RST" "$cmd"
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

# run() と同じだが、失敗時に続行か中止かを尋ねる。
run_or_ask() {
  if ! run "$@"; then
    fail "コマンドが失敗しました: $*"
    fail "詳細はログを参照: $LOG"
    if ask "それでも続行しますか？（いいえ = 安全に中止）" n; then
      return 0
    fi
    rescue_hint
    exit 1
  fi
}

# 読み取りのみ + ログ記録（診断用、何も変更しない）
capture() {
  local cmd; cmd="$(printf '%q ' "$@")"
  { printf '\n----- %s -----\n' "$cmd"; "$@" 2>&1; } >> "$LOG" 2>&1 || true
}

on_interrupt() {
  echo
  warn "Ctrl+C で中断されました。"
  rescue_hint
  exit 130
}
trap on_interrupt INT TERM

# -----------------------------------------------------------------------------
# 補助関数: 状態の判定
# -----------------------------------------------------------------------------
need_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "sudo で実行してください:  sudo $0 $*"
    exit 1
  fi
}

setup_logging() {
  mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  {
    echo "=================================================================="
    echo " fortnite-eac.ja.sh v${VERSION}  –  開始: $(date)"
    echo " 呼び出し: $0 ${ARGS_ORIG:-}"
    echo " ユーザー: ${SUDO_USER:-root}   カーネル: $(uname -r)"
    echo "=================================================================="
  } >> "$LOG"
  info "ログファイル: $LOG"
}

real_user() { echo "${SUDO_USER:-}"; }

efi_var_byte() {
  # グローバル EFI 変数（SecureBoot、SetupMode）のデータバイトを読む。出力: 0/1/空
  local f="/sys/firmware/efi/efivars/$1-${EFI_GLOBAL_GUID}"
  [[ -r "$f" ]] || { echo ""; return; }
  od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' '
}
secure_boot_on() { [[ "$(efi_var_byte SecureBoot)" == "1" ]]; }
setup_mode_on()  { [[ "$(efi_var_byte SetupMode)"  == "1" ]]; }

pkg_installed() { pacman -Q "$1" >/dev/null 2>&1; }

# 実行中のカーネルは EAC パッケージのものか？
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
    echo "不明"
  fi
}

# -----------------------------------------------------------------------------
# IOMMU の修正: BIOS で VT-d は有効だが、カーネルが Intel IOMMU を自動で
# 有効にしない -> カーネルパラメーター "intel_iommu=on" を追加。
# 戻り値: 0 = 何もしない / 再起動なしで完了、2 = 変更済み、再起動が必要
# -----------------------------------------------------------------------------
iommu_active() { [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; }

fix_iommu() {
  iommu_active && return 0
  title "IOMMU の修正"

  if grep -qwE 'intel_iommu=off|iommu=off' /proc/cmdline; then
    warn "カーネルコマンドラインに 'intel_iommu=off' または 'iommu=off' があります – 削除が必要です（下記参照）。"
  fi
  if ! grep -q GenuineIntel /proc/cpuinfo; then
    warn "Intel CPU ではありません。AMD では BIOS で（'IOMMU'/'AMD-Vi'）有効にすれば"
    warn "通常 IOMMU は自動で有効になります。BIOS を確認してください。"
    return 0
  fi
  # ACPI テーブル DMAR は BIOS で VT-d が本当に有効な場合にのみ存在する。
  if [[ ! -e /sys/firmware/acpi/tables/DMAR ]]; then
    fail "ファームウェアが VT-d を報告していません（ACPI テーブル DMAR がありません）。"
    fail "BIOS で 'VT-d' ではなく 'Intel Virtualization Technology' だけが有効になっている可能性があります。"
    info "Gigabyte: 通常は Settings -> Miscellaneous -> VT-d -> Enabled。その後スクリプトを再実行してください。"
    return 0
  fi
  ok "BIOS で VT-d は有効です（DMAR あり）。足りないのはカーネルパラメーター 'intel_iommu=on' だけです。"
  if grep -qw 'intel_iommu=on' /proc/cmdline; then
    warn "'intel_iommu=on' は設定済みですが、IOMMU は無効のままです。'sudo dmesg | grep -iE \"DMAR|IOMMU\"' を確認してください。"
    return 0
  fi

  local bl; bl="$(detect_bootloader)"
  local file="" regen_cmd=()
  case "$bl" in
    limine)
      file="/etc/default/limine"
      [[ -f "$file" ]] || { fail "$file が見つかりません。"; return 0; }
      if command -v limine-update >/dev/null; then regen_cmd=(limine-update)
      elif command -v limine-mkinitcpio >/dev/null; then regen_cmd=(limine-mkinitcpio)
      else fail "limine-update も limine-mkinitcpio も見つかりません。"; return 0; fi ;;
    grub)
      file="/etc/default/grub"; regen_cmd=(grub-mkconfig -o /boot/grub/grub.cfg) ;;
    systemd-boot)
      if [[ -f /etc/sdboot-manage.conf ]]; then file="/etc/sdboot-manage.conf"; regen_cmd=(sdboot-manage gen)
      else fail "sdboot-manage のない systemd-boot: <ESP>/loader/entries/ のエントリに手動で 'intel_iommu=on' を追加してください。"; return 0; fi ;;
    *)
      fail "ブートローダー '$bl': カーネルコマンドラインに手動で 'intel_iommu=on' を追加してください。"; return 0 ;;
  esac

  info "スクリプトはこれから次を行います:"
  info "  1. $file をバックアップ（$BACKUP_ROOT/ へ）"
  info "  2. $file のカーネルコマンドラインに 'intel_iommu=on' を追加"
  info "  3. ブートエントリを再生成: ${regen_cmd[*]}"
  info "  4. 再起動を提案 – その後スクリプトを再実行するだけ"
  ask "この方法で IOMMU を有効にしますか？" y || return 0

  if (( DRY_RUN )); then info "[ドライラン] 変更なし。"; return 0; fi
  mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
  local bak; bak="$BACKUP_ROOT/$(basename "$file").before-iommu-${STAMP}"
  cp -a "$file" "$bak" && ok "バックアップ: $bak"

  case "$bl" in
    limine)
      # /etc/default/limine は Bash として読み込まれる。"+=" で既存の行に追記。
      printf '\n# fortnite-eac により追加 (%s): Easy Anti-Cheat v2 用の IOMMU\nKERNEL_CMDLINE[default]+=" intel_iommu=on"\n' "$STAMP" >> "$file" ;;
    grub)
      sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
    systemd-boot)
      sed -i -E 's/^(LINUX_OPTIONS=")(.*)"/\1\2 intel_iommu=on"/' "$file" ;;
  esac
  _log_file CHANGE "intel_iommu=on を $file に追加（バックアップ: $bak）"
  if ! grep -q 'intel_iommu=on' "$file"; then
    fail "変更に失敗しました – ファイルを元に戻します。"
    cp -a "$bak" "$file"; return 0
  fi
  run_or_ask "${regen_cmd[@]}"
  ok "IOMMU パラメーターを設定しました。元に戻すには:  sudo cp -a '$bak' '$file' && sudo ${regen_cmd[*]}"
  if ask "今すぐ再起動しますか？（その後: sudo ${SELF_NAME} setup）" y; then
    run systemctl reboot
  fi
  return 2
}

# -----------------------------------------------------------------------------
# 再起動後に自動で続行（KDE の自動起動）
# ログイン後にウィザード入りの Konsole が開きます。sudo パスワードを
# 入力するだけです。すべて完了したら削除されます。
# -----------------------------------------------------------------------------
AUTOSTART_NAME="fortnite-eac-weiter.desktop"

autostart_file() {
  local u home; u="$(real_user)"; [[ -z "$u" || "$u" == root ]] && return 1
  home="$(getent passwd "$u" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || return 1
  echo "${home}/.config/autostart/${AUTOSTART_NAME}"
}

autostart_on() {
  (( DRY_RUN )) && { info "[ドライラン] 再起動後の自動起動を設定します"; return 0; }
  local f u g; f="$(autostart_file)" || return 0; u="$(real_user)"; g="$(id -gn "$u")"
  command -v konsole >/dev/null || { warn "Konsole が見つかりません – 再起動後に自分で 'sudo ${SELF_NAME}' を実行してください。"; return 0; }
  install -d -o "$u" -g "$g" "$(dirname "$f")"
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=Fortnite EAC セットアップを続行
Comment=fortnite-eac が作成し、自動的に削除します
Exec=konsole --hold -e sudo ${INSTALL_PATH}
X-KDE-autostart-phase=2
EOF
  chown "$u:$g" "$f"
  _log_file AUTOSTART "作成: $f"
  info "再起動後は自動で続行します（Konsole が開くので sudo パスワードを入力するだけ）。"
}

autostart_off() {
  local f; f="$(autostart_file)" || return 0
  # 安全策: この 1 ファイルのみ、ディレクトリは絶対に対象にしない
  [[ "$f" == */.config/autostart/"${AUTOSTART_NAME}" && -f "$f" ]] || return 0
  (( DRY_RUN )) || rm -f -- "$f"
  _log_file AUTOSTART "削除: $f"
  info "自動続行を終了しました（自動起動を削除）。"
}

# -----------------------------------------------------------------------------
# 1) 確認
# -----------------------------------------------------------------------------
CHECK_ERRORS=0
check_fail() { fail "$1"; CHECK_ERRORS=$((CHECK_ERRORS+1)); }

cmd_check() {
  title "システム確認"
  CHECK_ERRORS=0

  # Steam Deck: CachyOS Wiki によると使用禁止（起動不能になる恐れ）
  local product; product="$(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  if [[ "$product" == "Jupiter" || "$product" == "Galileo" ]]; then
    check_fail "Steam Deck を検出しました（$product）。CachyOS Wiki によると非対応 – 起動不能になる恐れがあります。中止します。"
    exit 1
  fi

  [[ -f /etc/os-release ]] && . /etc/os-release
  if [[ "${ID:-}" == "cachyos" ]]; then ok "CachyOS を検出"; else check_fail "CachyOS ではありません（ID=${ID:-?}）。このスクリプトは CachyOS 専用です。"; fi

  if [[ -d /sys/firmware/efi ]]; then ok "UEFI 起動"; else check_fail "UEFI 起動ではありません（レガシー/BIOS）。EAC v2 には UEFI + Secure Boot が必要です。"; fi

  # TPM 2.0
  if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]] && [[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" == "2" ]]; then
    ok "TPM 2.0 あり"
  elif [[ -e /dev/tpmrm0 ]]; then
    ok "TPM 2.0 あり（/dev/tpmrm0）"
  else
    check_fail "TPM 2.0 が見つかりません。BIOS/UEFI で有効にしてください（Intel: 'PTT'、AMD: 'fTPM'）。"
  fi

  # IOMMU
  if [[ -d /sys/class/iommu ]] && [[ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]]; then
    ok "IOMMU 有効"
  else
    if [[ -e /sys/firmware/acpi/tables/DMAR ]]; then
      check_fail "BIOS で VT-d は有効ですが IOMMU が無効です -> カーネルパラメーター 'intel_iommu=on' がありません（'setup' で修正）。"
    else
      check_fail "IOMMU が無効です。BIOS で有効にしてください（Intel: 'VT-d'、AMD: 'AMD-Vi'/'IOMMU'）。"
    fi
  fi
  if grep -qwE 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    warn "カーネルパラメーター 'iommu=pt' が設定されています。EAC はパススルーなしの IOMMU を要求します – パラメーターを削除してください。"
  fi

  # Secure Boot / Setup Mode
  local sb sm; sb="$(efi_var_byte SecureBoot)"; sm="$(efi_var_byte SetupMode)"
  info "Secure Boot: ${sb:-?}（1=有効）   Setup Mode: ${sm:-?}（1=有効）"
  if sbctl_has_keys; then info "sbctl の鍵はすでに存在します。"; fi

  # ブートローダー
  local bl; bl="$(detect_bootloader)"
  case "$bl" in
    systemd-boot|limine|refind) ok "ブートローダー: $bl（対応）";;
    grub) warn "ブートローダー: GRUB – CachyOS によると実験的な対応のみ。暗号化された /boot は不可。";;
    *)    check_fail "ブートローダーを検出できません。";;
  esac

  # ESP の空き容量
  local esp free_mb; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    free_mb="$(df -Pm "$esp" | awk 'NR==2{print $4}')"
    info "EFI パーティション: $esp（空き: ${free_mb} MiB）"
    if (( free_mb < 100 )); then warn "EFI パーティションの空きが少ない（<100 MiB）。カーネル + initramfs に容量が必要です。"; fi
  else
    check_fail "EFI パーティションが見つかりません。"
  fi

  # GPU / モジュール
  if lspci 2>/dev/null | grep -qi 'nvidia'; then
    if pkg_installed nvidia-580xx-dkms || pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then
      info "NVIDIA（580xx ドライバー）を検出 -> linux-cachyos-eac-nvidia-580xx が必要"
    else
      info "NVIDIA を検出 -> linux-cachyos-eac-nvidia-open が必要（Turing/RTX 20 以降）"
    fi
  fi
  if pacman -Qq 2>/dev/null | grep -q -- '-dkms$'; then
    warn "DKMS パッケージがインストールされています: $(pacman -Qq | grep -- '-dkms$' | tr '\n' ' ')"
    warn "これらは EAC カーネルでは読み込まれません（例: VirtualBox）。通常のカーネルでは引き続き動作します。"
  fi

  # 暗号化 / Windows
  if lsblk -o FSTYPE 2>/dev/null | grep -q crypto_LUKS; then
    warn "LUKS 暗号化を検出しました。TPM で解除している場合: パスフレーズを用意してください – 鍵の変更後に求められます。"
  fi
  if [[ -n "$esp" && -f "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
    warn "この EFI パーティションに Windows を検出しました。BITLOCKER 回復キーを用意してください！"
    warn "確認先: https://account.microsoft.com/devices/recoverykey"
  fi

  # マザーボードのメーカー（Wiki の ASUS/Gigabyte に関する注意）
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  info "マザーボード: ${vendor:-?} $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  if [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    warn "ASUS/Gigabyte: Wiki によると、鍵の登録時に '--firmware-builtin' が 'Secure Boot Violation' を引き起こすことがあります。"
    warn "そのためスクリプトは '--firmware-builtin' なしで鍵を自動登録します。"
  fi

  capture uname -a
  capture cat /proc/cmdline
  capture efibootmgr -v
  capture lsblk -f
  command -v sbctl >/dev/null && capture sbctl status

  echo
  if (( CHECK_ERRORS > 0 )); then
    fail "$CHECK_ERRORS 件の問題が見つかりました。先に修正してください（多くは BIOS/UEFI で）。"
    return 1
  fi
  ok "基本要件を満たしています。"
  return 0
}

# -----------------------------------------------------------------------------
# 2) バックアップ
# -----------------------------------------------------------------------------
cmd_backup() {
  title "バックアップを作成中"
  if (( DRY_RUN )); then info "[ドライラン] $BACKUP_DIR にバックアップします"; return 0; fi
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

  # Secure Boot 変数（記録用のみ – 復元は BIOS の「工場出荷時の鍵」で行う）
  mkdir -p "$BACKUP_DIR/efivars"
  for v in PK KEK db dbx SecureBoot SetupMode; do
    cp /sys/firmware/efi/efivars/${v}-* "$BACKUP_DIR/efivars/" 2>/dev/null || true
  done
  command -v sbctl >/dev/null && { sbctl status; sbctl list-enrolled-keys; } > "$BACKUP_DIR/sbctl.txt" 2>&1

  # ブートローダー設定
  if [[ -n "$esp" ]]; then
    [[ -d "$esp/loader" ]] && cp -a "$esp/loader" "$BACKUP_DIR/esp-loader"
    for f in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do [[ -f "$f" ]] && cp -a "$f" "$BACKUP_DIR/"; done
    [[ -d "$esp/EFI/refind" ]] && cp -a "$esp/EFI/refind/refind.conf" "$BACKUP_DIR/" 2>/dev/null
  fi
  for f in /boot/limine.conf /boot/limine/limine.conf /etc/default/limine /etc/default/grub /boot/grub/grub.cfg; do
    [[ -f "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/" 2>/dev/null
  done
  [[ -d /var/lib/sbctl ]] && cp -a /var/lib/sbctl "$BACKUP_DIR/sbctl-state" 2>/dev/null

  # "original" は常に最初のバックアップ（元の状態）を指し、上書きされない。
  # "neueste"（= 最新）は他の言語版と共有。
  if [[ ! -e "$BACKUP_ROOT/original" ]]; then ln -s "$BACKUP_DIR" "$BACKUP_ROOT/original"; fi
  ln -sfn "$BACKUP_DIR" "$BACKUP_ROOT/neueste"

  ok "バックアップ: $BACKUP_DIR"
  info "元の状態は次のリンクに残ります: $BACKUP_ROOT/original"

  # snapper が設定されていれば Btrfs スナップショット
  if command -v snapper >/dev/null && snapper list-configs 2>/dev/null | grep -qw root; then
    if snapper -c root create -d "fortnite-eac 実行前 ${STAMP}" >> "$LOG" 2>&1; then
      ok "snapper スナップショットを作成しました（Limine のスナップショットメニューなどから復元可能）。"
    fi
  fi
}

# -----------------------------------------------------------------------------
# 緊急メモ
# -----------------------------------------------------------------------------
write_notes() {
  (( DRY_RUN )) && return 0
  local esp; esp="$(esp_path)"
  cat > "$NOTES_FILE" <<EOF
=====================================================================
 緊急メモ – CachyOS での Fortnite/EAC セットアップ   (${STAMP})
=====================================================================
バックアップ: ${BACKUP_ROOT}/original   （元の状態）
ログ:         ${LOG_DIR}/

1) PC は起動するが、EAC カーネル / 違うエントリで起動してしまう
   - systemd-boot: 起動時に スペースキー を押し続ける -> メニューが出る
     -> 通常の "CachyOS" エントリを選ぶ。
   - Limine/rEFInd/GRUB: 再起動するだけでよい（EAC は一度きり）。
   - その後:  sudo ${INSTALL_PATH} rescue

2) "Secure Boot Violation" / "Invalid signature" / PC がまったく起動しない
   - BIOS/UEFI に入る（起動時に通常 DEL、F2、F12）
   - Secure Boot -> 無効 -> 保存 -> 再起動
   - これで Linux は通常どおり起動します。
   - その後:  sudo ${INSTALL_PATH} rescue
   - それでもだめなら: BIOS で "Restore Factory Keys" /
     "Install default Secure Boot keys" を選び、Secure Boot を無効に。
   - ASUS/Gigabyte: "--firmware-builtin" の既知の問題。
     このオプションなしで鍵を再登録:
       sudo sbctl enroll-keys --microsoft --custom   （先に BIOS で Setup Mode）

3) Windows が BitLocker 回復キーを求める
   - キーは https://account.microsoft.com/devices/recoverykey
     （スマホ/別の PC で）。Secure Boot の変更後には普通のことです。

4) ディスク暗号化（TPM 付き LUKS）がパスフレーズを求める
   - 通常の LUKS パスフレーズを入力。その後 TPM を再バインド:
       sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto <デバイス>

5) 何も起動しない（USB メモリでの救出）
   - CachyOS ライブ USB で起動（先に BIOS で Secure Boot を無効に）
   - ルートパーティションをマウント（例: Btrfs）:
       sudo mount -o subvol=@ /dev/<ルート> /mnt
       sudo mount /dev/<EFI-パーティション> /mnt/boot      （または /mnt/boot/efi）
       sudo arch-chroot /mnt
       ${INSTALL_PATH} rescue
   - または EAC カーネルを削除:   ${INSTALL_PATH} remove

6) Fortnite が「システムがサポートされていません」と表示する
   - たいていは違うブートエントリ。"sudo ${INSTALL_PATH} boot" で起動し、
     "sudo eac-status" を実行 – すべて [ OK ] である必要があります。
   - "2 signatures"/"Database Key" の警告: sbctl が EAC ファイルに再署名しました。
       sudo pacman -Syu && sudo eac-setup
=====================================================================
EOF
  chmod 600 "$NOTES_FILE"
  ok "緊急メモ: $NOTES_FILE"
  if [[ -n "$esp" ]]; then
    cp "$NOTES_FILE" "$esp/FORTNITE-EAC-EMERGENCY.txt" 2>/dev/null \
      && info "EFI パーティションにもコピー（ライブ USB/Windows からも読める）: $esp/FORTNITE-EAC-EMERGENCY.txt"
  fi
  warn "ヒント: $NOTES_FILE をスマホで撮影しておきましょう – 緊急時には Linux の画面が使えません。"
}

rescue_hint() {
  echo
  printf '%s>>> 緊急時:%s  sudo %s rescue   |  メモ: %s  |  ログ: %s\n' \
    "$C_YEL" "$C_RST" "$INSTALL_PATH" "$NOTES_FILE" "$LOG"
}

self_install() {
  (( DRY_RUN )) && return 0
  local src; src="$(readlink -f "$0")"
  if [[ "$src" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$src" "$INSTALL_PATH" && info "スクリプトを $INSTALL_PATH にインストールしました（どこからでも 'sudo ${SELF_NAME}' で実行可能）。"
  fi
}

# -----------------------------------------------------------------------------
# 3) セットアップ
# -----------------------------------------------------------------------------
cmd_setup() {
  title "セットアップ（フェーズ 1）"
  fix_iommu; [[ $? -eq 2 ]] && { info "再起動後にもう一度実行してください: sudo ${SELF_NAME} setup"; exit 0; }
  cmd_check || { ask "確認で問題が見つかりました。それでも続行しますか？" n || exit 1; }

  cmd_backup
  self_install
  write_notes

  # sbctl の鍵がまだない場合は Setup Mode が必要
  if ! sbctl_has_keys && ! setup_mode_on; then
    title "Setup Mode が必要です"
    cat <<EOF
ファームウェアは "Setup Mode" ではなく、自分の鍵もまだありません。
CachyOS は独自の Secure Boot 鍵 + "CachyOS EAC CA" 証明書を登録する必要があります。
そのためには Setup Mode が必要です。手順:

  1. これから PC が BIOS/UEFI で再起動します。
  2. "Secure Boot"（多くは Boot/Security/Advanced の下）で:
       - Secure Boot: 無効のまま、または無効にする
       - "Key Management" -> "Clear/Delete all Secure Boot keys"
         または "Reset to Setup Mode"
         （"Restore Factory Keys" ではない – それは逆の操作）
  3. 保存して CachyOS を起動し、もう一度:  sudo ${SELF_NAME} setup

ご安心を: Microsoft の鍵はその後また登録されます
（Windows やグラフィックカードのファームウェアなどは引き続き動作します）。
EOF
    if ask "今すぐ BIOS/UEFI で再起動しますか？" y; then
      run systemctl reboot --firmware-setup
    fi
    exit 0
  fi
  setup_mode_on && ok "ファームウェアは Setup Mode です。"
  sbctl_has_keys && ok "既存の sbctl の鍵を再利用します。"

  title "システムを更新中"
  info "eac-setup には cachyos-settings >= 1.4.4 が必要 – そのため先にフルアップデートを行います。"
  run_or_ask pacman -Syu

  if ! command -v eac-setup >/dev/null 2>&1; then
    fail "'eac-setup' が見つかりません – cachyos-settings が古すぎますか？"
    run_or_ask pacman -S --needed cachyos-settings
    command -v eac-setup >/dev/null 2>&1 || { fail "eac-setup がまだありません。中止します。"; rescue_hint; exit 1; }
  fi
  capture pacman -Q cachyos-settings

  # ASUS/Gigabyte: CachyOS Wiki によると '--firmware-builtin' なしで鍵を登録
  # （でないと重複エントリ / "Secure Boot Violation"）。その後 eac-setup が
  # 既存の sbctl の鍵を検出して残りを行う。
  local vendor; vendor="$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)"
  if setup_mode_on && ! sbctl_has_keys && [[ "${vendor,,}" == *asus* || "${vendor,,}" == *gigabyte* ]]; then
    title "鍵の登録（ASUS/Gigabyte 向けの手順）"
    cat <<EOF
マザーボード: ${vendor}
CachyOS Wiki によると、ASUS と Gigabyte のボードでは次のコマンドで鍵を登録します
  sbctl enroll-keys --microsoft --custom
つまり '--firmware-builtin' なし。スクリプトはこれから:
  1. sbctl + cachyos-eac-signing-key をインストール（sbctl 用の EAC 証明書）
  2. sbctl create-keys          （自分の鍵を作成）
  3. sbctl enroll-keys --microsoft --custom
     （自分の鍵 + Microsoft + CachyOS EAC CA をファームウェアへ）
その後 eac-setup が既存の鍵で続行します。
EOF
    ask "今この方法で鍵を登録しますか？" y || exit 0
    run_or_ask pacman -S --needed sbctl cachyos-eac-signing-key
    run_or_ask sbctl create-keys
    run_or_ask sbctl enroll-keys --microsoft --custom
    run sbctl status
    run sbctl list-enrolled-keys
    if (( ! DRY_RUN )); then
      if sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
        ok "CachyOS EAC CA を登録しました。"
      else
        fail "一覧に CachyOS EAC CA がありません。上の出力とログを確認し、続行しないでください。"
        rescue_hint; exit 1
      fi
      if setup_mode_on; then
        # Gigabyte（AMI）は新しい鍵を再起動後にしか適用しない。
        # そうでないと eac-setup が再登録しようとし、ロックされた EFI 変数で失敗する。
        # 再起動後、eac-setup は証明書がすでにあることを確認し、登録をスキップする。
        title "再起動が必要です"
        info "鍵は登録されましたが、ファームウェアは再起動後にしか適用しません"
        info "（まだ 'Setup Mode' と報告しています）。その後 eac-setup で自動的に続行します。"
        info "Secure Boot は無効のまま – 今 BIOS で行うことはありません。"
        autostart_on
        ask "今すぐ再起動しますか？" y && run systemctl reboot
        exit 0
      fi
    fi
  fi

  # 保護: 鍵と証明書はあるのに、ファームウェアが Setup Mode のまま。
  if (( ! DRY_RUN )) && setup_mode_on && sbctl_has_keys \
     && sbctl list-enrolled-keys 2>/dev/null | grep -q 'CachyOS EAC CA'; then
    fail "鍵は登録済みですが、再起動後もファームウェアが 'Setup Mode' と報告しています。"
    fail "このままでは eac-setup が再登録しようとして失敗します。ここで停止します。"
    info "BIOS の Boot -> Secure Boot（特に 'System Mode' / 'Secure Boot Mode'）を撮影してください。"
    rescue_hint; exit 1
  fi

  title "CachyOS 公式 eac-setup"
  cat <<EOF
CachyOS Wiki によると、eac-setup は:
  - "CachyOS EAC CA" を Secure Boot データベースに登録（自分の鍵はそのまま）
  - linux-cachyos-eac（署名済みカーネル）+ systemd-boot-cachyos-signed をインストール
  - 通常のカーネルに自分の鍵で署名
  - 専用のブートエントリ "CachyOS (EAC)" を作成
通常のブートエントリは残ります。
EOF
  ask "今 eac-setup を実行しますか？" y || exit 0
  run_or_ask eac-setup

  # EAC カーネル用の追加モジュール（そこでは DKMS が動かない）
  title "EAC カーネル用ドライバーモジュール"
  local pk=()
  if lspci 2>/dev/null | grep -qi nvidia; then
    if pacman -Qq 2>/dev/null | grep -q 'nvidia-580xx'; then pk+=(linux-cachyos-eac-nvidia-580xx)
    else pk+=(linux-cachyos-eac-nvidia-open); fi
  fi
  pacman -Qq 2>/dev/null | grep -qx 'zfs-dkms\|linux-cachyos-zfs' && pk+=(linux-cachyos-eac-zfs)
  pacman -Qq 2>/dev/null | grep -q 'r8125' && pk+=(linux-cachyos-eac-r8125)
  if (( ${#pk[@]} )); then
    info "必要なもの: ${pk[*]}"
    info "（NVIDIA: -open = Turing/RTX 20 以降、-580xx = Maxwell/Pascal/Volta、例: GTX 900/1000）"
    if ask "これらのパッケージをインストールしますか？" y; then run_or_ask pacman -S --needed "${pk[@]}"; fi
  else
    ok "追加モジュールは不要です。"
  fi
  if pkg_installed linux-cachyos-eac-headers; then
    warn "linux-cachyos-eac-headers がインストールされています – Wiki によるとインストールしてはいけません（DKMS がビルドを試みるため）。"
    ask "linux-cachyos-eac-headers を削除しますか？" y && run_or_ask pacman -R linux-cachyos-eac-headers
  fi

  title "検証"
  command -v sbctl >/dev/null && { run sbctl list-enrolled-keys; run sbctl verify; }
  if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
    local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
    if [[ "$count" == "1" ]]; then
      ok "CachyOS EAC CA は Secure Boot データベースにちょうど 1 回登録されています。"
    elif [[ "$count" == "0" ]]; then
      fail "CachyOS EAC CA がありません。Secure Boot を有効にしないでください。ログを確認し、必要なら 'sudo eac-setup' を再実行。"
      rescue_hint; exit 1
    else
      fail "CachyOS EAC CA がデータベースに ${count} 回あります（Gigabyte/ASUS の既知の問題）。"
      fail "Secure Boot を有効にしないでください。ログを共有してください。"
      rescue_hint; exit 1
    fi
  fi

  title "次のステップ"
  if secure_boot_on; then
    ok "Secure Boot はすでに有効です。"
    if ask "今、EAC カーネルで一度だけ起動しますか？" y; then cmd_boot; fi
  else
    cat <<EOF
次に BIOS/UEFI で Secure Boot を有効にしてください:
  1. PC が BIOS/UEFI で再起動します
  2. Secure Boot -> 有効  （"Custom/User" モードで問題なし）
  3. 保存。通常の CachyOS が起動します。
  4. その後:  sudo ${SELF_NAME}      （ウィザードが続行）

その後何も起動しない場合 -> 緊急メモの項目 2（Secure Boot を再び無効に）。
EOF
    autostart_on
    ask "今すぐ BIOS/UEFI で再起動しますか？" y && run systemctl reboot --firmware-setup
  fi
}

# -----------------------------------------------------------------------------
# 4) 起動（EAC カーネルで）
# -----------------------------------------------------------------------------
cmd_boot() {
  title "EAC カーネルで起動"
  secure_boot_on || { fail "Secure Boot が無効です。先に BIOS で有効にしてください。"; return 1; }
  info "重要: Limine/GRUB のメニューから EAC カーネルを選ばないでください – チェックに失敗します。"
  info "再起動後: ターミナルを開いて ->  sudo ${SELF_NAME} status"
  ask "今すぐ再起動しますか（eac-setup boot）？" y || return 0
  autostart_on
  run_or_ask eac-setup boot
}

# -----------------------------------------------------------------------------
# 5) 状態
# -----------------------------------------------------------------------------
cmd_status() {
  title "EAC の状態"
  info "カーネル: $(uname -r)"
  info "Secure Boot: $(secure_boot_on && echo 有効 || echo 無効)   Lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null)"
  if running_eac_kernel; then ok "実行中のカーネルは EAC カーネルです。"; else warn "EAC カーネルではありません（eac-status はエラーを表示します）。"; fi
  if command -v eac-status >/dev/null; then
    run eac-status
    if (( ! DRY_RUN )) && tail -n 40 "$LOG" | grep -q 'All checks passed'; then
      ok "すべてのチェックに合格 – Fortnite は起動するはずです。"
      return 0
    fi
    warn "合格していないチェックがあります。上の出力と緊急メモの項目 6 を参照してください。"
    return 1
  else
    fail "eac-status が見つかりません（cachyos-settings >= 1.4.2 が必要）。"
    return 1
  fi
}

# -----------------------------------------------------------------------------
# 6) ランチャー
# -----------------------------------------------------------------------------
cmd_launcher() {
  title "Epic Games Launcher（Linux Preview）"
  local u; u="$(real_user)"
  [[ -z "$u" || "$u" == root ]] && { fail "一般ユーザーとして sudo で実行してください（root で直接実行しない）。"; return 1; }
  cat <<EOF
Epic が公式に提供しているのは .deb（Ubuntu/Debian）だけです。CachyOS 向けには
コミュニティが管理する非公式パッケージが 2 つあります:
  1) AUR: epic-games-launcher-bin   （Epic 公式の AppImage を使用）
  2) Flatpak: com.epicgames.launcher（Flathub）
その後: ランチャーを開き、サインインして Fortnite をインストール – EAC v2 は
自動でインストールされます。現在 Linux では大会への参加はできません。
EOF
  local choice
  read -r -p "選択 [1=AUR（既定）、2=Flatpak、0=スキップ]: " choice </dev/tty
  _log_file QUESTION "ランチャーの選択: ${choice:-1}"
  case "${choice:-1}" in
    1)
      if command -v paru >/dev/null; then run_or_ask sudo -u "$u" paru -S --needed epic-games-launcher-bin
      elif command -v yay >/dev/null; then run_or_ask sudo -u "$u" yay -S --needed epic-games-launcher-bin
      else fail "paru も yay も見つかりません。先にどちらかをインストール:  sudo pacman -S paru"; return 1; fi ;;
    2)
      run_or_ask pacman -S --needed flatpak
      run_or_ask sudo -u "$u" flatpak install --user -y flathub com.epicgames.launcher ;;
    *) info "スキップしました。" ;;
  esac
}

# -----------------------------------------------------------------------------
# 救出
# -----------------------------------------------------------------------------
cmd_rescue() {
  title "救出モード"
  autostart_off
  local src="$BACKUP_ROOT/original"
  [[ -e "$src" ]] || src="$BACKUP_ROOT/neueste"
  if [[ ! -e "$src" ]]; then
    fail "$BACKUP_ROOT にバックアップが見つかりません。"
    info "手動での対処: $NOTES_FILE （または BIOS で Secure Boot を無効に）"
    return 1
  fi
  src="$(readlink -f "$src")"
  info "使用するバックアップ: $src"
  info "これから行うこと（各ステップで確認します）:"
  info "  a) 一度きりの 'BootNext' を削除"
  info "  b) 元の起動順序を復元"
  info "  c) ブートローダー設定を復元（systemd-boot loader.conf / limine.conf）"
  info "  d) 任意: EAC カーネルをアンインストール"
  info "Secure Boot の鍵には触れません（安全に行えるのは BIOS だけです）。"

  if efibootmgr 2>/dev/null | grep -q '^BootNext'; then
    ask "a) BootNext を削除しますか？" y && run efibootmgr -N
  fi

  local order; order="$(cat "$src/bootorder.txt" 2>/dev/null)"
  if [[ -n "$order" ]]; then
    # まだ存在するエントリだけを残す
    local valid=() e
    IFS=',' read -ra parts <<< "$order"
    for e in "${parts[@]}"; do efibootmgr 2>/dev/null | grep -q "^Boot${e}" && valid+=("$e"); done
    if (( ${#valid[@]} )); then
      local neworder; neworder="$(IFS=,; echo "${valid[*]}")"
      info "現在: $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')   ->   元: $neworder"
      ask "b) 元の起動順序に戻しますか？" y && run efibootmgr -o "$neworder"
    fi
  fi

  local esp; esp="$(esp_path)"
  if [[ -d "$src/esp-loader" && -n "$esp" ]]; then
    if ask "c) systemd-boot の loader.conf をバックアップから復元しますか（既定エントリ/タイムアウト）？" y; then
      run cp -a "$esp/loader/loader.conf" "$esp/loader/loader.conf.before-rescue-${STAMP}"
      run cp -a "$src/esp-loader/loader.conf" "$esp/loader/loader.conf"
      ok "loader.conf を復元しました（タイムアウト/既定は以前のまま）。EAC エントリはメニューで選択可能なままです。"
    fi
  fi
  if [[ -f "$src/limine.conf" ]]; then
    for dst in "$esp/limine.conf" "$esp/EFI/limine/limine.conf"; do
      [[ -f "$dst" ]] && ask "c) $dst をバックアップから復元しますか？" n && {
        run cp -a "$dst" "${dst}.before-rescue-${STAMP}"; run cp -a "$src/limine.conf" "$dst"; }
    done
  fi

  if pkg_installed linux-cachyos-eac && ask "d) EAC カーネルを完全に削除しますか？" n; then
    cmd_remove
  fi
  ok "救出の手順が完了しました。再起動後、通常の CachyOS が起動するはずです。"
  info "'Secure Boot Violation' が出る場合: BIOS で Secure Boot を無効に – $NOTES_FILE を参照"
}

# -----------------------------------------------------------------------------
# 削除
# -----------------------------------------------------------------------------
cmd_remove() {
  title "EAC カーネルを削除"
  autostart_off
  if running_eac_kernel; then
    fail "現在 EAC カーネルで動作中です。先に通常どおり起動してから削除してください。"
    return 1
  fi
  local pk=()
  mapfile -t pk < <(pacman -Qq 2>/dev/null | grep '^linux-cachyos-eac')
  if (( ! ${#pk[@]} )); then ok "EAC カーネルのパッケージはインストールされていません。"; return 0; fi
  info "削除されるもの: ${pk[*]}"
  info "残るもの: systemd-boot-cachyos-signed、Secure Boot の鍵、CachyOS EAC CA"
  info "（すべて無害。署名済みブートローダーを削除すると Secure Boot 有効時に起動できなくなる恐れがあります）。"
  ask "続行しますか？" n || return 0
  cmd_backup
  run_or_ask pacman -Rns "${pk[@]}"
  command -v sbctl >/dev/null && run sbctl verify
  local esp; esp="$(esp_path)"
  if [[ -n "$esp" ]]; then
    local stale; stale="$(grep -l 'cachyos-eac' "$esp"/loader/entries/*.conf 2>/dev/null)"
    [[ -n "$stale" ]] && warn "残っているブートエントリ: $stale （削除して構いません）"
  fi
  efibootmgr | grep -i 'CachyOS EAC' && warn "ファームウェアのエントリ 'CachyOS EAC' がまだあります。削除: sudo efibootmgr -b <番号> -B"
  ok "EAC カーネルを削除しました。"
}

# -----------------------------------------------------------------------------
# ウィザード
# -----------------------------------------------------------------------------
cmd_wizard() {
  title "CachyOS で Fortnite ウィザード"
  if ! pkg_installed linux-cachyos-eac; then
    info "段階: まだセットアップされていません。"
    cmd_setup
  elif ! secure_boot_on; then
    info "段階: EAC はインストール済みですが、Secure Boot が無効です。"
    if (( ! DRY_RUN )) && command -v sbctl >/dev/null; then
      local count; count="$(sbctl list-enrolled-keys 2>/dev/null | grep -c 'CachyOS EAC CA')"
      if [[ "$count" != "1" ]]; then
        fail "CachyOS EAC CA が Secure Boot データベースに ${count} 回あります（ちょうど 1 回であるべき）。"
        fail "Secure Boot を有効にしないでください。ログを共有してください: $LOG"
        rescue_hint; return 1
      fi
      ok "CachyOS EAC CA はデータベースにちょうど 1 回あります – Secure Boot を有効にできます。"
    fi
    info "-> BIOS/UEFI で: Boot -> Secure Boot -> Secure Boot: Enabled -> F10 で保存。"
    autostart_on
    ask "今すぐ BIOS/UEFI で再起動しますか？" y && run systemctl reboot --firmware-setup
  elif ! running_eac_kernel; then
    info "段階: すべてセットアップ済み、通常のカーネルで動作中です。"
    cmd_boot
  else
    info "段階: EAC カーネルで動作中です。"
    if cmd_status; then
      if ! pkg_installed epic-games-launcher-bin && ! flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        ask "今 Epic Games Launcher をインストールしますか？" y && cmd_launcher
      fi
      if pkg_installed epic-games-launcher-bin || flatpak info com.epicgames.launcher >/dev/null 2>&1; then
        autostart_off
        ok "セットアップ完了。ランチャーを開き、サインインして Fortnite をインストール – 楽しんでください！"
        info "次回: 通常の CachyOS で 'sudo ${SELF_NAME}' を実行 -> EAC カーネルで起動します。"
      fi
      info "プレイ後は再起動するだけ -> 通常の CachyOS に戻ります。"
    fi
  fi
  rescue_hint
}

show_help() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

使い方:  sudo $0 [コマンド] [--dry-run]
  （なし）    ウィザード – 段階を自動判定
  check       確認のみ、何も変更しない
  backup      バックアップのみ作成
  setup       フルセットアップ（フェーズ 1）
  boot        EAC カーネルで一度だけ起動
  status      EAC カーネルで eac-status
  launcher    Epic Games Launcher をインストール
  rescue      バックアップから起動設定を復元
  remove      EAC カーネルをアンインストール
  notes       緊急メモを（再）作成
  help        このヘルプ
EOF
}

# -----------------------------------------------------------------------------
# メイン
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
(( DRY_RUN )) && warn "ドライラン: 何も変更しません。"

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
  *) fail "不明なコマンド: $COMMAND"; show_help; exit 1 ;;
esac
rc=$?
info "完了（終了コード $rc）。ログ: $LOG"
exit $rc
