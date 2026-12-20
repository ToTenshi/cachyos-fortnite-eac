# Changelog

## v1.4 – 2026-12-20

- **Neu:** Fassungen auf Englisch, Spanisch, Französisch, Japanisch und Chinesisch (vereinfacht), alle mit derselben Logik.
- **Neu:** README auf Englisch (Standard) mit deutscher Anleitung dahinter, dazu `README.es.md`, `README.fr.md`, `README.ja.md`, `README.zh.md`.
- **Behoben (Gigabyte/ASUS):** Nach dem Eintragen der Schlüssel meldet die Firmware weiter „Setup Mode“, bis neu gestartet wird. `eac-setup` wollte dann erneut eintragen und scheiterte an den gesperrten EFI-Variablen. Das Skript startet jetzt vorher neu und macht danach automatisch weiter.
- **Neu:** MIT-Lizenz (`LICENSE`).
- **Neu:** Schutz, falls die Firmware auch nach dem Neustart im Setup Mode bleibt.

## v1.3

- **Neu:** Nach einem Neustart geht es automatisch weiter (KDE-Autostart, wird am Ende wieder entfernt).
- **Neu:** Vor Secure Boot wird geprüft, dass „CachyOS EAC CA“ genau einmal eingetragen ist.

## v1.2

- **Neu:** Automatische IOMMU-Korrektur für Intel: Ist VT-d im BIOS an, aber die IOMMU aus, wird `intel_iommu=on` gesetzt (Limine, GRUB, systemd-boot mit sdboot-manage). Mit Sicherung und Selbstkontrolle.
- Die Prüfung unterscheidet jetzt zwischen „VT-d im BIOS aus“ und „Kernel-Parameter fehlt“.

## v1.1

- **Neu:** Sonderweg für ASUS/Gigabyte: Schlüssel werden mit `sbctl enroll-keys --microsoft --custom` eingetragen, ohne `--firmware-builtin`.

## v1.0

- Erste Version: Prüfung, Sicherung, Einrichtung über `eac-setup`, EAC-Boot, `eac-status`, Launcher, Notfallmodus, Log und Notfallzettel.
