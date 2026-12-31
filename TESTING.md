# Community Testing & Verification Guide

Windows and Android are primary locally tested platforms. Community testers on **Linux, macOS, and iOS** can help verify each release using this checklist and open a GitHub Issue for any platform-specific snag.

## 1. Core Transfer Matrix (All Platforms)
- [ ] **mDNS / Bonjour Discovery:** Devices on the same Wi-Fi appear under `Send → Nearby` within 3 seconds.
- [ ] **Persistent Two-Way Session:** Phone sends file → Laptop accepts → Laptop sends file & text right back over the intact session without re-accepting.
- [ ] **Folder Preservation:** Sending a folder with nested subfolders lands intact under `<SaveFolder>/Folders/<FolderName>/...`.
- [ ] **Auto-Categorization:** Standalone `.jpg`, `.mp4`, `.pdf`, `.zip`, `.apk` sort into `Images/`, `Videos/`, `Documents/`, `Archives/`, `Apps/`.
- [ ] **Large File Streaming (1–4 GB):** Flat RAM, sustained Wi-Fi speed, pause/resume & cancel work cleanly.
- [ ] **Web Share (Zero-Install Browser):** Guest scans QR + enters 4-digit PIN on Chrome/Safari/Edge → uploads a file + folder, receives host text & downloads "Download All (.zip)" with internet disabled.

## 2. Platform-Specific Checks
* **Windows:** Firewall rules work on both Private and Public Wi-Fi profiles; system tray keeps receiving when window is closed; drag-and-drop & `Ctrl+V` paste work.
* **Android:** Zero-copy `content://` SAF file sending; Foreground Service notification appears only during active transfers/Web Share; `Local Hotspot` under Settings starts and renders a scannable Wi-Fi QR; Share-Sheet targets accept files from Gallery/Files.
* **Linux:** Test under both X11 and Wayland (`GDK_BACKEND=wayland`); check D-Bus tray availability and `ufw`/`firewalld` rule command.
* **macOS (Sequoia 15+):** Verify `Open Anyway` / `xattr -cr`, Local Network Privacy toggle under `System Settings → Privacy & Security → Local Network`, and Bonjour discovery.
* **iOS (SideStore / AltStore):** Verify `.ipa` imports with **1 App ID**, prompts for Local Network permission on first scan, keeps awake during active transfers, and received files appear in the Apple Files app under `On My iPhone/LocalShare`.
