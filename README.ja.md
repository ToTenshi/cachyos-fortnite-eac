# cachyos-fortnite-eac

[English](README.md) · [Deutsch](README.md#deutsch) · [Español](README.es.md) · [Français](README.fr.md) · **日本語** · [中文](README.zh.md)

**CachyOS** を **Linux 版 Fortnite** 向けに準備する Bash スクリプトです。Secure Boot、TPM、IOMMU、署名済み EAC カーネルを扱います。ログの記録、バックアップ、救出モードも備えています。

> **非公式。** このプロジェクトは Epic Games とも CachyOS とも関係ありません。CachyOS 公式ツール（`eac-setup`、`eac-status`）を呼び出し、確認・バックアップ・緊急時のサポートを追加しています。自己責任でご利用ください。

## 言語

| 言語 | ファイル |
|---|---|
| Deutsch | `fortnite-eac.sh` |
| English | `fortnite-eac.en.sh` |
| Español | `fortnite-eac.es.sh` |
| Français | `fortnite-eac.fr.sh` |
| 日本語 | `fortnite-eac.ja.sh` |
| 中文（简体） | `fortnite-eac.zh.sh` |

すべての版で処理内容、ログフォルダー、バックアップフォルダーは共通です。

## 背景

2026 年 12 月から、Fortnite は Proton と新しい Epic Games Launcher を通じて Linux で**ベータ版**として動作します。**Easy Anti-Cheat Linux v2** は、起動が安全であると検証できる場合にのみゲームを起動させます:

- Epic が信頼する鍵による Secure Boot
- Measured Boot に対応した TPM 2.0
- IOMMU 有効（パススルーなし）
- 署名済みモジュールのみを読み込む lockdown モードのカーネル
- kexec 無効、BPF LSM 有効

そのため CachyOS は専用のブートエントリを持つ署名済みカーネル（`linux-cachyos-eac`）を提供しています。**通常のシステムはそのままです。** EAC カーネルで起動するのはプレイするときだけです。

現在 Linux では大会に参加できません。Steam Deck と Steam Machine は非対応です。

## 動作要件

- 最新の **CachyOS**（`cachyos-settings` ≥ 1.4.4）
- UEFI（レガシー/CSM 不可）、**TPM 2.0**
- Limine、systemd-boot、rEFInd（GRUB は実験的な対応のみ）
- NVIDIA GTX 900 以降、AMD または Intel のグラフィックス
- 再起動後の自動続行には KDE/Konsole が必要

Windows がインストールされている場合は **BitLocker 回復キー**を、ディスクを TPM で解除している場合は **LUKS パスフレーズ**を用意してください。

## クイックスタート

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

sudo bash fortnite-eac.ja.sh check     # 確認のみ、何も変更しない
sudo bash fortnite-eac.ja.sh           # ウィザードがすべて案内
```

初回実行後、スクリプトは `/usr/local/sbin/fortnite-eac` としてインストールされるので、どこからでも `sudo fortnite-eac` で実行できます。

## 流れ

1. **BIOS**（あなた）: TPM 有効、VT-d/IOMMU 有効、CSM 無効、Setup Mode
2. **IOMMU の修正**（スクリプト、Intel のみ、必要な場合）: `intel_iommu=on` を追加
3. **確認 + バックアップ**（スクリプト）
4. **鍵の登録**（スクリプト）: 自分の鍵 + Microsoft + CachyOS EAC CA。ASUS/Gigabyte: `--firmware-builtin` なしで登録し、その後再起動
5. **eac-setup**（スクリプト）: EAC カーネル、署名済み systemd-boot、ブートエントリ、NVIDIA モジュール
6. **Secure Boot を有効化**（あなた、BIOS で）
7. **EAC カーネルで起動**（スクリプト: `eac-setup boot`）
8. **eac-status**（スクリプト）: すべてのチェックに合格する必要あり
9. **Epic Games Launcher**（スクリプトがインストールし、あなたがサインイン）

**プレイするには:** 通常の CachyOS で `sudo fortnite-eac` を実行すると、EAC カーネルで起動します。プレイ後は**再起動**すれば通常のシステムに戻ります。Limine、GRUB、rEFInd のメニューから自分で EAC カーネルを選ばないでください。チェックに失敗します。

## コマンド

| コマンド | 内容 |
|---|---|
| *（なし）* | ウィザード、段階を自動判定 |
| `check` | 要件を確認（変更なし） |
| `backup` | バックアップを作成 |
| `setup` | フルセットアップ |
| `boot` | EAC カーネルで一度だけ起動 |
| `status` | EAC カーネルで `eac-status` |
| `launcher` | Epic Games Launcher をインストール |
| `rescue` | バックアップから起動設定を復元 |
| `remove` | EAC カーネルをアンインストール |
| `notes` | 緊急メモを再作成 |

どのコマンドにも `--dry-run` を付けると、何が起こるかを表示するだけになります。

## ログ、バックアップ、緊急メモ

- ログ: `/var/log/fortnite-eac/fortnite-eac-<日時>.log`
- バックアップ: `/var/backups/fortnite-eac/<日時>/`。最初のものは `/var/backups/fortnite-eac/original` として保持
- 緊急メモ: `/root/FORTNITE-EAC-EMERGENCY.txt`（EFI パーティションにもコピー）

## 緊急時

- **違うブートエントリで起動:** systemd-boot: 起動時に**スペースキー**を押し続ける。Limine/rEFInd/GRUB: 再起動するだけ。
- **「Secure Boot Violation」/ 起動しない:** BIOS で **Secure Boot を無効**にしてから `sudo fortnite-eac rescue` を実行。
- **BitLocker キーを求められる:** https://account.microsoft.com/devices/recoverykey
- **何も起動しない:** CachyOS ライブ USB → マウント → `arch-chroot` → `fortnite-eac rescue`

## 出典

- CachyOS Wiki – Easy Anti-Cheat (Linux v2): https://wiki.cachyos.org/configuration/easy_anti_cheat/
- CachyOS Wiki – Secure Boot Setup: https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2: https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## ライセンス

[MIT](LICENSE) – ライセンス表記を残す限り、誰でもこのスクリプトを使用・改変・再配布できます（商用利用も可）。

## 免責事項

このスクリプトは Secure Boot の鍵と起動設定を変更します。バックアップを作成し、危険な手順の前には確認しますが、**保証はありません**。Fortnite および Easy Anti-Cheat は Epic Games, Inc. の商標です。
