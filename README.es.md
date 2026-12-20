# cachyos-fortnite-eac

[English](README.md) · [Deutsch](README.md#deutsch) · **Español** · [Français](README.fr.md) · [日本語](README.ja.md) · [中文](README.zh.md)

Un script de Bash que prepara **CachyOS** para **Fortnite en Linux**: Secure Boot, TPM, IOMMU y el kernel EAC firmado. Además guarda un registro, hace copias de seguridad y tiene un modo de rescate.

> **No oficial.** Este proyecto no está afiliado ni a Epic Games ni a CachyOS. Usa las herramientas oficiales de CachyOS (`eac-setup`, `eac-status`) y añade comprobaciones, copias de seguridad y ayuda de emergencia. Úsalo bajo tu propia responsabilidad.

## Idiomas

| Idioma | Archivo |
|---|---|
| Deutsch | `fortnite-eac.sh` |
| English | `fortnite-eac.en.sh` |
| Español | `fortnite-eac.es.sh` |
| Français | `fortnite-eac.fr.sh` |
| 日本語 | `fortnite-eac.ja.sh` |
| 中文（简体） | `fortnite-eac.zh.sh` |

Todas las versiones comparten la misma lógica, la misma carpeta de registros y la misma carpeta de copias.

## Contexto

Desde diciembre de 2026, Fortnite funciona en Linux como **beta** a través de Proton y el nuevo Epic Games Launcher. **Easy Anti-Cheat Linux v2** solo deja arrancar el juego si el arranque es verificablemente seguro:

- Secure Boot con una clave en la que Epic confía
- TPM 2.0 con arranque medido (measured boot)
- IOMMU activa (sin passthrough)
- Kernel en modo lockdown que solo carga módulos firmados
- kexec desactivado, BPF LSM activo

Para ello, CachyOS ofrece un kernel firmado (`linux-cachyos-eac`) con su propia entrada de arranque. **Tu sistema normal no se toca.** Solo arrancas el kernel EAC para jugar.

Los torneos están bloqueados en Linux por ahora. Steam Deck y Steam Machine no son compatibles.

## Requisitos

- **CachyOS** actualizado (`cachyos-settings` ≥ 1.4.4)
- UEFI (sin legacy/CSM), **TPM 2.0**
- Limine, systemd-boot o rEFInd (GRUB solo experimental)
- NVIDIA GTX 900 o posterior, gráficos AMD o Intel
- Para continuar automáticamente tras un reinicio hace falta KDE/Konsole

Ten a mano tu **clave de recuperación de BitLocker** si Windows está instalado, y tu **contraseña de LUKS** si el disco se desbloquea con TPM.

## Inicio rápido

```bash
git clone https://github.com/ToTenshi/cachyos-fortnite-eac.git
cd cachyos-fortnite-eac

sudo bash fortnite-eac.es.sh check     # solo comprobar, no cambia nada
sudo bash fortnite-eac.es.sh           # asistente, te guía por todo
```

Tras la primera ejecución, el script se instala como `/usr/local/sbin/fortnite-eac`, así que `sudo fortnite-eac` funciona desde cualquier sitio.

## Pasos

1. **BIOS** (tú): TPM activado, VT-d/IOMMU activado, CSM desactivado, Setup Mode
2. **Corrección de IOMMU** (script, solo Intel, si hace falta): añade `intel_iommu=on`
3. **Comprobación + copia** (script)
4. **Registrar claves** (script): tus claves + Microsoft + CachyOS EAC CA. ASUS/Gigabyte: sin `--firmware-builtin` y con un reinicio después
5. **eac-setup** (script): kernel EAC, systemd-boot firmado, entrada de arranque, módulo NVIDIA
6. **Activar Secure Boot** (tú, en la BIOS)
7. **Arrancar el kernel EAC** (script: `eac-setup boot`)
8. **eac-status** (script): todas las comprobaciones deben pasar
9. **Epic Games Launcher** (el script lo instala, tú inicias sesión)

**Para jugar:** en CachyOS normal ejecuta `sudo fortnite-eac`, que arranca el kernel EAC. Juega y luego **reinicia** para volver a tu sistema normal. No elijas tú el kernel EAC en el menú de Limine, GRUB o rEFInd, o las comprobaciones fallarán.

## Comandos

| Comando | Función |
|---|---|
| *(ninguno)* | Asistente, detecta la fase |
| `check` | Comprobar requisitos (sin cambios) |
| `backup` | Crear una copia de seguridad |
| `setup` | Configuración completa |
| `boot` | Arrancar una vez en el kernel EAC |
| `status` | `eac-status` en el kernel EAC |
| `launcher` | Instalar Epic Games Launcher |
| `rescue` | Restaurar la configuración de arranque desde la copia |
| `remove` | Desinstalar el kernel EAC |
| `notes` | Reescribir las notas de emergencia |

Añade `--dry-run` a cualquier comando para ver solo lo que pasaría.

## Registro, copias, notas de emergencia

- Registro: `/var/log/fortnite-eac/fortnite-eac-<fecha>.log`
- Copias: `/var/backups/fortnite-eac/<fecha>/`; la primera se conserva como `/var/backups/fortnite-eac/original`
- Notas de emergencia: `/root/FORTNITE-EAC-EMERGENCY.txt`, con una copia en la partición EFI

## Emergencia

- **Entrada de arranque equivocada:** systemd-boot: mantén pulsada la **barra espaciadora** al arrancar. Limine/rEFInd/GRUB: simplemente reinicia.
- **"Secure Boot Violation" / no arranca:** **desactiva Secure Boot** en la BIOS y luego ejecuta `sudo fortnite-eac rescue`.
- **Te piden la clave de BitLocker:** https://account.microsoft.com/devices/recoverykey
- **No arranca nada:** USB live de CachyOS → montar → `arch-chroot` → `fortnite-eac rescue`

## Fuentes

- Wiki de CachyOS – Easy Anti-Cheat (Linux v2): https://wiki.cachyos.org/configuration/easy_anti_cheat/
- Wiki de CachyOS – Secure Boot Setup: https://wiki.cachyos.org/configuration/secure_boot_setup/
- Epic Online Services – Introducing Easy Anti-Cheat Linux v2: https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2

## Licencia

[MIT](LICENSE) – cualquiera puede usar, modificar y compartir este script, también con fines comerciales, siempre que se conserve el aviso de licencia.

## Aviso legal

Este script cambia las claves de Secure Boot y la configuración de arranque. Hace copias de seguridad y pregunta antes de los pasos arriesgados, pero **no hay garantía**. Fortnite y Easy Anti-Cheat son marcas de Epic Games, Inc.
