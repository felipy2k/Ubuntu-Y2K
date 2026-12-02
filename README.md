# 🐧 Ubuntu-Y2K

An interactive post-installation script for **Ubuntu 26.04 LTS** (Resolute Raccoon), optimized for **GNOME 50**.  
Automates repositories, codecs, packages, Flatpaks, GNOME extensions, default apps, dock layout, and visual settings — all through a modular interactive menu.

---

## ⚙️ Requirements

- Ubuntu **26.04 LTS** (fresh install recommended)
- A user account with `sudo` access
- Internet connection

---

## 💾 Disk Space Requirements

> Sizes measured via `apt-cache` (Ubuntu 26.04 packages) + Flathub published sizes.  
> Values reflect **installed size on disk**, not download size.

| 📦 Component | 💿 Size | 📝 Notes |
|---|---|---|
| 🎵 Codecs (ffmpeg + GStreamer stack) | ~25 MB | |
| 🌐 Browsers (Chrome + Firefox + Discord) | ~370 MB | |
| 🤖 Claude Desktop + QEMU/OVMF (Cowork) | ~600 MB | QEMU is pulled in for Cowork's VM |
| 🤖 ChatGPT desktop | ~350 MB | Electron app |
| 🎬 Multimedia (VLC, Audacity, Darktable, HandBrake, EasyEffects, OBS) | ~200 MB | |
| 🎨 Graphics / 3D (GIMP + Inkscape + Blender) | ~200 MB | |
| 🖥️ GNOME apps + Utilities (incl. Remmina, qBittorrent, Papers, CPU-X, Dialect) | ~330 MB | |
| 💿 balenaEtcher + LACT + OpenLogi + WiFiman (.deb) | ~550 MB | Etcher is Electron-based (~380 MB) |
| 🖼️ Papirus icon theme | ~195 MB | Large — hundreds of icon variants |
| 📄 FreeOffice 2024 | ~700 MB | |
| 🎮 Steam (Valve's official `.deb` + i386 libraries) | ~300 MB | Bootstrapper — the client downloads on first launch |
| 🎮 Steam runtime (downloaded on first launch) | ~1.5 GB | Downloaded by Steam itself, not by APT |
| 📦 Flatpaks (25 apps + GNOME/KDE runtimes) | ~3.6 GB | Largest single component of the install |
| 🟢 NVIDIA driver (`nvidia-driver-*` + DKMS) | ~250 MB | Only if NVIDIA GPU present |
| 🔷 CUDA Toolkit — `nvcc`, cuBLAS, headers | ~4.0 GB | **Optional** — prompted during install |

### Totals

| 🌍 Scenario | 💿 Disk Used | 💡 Recommended Free Space |
|---|---|---|
| Base only (APT + FreeOffice + Flatpaks, no Steam runtime) | ~7.0 GB | **10 GB** |
| + Steam runtime (typical gaming setup) | ~8.5 GB | **12 GB** |
| + NVIDIA driver | ~8.8 GB | **12 GB** |
| + CUDA Toolkit | ~12.8 GB | **15 GB** |

> ⚠️ The script checks for **15 GB free** before running option `[1] Run EVERYTHING` — this safely covers the full scenario including CUDA. If you are skipping CUDA, 12 GB is sufficient.

---

## 🚀 Usage

```bash
sudo apt install git -y
git clone https://github.com/felipy2k/Ubuntu-Y2K.git
cd Ubuntu-Y2K
bash ubuntu-y2k.sh
```

---

## 🗂️ Menu

| Option | Action |
|--------|--------|
| `[1]` | ✅ **Run EVERYTHING** (recommended) |
| `[2]` | 🔄 Update system only |
| `[3]` | 🗑️ Remove bloatware only |
| `[4]` | 📦 Install apps only (APT, `.deb`, FreeOffice) |
| `[5]` | 📦 Install Flatpaks only |
| `[6]` | 🎮 Install CUDA Toolkit only (driver must already exist) |
| `[7]` | 🧩 Install GNOME extensions only |
| `[8]` | 🎨 Apply visual settings only |
| `[9]` | 🔍 Final verification (lists anything missing by name) |
| `[0]` | 🚪 Exit |
| `[r]` | 🔁 Reboot |

---

## 📦 What Gets Installed

### 🌐 Repositories
- Enables `universe`, `multiverse` and the `i386` architecture (required by Steam)
- **Mozilla Team PPA** — native Firefox `.deb` (replaces Ubuntu's snap shim)
- **Anthropic apt repo** — Claude Desktop (signing key verified by fingerprint before the repo is added)
- Google Chrome, ChatGPT and FreeOffice register their own vendor repos when installed, so they update through `apt` too

---

### 💻 Native Packages (`.deb`)

| Category | Apps |
|----------|------|
| 🌐 Browsers | Google Chrome (Google's .deb), Firefox (Mozilla PPA), Tor Browser |
| 💬 Communication | Discord (.deb) |
| 🤖 AI | Claude Desktop (.deb, official Anthropic apt repo — Linux beta, includes Cowork), ChatGPT (.deb, official OpenAI — Linux preview) |
| 🎬 Multimedia | VLC, Audacity, Darktable, HandBrake, EasyEffects + Calf/LSP/ZAM/MDA plugins, OBS Studio |
| 🎨 Graphics / 3D | GIMP, Inkscape, Blender |
| 🎮 Gaming | Steam (Valve's official .deb) |
| 🖥️ GNOME Apps | Tweaks, Boxes, Backups, Calculator, Calendar, Snapshot, Connections, Contacts, Simple Scan, Disk Utility, Text Editor, Font Viewer, Software, Clocks, Logs, Evince, Loupe |
| 🔧 Utilities | Timeshift, Dreamchess, lm-sensors, Deskflow, WiFiman Desktop (Ubiquiti .deb), Drawing, File Roller, 7-Zip, CPU-X, Dialect, Papers, qBittorrent, Remmina |
| 📥 GitHub releases (.deb) | balenaEtcher, LACT (GPU control), OpenLogi (Logitech config) |
| 🎮 GitHub release (AppImage) | PXPlay — PS4/PS5 Remote Play (license required; installed to `~/Applications` with a menu entry) |
| 🖨️ Epson L4160 | Official Epson `.deb`s kept in this repo: ESC/P-R driver, Printer Utility, Epson Scan2 (see notes) |
| 🔒 VPN | NordVPN (official installer) |
| 📄 Office | FreeOffice 2024 (replaces LibreOffice) |

---

### 🎵 Multimedia Codecs
- `ubuntu-restricted-extras` — lame, MS Core Fonts, unrar, GStreamer plugins (ugly, libav)
- `libavcodec-extra` — full FFmpeg codec set (installed explicitly: it's only a *Recommends* of restricted-extras)
- `gstreamer1.0-vaapi` — VA-API bridge for hardware decode/encode
- `ffmpeg` — full CLI binary
- Hardware VA-API / VDPAU drivers — auto-detected per GPU (AMD / Intel)

---

### 🗃️ Flatpaks (from Flathub)

| Category | Apps |
|----------|------|
| 🔧 System | Extension Manager, Flatseal, Gear Lever, IP Lookup, Raider, LocalSend, Switcheroo, Podman Desktop |
| 🎬 Multimedia | Shotcut, Video Trimmer, Camera Controls, Converseen |
| 🚀 Productivity | FreeCAD, Upscayl, Exhibit, Bottles |
| 💬 Communication | Telegram |
| 🎶 Entertainment | Moonfin (Jellyfin client), Playlifin, Blanket, Shortwave, Podcasts, Color Picker, Sticky Notes, Alpaca |

---

### 🧩 GNOME Extensions

Installed via `gnome-extensions-cli`:

| Extension | Description |
|-----------|-------------|
| Alphabetical App Grid | Sort the app grid alphabetically |
| AppIndicator Support | System tray icon support |
| Blur my Shell | Blur effect on GNOME Shell panels and overview |
| Bring Out Submenu Of Power Off Button | Expands the power menu with individual options |
| Caffeine | Prevent automatic suspend |
| Clipboard Indicator | Clipboard history manager |
| GSConnect | KDE Connect integration for GNOME (installed, disabled by default) |
| Tiling Shell | Window tiling manager — custom layouts imported from [`tilingshell-layouts.json`](tilingshell-layouts.json) |
| Vitals | CPU / RAM / temp / network monitor in the top bar (opens Resources on click) |

---

### 🎨 Visual Settings

- 🌑 Dark mode
- 🖼️ Papirus icon theme with **Yaru folder colour** (Ubuntu orange)
- 🌌 Custom wallpaper (hosted in this repo — preview below)
- 🪟 Minimize + Maximize title bar buttons
- 🧱 Tiling Shell custom layouts imported from `tilingshell-layouts.json` in this repo (Ubuntu's built-in Tiling Assistant is disabled to avoid conflicts)
- 🏠 Home icon hidden from desktop
- 🞋 Ubuntu Dock → bottom, centered, floating (not extended)
- 📌 Dock shortcuts: Chrome · Files · Text Editor · Terminal · Calculator
- 🌐 Google Chrome as default browser (Wayland + touchpad gesture flags)
- 🎬 VLC as default audio and video player
- 🕐 Clock shows date and seconds
- 🖥️ Ptyxis terminal → GNOME colour palette + Yaru orange prompt (`user@host`)
- ⌨️ Cedilla fix for pt-BR keyboards (`ç` on US-International layout, system-wide)

![Wallpaper](https://raw.githubusercontent.com/felipy2k/Ubuntu-Y2K/main/Y2K_Wallpaper.jpeg)

---

### 🗑️ Bloatware Removed

| Category | Removed |
|----------|---------|
| 📄 Office | LibreOffice (replaced by FreeOffice) |
| 🎬 Media players | Showtime, Decibels, Totem, Rhythmbox, GNOME Music |
| 📷 Photos | Shotwell |
| 📧 Mail | Thunderbird |
| 📥 Torrents | Transmission |
| 🏪 App stores | Snap Store / App Center (replaced by GNOME Software + Flatpak) |
| 🦊 Browser | Firefox snap (replaced by Mozilla PPA .deb) |
| 🎮 Games | Aisleriot, Mahjongg, Mines, Sudoku, 2048 |
| 🗃️ Misc | Cheese, GNOME Tour, Weather, Maps, Notes, Foliate, Paperboy, Yelp, dconf-editor, htop |

---

### 🎮 CUDA Toolkit (optional)

The script intentionally does **not** install the NVIDIA driver — Ubuntu handles that natively:

- ✅ **"Install third-party software"** checkbox during Ubuntu setup
- ✅ **Software & Updates → Additional Drivers** tab
- ✅ CLI: `sudo ubuntu-drivers install`

Option `[6]` installs the full **CUDA Toolkit** (nvcc, cuBLAS, headers) on top of an already-installed driver, using the official NVIDIA repo — with a pin to prevent NVIDIA's repo from overriding Ubuntu's driver packages.

---

## 📝 Important Notes

**Re-running individual steps**  
If the script fails partway through (e.g. no internet connection at the time), each menu option can be re-run independently. For example, after fixing a DNS issue, just run `[4]` and `[5]` again — already-installed packages are skipped automatically. Option `[9]` lists exactly which packages or Flatpaks are still missing.

**Unattended runs**  
The `sudo` password is asked once at start and kept alive for the whole run. If another apt process holds the lock (e.g. unattended-upgrades), the script waits up to 10 minutes instead of failing.

**Cowork & group changes**  
Claude Desktop's Cowork needs the `kvm` group and NordVPN the `nordvpn` group — both take effect after logging out and back in.

**Epson L4160 drivers**  
Epson's download links change every few weeks, so the official files from the [Epson Download Center](https://download-center.epson.com/) (L4160 Series → *Linux Deb (x64)*) are kept in this repo, in the root or in `epson/`:
- `epson-inkjet-printer-escpr_*_amd64.deb` — printer driver (if missing, Ubuntu's `printer-driver-escpr` is used)
- `epson-printer-utility_*_amd64.deb` — ink levels, nozzle check, head cleaning
- `epsonscan2-bundle-*.x86_64.deb.tar.gz` — Epson Scan2 (the bundle is extracted automatically)

To update, just replace the files — any version is picked up.

**Firefox .deb vs snap**  
The Mozilla Team PPA is added with `Pin-Priority: 1001` to ensure the `.deb` always wins over Ubuntu's transitional snap shim, including future `apt upgrade` runs.

**Snap Store removal safety**  
The script only removes `snap-store` if `gnome-software` is already installed, so you're never left without an app store.

**Log and backup**  
- Full output saved to `~/ubuntu-y2k-TIMESTAMP.log`  
- Package list snapshot saved to `~/ubuntu-y2k-packages-before-cleanup-*.txt` before any removals

**Reboot required**  
Always reboot after running the script to activate all drivers, extensions, and settings.

---

## 📄 License

MIT
