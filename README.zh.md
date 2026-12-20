# cachyos-fortnite-eac

[English](README.md) · [Deutsch](README.md#deutsch) · [Español](README.es.md) · [Français](README.fr.md) · [日本語](README.ja.md) · **中文**

一个 Bash 脚本，用于让 **CachyOS** 做好运行 **Linux 版 Fortnite** 的准备：Secure Boot、TPM、IOMMU 以及已签名的 EAC 内核。它还会记录日志、创建备份，并提供救援模式。

> **非官方。** 本项目与 Epic Games 和 CachyOS 均无关联。它调用 CachyOS 官方工具（`eac-setup`、`eac-status`），并在此基础上增加检查、备份和应急帮助。使用风险自负。

## 语言

| 语言 | 文件 |
|---|---|
| Deutsch | `fortnite-eac.sh` |
| English | `fortnite-eac.en.sh` |
| Español | `fortnite-eac.es.sh` |
| Français | `fortnite-eac.fr.sh` |
| 日本語 | `fortnite-eac.ja.sh` |
| 中文（简体） | `fortnite-eac.zh.sh` |

所有版本的逻辑、日志目录和备份目录都相同。

## 背景

自 2026 年 12 月起，Fortnite 通过 Proton 和新版 Epic Games Launcher 以**测试版**形式在 Linux 上运行。**Easy Anti-Cheat Linux v2** 只有在能够验证系统安全启动时才会让游戏运行：

- 使用 Epic 信任的密钥开启 Secure Boot
- 带度量启动（measured boot）的 TPM 2.0
- IOMMU 开启（不使用直通模式）
- 内核处于 lockdown 模式，只加载已签名的模块
- kexec 关闭，BPF LSM 启用

为此，CachyOS 提供了一个带独立启动项的已签名内核（`linux-cachyos-eac`）。**你平常的系统保持不变。** 只有在玩游戏时才启动 EAC 内核。

目前在 Linux 上无法参加锦标赛。Steam Deck 和 Steam Machine 不受支持。

## 系统要求

- 最新的 **CachyOS**（`cachyos-settings` ≥ 1.4.4）
- UEFI（不支持传统模式/CSM），**TPM 2.0**
- Limine、systemd-boot 或 rEFInd（GRUB 仅为实验性支持）
- NVIDIA GTX 900 或更新的显卡，或 AMD、Intel 显卡
- 重启后自动继续需要 KDE/Konsole

如果安装了 Windows，请准备好 **BitLocker 恢复密钥**；如果磁盘通过 TPM 解锁，请准备好 **LUKS 密码**。

## 快速开始

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

sudo bash fortnite-eac.zh.sh check     # 仅检查，不做任何修改
sudo bash fortnite-eac.zh.sh           # 向导，引导你完成全部步骤
```

首次运行后，脚本会安装为 `/usr/local/sbin/fortnite-eac`，之后在任意位置都可以用 `sudo fortnite-eac` 运行。

## 流程

1. **BIOS**（你）：开启 TPM，开启 VT-d/IOMMU，关闭 CSM，进入 Setup Mode
2. **IOMMU 修复**（脚本，仅 Intel，必要时）：添加 `intel_iommu=on`
3. **检查 + 备份**（脚本）
4. **登记密钥**（脚本）：你的密钥 + 微软密钥 + CachyOS EAC CA。华硕/技嘉：不使用 `--firmware-builtin`，之后重启
5. **eac-setup**（脚本）：EAC 内核、已签名的 systemd-boot、启动项、NVIDIA 模块
6. **开启 Secure Boot**（你，在 BIOS 中）
7. **启动到 EAC 内核**（脚本：`eac-setup boot`）
8. **eac-status**（脚本）：所有检查都必须通过
9. **Epic Games Launcher**（脚本负责安装，你负责登录）

**玩游戏时：** 在普通 CachyOS 中运行 `sudo fortnite-eac`，它会启动到 EAC 内核。玩完后**重启**即可回到平常的系统。不要自己在 Limine、GRUB 或 rEFInd 菜单中选择 EAC 内核，否则检查会失败。

## 命令

| 命令 | 作用 |
|---|---|
| *（无）* | 向导，自动识别阶段 |
| `check` | 检查要求（不做修改） |
| `backup` | 创建备份 |
| `setup` | 完整配置 |
| `boot` | 一次性启动到 EAC 内核 |
| `status` | 在 EAC 内核中运行 `eac-status` |
| `launcher` | 安装 Epic Games Launcher |
| `rescue` | 从备份恢复启动配置 |
| `remove` | 卸载 EAC 内核 |
| `notes` | 重新生成应急说明 |

在任意命令后加上 `--dry-run`，只显示将会发生什么。

## 日志、备份、应急说明

- 日志：`/var/log/fortnite-eac/fortnite-eac-<日期>.log`
- 备份：`/var/backups/fortnite-eac/<日期>/`；第一次备份保留为 `/var/backups/fortnite-eac/original`
- 应急说明：`/root/FORTNITE-EAC-EMERGENCY.txt`，EFI 分区上也有一份副本

## 紧急情况

- **启动项不对：** systemd-boot：开机时按住**空格键**。Limine/rEFInd/GRUB：直接重启即可。
- **"Secure Boot Violation" / 无法启动：** 在 BIOS 中**关闭 Secure Boot**，然后运行 `sudo fortnite-eac rescue`。
- **要求输入 BitLocker 密钥：** https://account.microsoft.com/devices/recoverykey
- **什么都无法启动：** CachyOS Live U 盘 → 挂载 → `arch-chroot` → `fortnite-eac rescue`

## 参考资料

- CachyOS Wiki – Easy Anti-Cheat (Linux v2)：https://wiki.cachyos.org/configuration/easy_anti_cheat/
- CachyOS Wiki – Secure Boot Setup：https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2：https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## 许可证

[MIT](LICENSE) – 只要保留许可声明，任何人都可以使用、修改和分发本脚本（包括商业用途）。

## 免责声明

本脚本会修改 Secure Boot 密钥和启动配置。它会创建备份，并在执行有风险的步骤前询问确认，但**不提供任何保证**。Fortnite 和 Easy Anti-Cheat 是 Epic Games, Inc. 的商标。
