# cachyos-fortnite-eac

[English](README.md) · [Deutsch](README.md#deutsch) · [Español](README.es.md) · **Français** · [日本語](README.ja.md) · [中文](README.zh.md)

Un script Bash qui prépare **CachyOS** pour **Fortnite sous Linux** : Secure Boot, TPM, IOMMU et le noyau EAC signé. Il tient aussi un journal, fait des sauvegardes et propose un mode secours.

> **Non officiel.** Ce projet n'est affilié ni à Epic Games ni à CachyOS. Il utilise les outils officiels de CachyOS (`eac-setup`, `eac-status`) et y ajoute des vérifications, des sauvegardes et une aide d'urgence. Utilisation à vos risques.

## Langues

| Langue | Fichier |
|---|---|
| Deutsch | `fortnite-eac.sh` |
| English | `fortnite-eac.en.sh` |
| Español | `fortnite-eac.es.sh` |
| Français | `fortnite-eac.fr.sh` |
| 日本語 | `fortnite-eac.ja.sh` |
| 中文（简体） | `fortnite-eac.zh.sh` |

Toutes les versions partagent la même logique, le même dossier de journaux et le même dossier de sauvegardes.

## Contexte

Depuis décembre 2026, Fortnite fonctionne sous Linux en **bêta** via Proton et le nouvel Epic Games Launcher. **Easy Anti-Cheat Linux v2** ne lance le jeu que si le démarrage est vérifiablement sûr :

- Secure Boot avec une clé à laquelle Epic fait confiance
- TPM 2.0 avec démarrage mesuré (measured boot)
- IOMMU active (sans passthrough)
- Noyau en mode lockdown qui ne charge que des modules signés
- kexec désactivé, BPF LSM actif

Pour cela, CachyOS fournit un noyau signé (`linux-cachyos-eac`) avec sa propre entrée de démarrage. **Votre système normal reste intact.** Vous ne démarrez le noyau EAC que pour jouer.

Les tournois sont actuellement bloqués sous Linux. Steam Deck et Steam Machine ne sont pas pris en charge.

## Prérequis

- **CachyOS** à jour (`cachyos-settings` ≥ 1.4.4)
- UEFI (pas de legacy/CSM), **TPM 2.0**
- Limine, systemd-boot ou rEFInd (GRUB seulement expérimental)
- NVIDIA GTX 900 ou plus récente, graphismes AMD ou Intel
- La reprise automatique après un redémarrage nécessite KDE/Konsole

Gardez à portée votre **clé de récupération BitLocker** si Windows est installé, et votre **phrase de passe LUKS** si le disque se déverrouille par TPM.

## Démarrage rapide

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

sudo bash fortnite-eac.fr.sh check     # vérifier seulement, ne change rien
sudo bash fortnite-eac.fr.sh           # assistant, vous guide pas à pas
```

Après la première exécution, le script s'installe comme `/usr/local/sbin/fortnite-eac`, donc `sudo fortnite-eac` fonctionne partout.

## Étapes

1. **BIOS** (vous) : TPM activé, VT-d/IOMMU activé, CSM désactivé, Setup Mode
2. **Correction IOMMU** (script, Intel uniquement, si nécessaire) : ajoute `intel_iommu=on`
3. **Vérification + sauvegarde** (script)
4. **Inscription des clés** (script) : vos clés + Microsoft + CachyOS EAC CA. ASUS/Gigabyte : sans `--firmware-builtin`, suivi d'un redémarrage
5. **eac-setup** (script) : noyau EAC, systemd-boot signé, entrée de démarrage, module NVIDIA
6. **Activer Secure Boot** (vous, dans le BIOS)
7. **Démarrer le noyau EAC** (script : `eac-setup boot`)
8. **eac-status** (script) : toutes les vérifications doivent passer
9. **Epic Games Launcher** (le script l'installe, vous vous connectez)

**Pour jouer :** dans CachyOS normal, lancez `sudo fortnite-eac`, qui démarre sur le noyau EAC. Jouez, puis **redémarrez** pour revenir à votre système normal. Ne choisissez pas vous-même le noyau EAC dans le menu Limine, GRUB ou rEFInd, sinon les vérifications échouent.

## Commandes

| Commande | Rôle |
|---|---|
| *(aucune)* | Assistant, détecte l'étape |
| `check` | Vérifier les prérequis (aucune modification) |
| `backup` | Créer une sauvegarde |
| `setup` | Configuration complète |
| `boot` | Démarrer une fois sur le noyau EAC |
| `status` | `eac-status` dans le noyau EAC |
| `launcher` | Installer Epic Games Launcher |
| `rescue` | Restaurer la configuration de démarrage depuis la sauvegarde |
| `remove` | Désinstaller le noyau EAC |
| `notes` | Réécrire les notes d'urgence |

Ajoutez `--dry-run` à n'importe quelle commande pour voir seulement ce qui se passerait.

## Journal, sauvegardes, notes d'urgence

- Journal : `/var/log/fortnite-eac/fortnite-eac-<date>.log`
- Sauvegardes : `/var/backups/fortnite-eac/<date>/` ; la première est conservée sous `/var/backups/fortnite-eac/original`
- Notes d'urgence : `/root/FORTNITE-EAC-EMERGENCY.txt`, avec une copie sur la partition EFI

## Urgence

- **Mauvaise entrée de démarrage :** systemd-boot : maintenez **Espace** au démarrage. Limine/rEFInd/GRUB : redémarrez simplement.
- **« Secure Boot Violation » / ne démarre pas :** **désactivez Secure Boot** dans le BIOS, puis lancez `sudo fortnite-eac rescue`.
- **Clé BitLocker demandée :** https://account.microsoft.com/devices/recoverykey
- **Plus rien ne démarre :** clé USB live CachyOS → monter → `arch-chroot` → `fortnite-eac rescue`

## Sources

- Wiki CachyOS – Easy Anti-Cheat (Linux v2) : https://wiki.cachyos.org/configuration/easy_anti_cheat/
- Wiki CachyOS – Secure Boot Setup : https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2 : https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## Licence

[MIT](LICENSE) – chacun peut utiliser, modifier et partager ce script, y compris à des fins commerciales, à condition de conserver la mention de licence.

## Avertissement

Ce script modifie les clés Secure Boot et la configuration de démarrage. Il fait des sauvegardes et demande confirmation avant les étapes risquées, mais **sans aucune garantie**. Fortnite et Easy Anti-Cheat sont des marques d'Epic Games, Inc.
