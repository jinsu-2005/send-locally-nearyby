# LocalShare

Free, open-source, **100% offline-first** local file, folder, app, link, and text sharing utility for **Android, iOS, Windows, Linux, and macOS** — plus an embedded zero-install **Web Share** browser bridge.

## Highlights
* **100% Offline LAN & Hotspot Speed:** Rust core (`axum` + `hyper` 1.x HTTP/1.1 + TLS 1.3 + `spawn_blocking` 512 KiB streaming + single-pass `blake3`). Zero internet, zero cloud, zero accounts.
* **Persistent Two-Way Live Sessions:** Once two devices connect (or a browser joins Web Share), the authenticated session stays intact so both users can toss files, folders, and text back and forth repeatedly without re-discovering or re-approving.
* **Zero-Install Web Share:** Embedded `< 55 KB` vanilla HTML/CSS/JS served directly from the binary over local Wi-Fi/hotspot with 4-digit PIN, session persistence across refresh, live `MB/s` streaming uploads, reliable multi-GB downloads, and zero-temp-disk ZIP64 `STORE` folder downloads.
* **Multi-Device & Offline Hotspot:** Connect multiple phones, laptops, or browsers simultaneously, broadcast files to all connected devices, or spin up a direct Offline Hotspot when there is no Wi-Fi router around.
* **Smart Auto-Categorized Saving:** Defaults to `Downloads/<AppName>/{Images, Videos, Audio, Documents, Archives, Apps, Other}/` (customizable in Settings), while keeping full folder transfers intact under `Folders/<FolderName>/`.
* **1-File Rebranding:** Edit `config/brand.json` and run `python scripts/sync_brand.py` to rename the app across Rust & Dart cleanly before launch.

## Installation (All 5 Platforms via GitHub Releases)
* **Windows:** Run `LocalShare-*-Windows-x64-Setup.exe` (registers Windows Firewall LAN rules automatically) or extract the Portable `.zip`.
* **Android:** Install `LocalShare-*-Android-arm64-v8a.apk` (or `universal.apk`). Compatible with [Obtainium](https://github.com/ImranR98/Obtainium) for automatic GitHub Release updates.
* **Linux:** Install the `.deb` (`sudo apt install ./LocalShare-*.deb`) or extract the `.tar.gz`.
* **macOS (Free Ad-Hoc Signed Build):** Mount `LocalShare-*-macOS.dmg` and drag to `/Applications`. On first launch, allow via **System Settings → Privacy & Security → Open Anyway** (or run `xattr -cr /Applications/LocalShare.app`).
* **iOS:**
  * **Zero-Install (Recommended for guests):** Scan the host's **Web Share** QR code in iOS Camera — full two-way send/receive in Safari with zero install and zero expiry.
  * **Native App (SideStore / AltStore):** Add `https://jinsu-2005.github.io/send-locally-nearyby/sources.json` as a source in **SideStore** (recommended for on-device 7-day refresh) or **AltStore** for 1-tap install & automatic updates. Built lean (**1 App ID**) to respect free Apple ID limits.

## Local Development
```powershell
# 1. Sync branding constants after editing config/brand.json
python scripts/sync_brand.py

# 2. Run Rust protocol + end-to-end engine tests
cd rust
cargo test -p core-protocol -p core-engine

# 3. Run release loopback throughput benchmark (128 MiB single file + 200 small files)
cargo run --release -p bench-cli -- 128 200

# 4. Run Flutter app (Windows or Android)
cd ../app
flutter pub get
flutter run -d windows
```
