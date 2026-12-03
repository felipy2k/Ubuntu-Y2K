#!/usr/bin/env bash

set -uo pipefail

# Setup logging — captures all output to a timestamped log file in $HOME
LOG_FILE="$HOME/ubuntu-y2k-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "\n${GREEN}▶ $*${NC}"; }
step()    { echo -e "  ${CYAN}→ $*${NC}"; }
warning() { echo -e "  ${YELLOW}⚠ $*${NC}"; ((WARN_COUNT++)) || true; }
fail()    { echo -e "${RED}✗ $*${NC}"; }
ok()      { echo -e "  ${GREEN}✓ $*${NC}"; }
note()    { echo -e "  ${CYAN}ℹ $*${NC}"; }   # informational — not counted as a warning

# Counter to summarize warnings at the end
WARN_COUNT=0

# Run a command; on failure log a warning and carry on. Always returns 0.
# (Does not touch errexit — the script deliberately runs without `set -e`.)
try() {
  local rc=0
  "$@" || rc=$?
  ((rc == 0)) || warning "Failed (exit $rc), continuing: $*"
  return 0
}

# apt-get that waits up to 10 min for a lock held by unattended-upgrades,
# packagekit or another apt run, instead of failing immediately.
# DEBIAN_FRONTEND is passed through `env` because sudo resets the environment,
# so the `export` alone never reached apt (debconf could still prompt).
APT=(sudo env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600)

# Default install flags. --no-install-recommends keeps things lean (packages
# that need their recommends are installed without it on purpose).
# --allow-downgrades lets the Mozilla PPA .deb replace the Firefox snap shim,
# whose '1:' epoch makes its version look higher.
APT_INSTALL=("${APT[@]}" install -y --no-install-recommends --allow-downgrades)

# Download $2 to a temp dir and install it as package $1 with apt (which
# resolves dependencies). Skips if $1 is already installed.
install_url_deb() {
  local pkg="$1" url="$2" dir
  if is_installed "$pkg"; then
    ok "$pkg already installed (skipping)."
    return 0
  fi
  dir=$(mktemp -d)
  chmod 755 "$dir"   # apt downloads as user _apt; a 700 dir triggers a notice
  if curl -fsSL --max-time 600 "$url" -o "$dir/$pkg.deb"; then
    try "${APT_INSTALL[@]}" "$dir/$pkg.deb"
  else
    warning "Failed to download $pkg — skipping."
  fi
  rm -rf "$dir"
}

# Display adapters only (PCI classes 0300 VGA, 0302 3D, 0380 display).
# lspci honours only the LAST -d option, so `-d ::0300 -d ::0302 -d ::0380`
# listed just class 0380 and missed almost every real GPU; filter by class here.
list_gpus() {
  lspci -nn 2>/dev/null | grep -E '\[03(00|02|80)\]:' || true
}

# True only if package $1 is fully installed ("ii"); `dpkg -s` would also
# succeed for a removed package that left its config files behind ("rc").
is_installed() {
  [[ "$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null)" == "ii " ]]
}

# Purge packages, silently skipping those not installed.
# apt-get purge aborts the whole transaction on a single missing package, so
# we filter the list to only what's actually installed first.
# Supports glob patterns (e.g. 'libreoffice*', 'transmission-*').
purge_if_installed() {
  local pkgs
  # dpkg-query expands globs and filters to actually-installed packages.
  pkgs=$(dpkg-query -W -f='${Package}\n' "$@" 2>/dev/null || true)
  if [[ -n "$pkgs" ]]; then
    # shellcheck disable=SC2086  # we want word-splitting here
    try "${APT[@]}" purge -y $pkgs
  fi
}

# Print the download path (/owner/repo/releases/download/tag/file) of the
# latest-release asset whose file name matches the ERE $2. Prints nothing and
# returns 1 if GitHub can't be reached or no asset matches.
# Reads the release page HTML instead of the GitHub API, which rate-limits
# anonymous requests (60/h) and would fail on shared networks.
github_latest_asset() {
  local repo="$1" pattern="$2" url tag
  url=$(curl -fsSL --max-time 20 -o /dev/null -w '%{url_effective}' \
        "https://github.com/$repo/releases/latest" 2>/dev/null) || return 1
  # On a failed redirect url_effective is the original URL, not a /tag/ URL.
  [[ "$url" == */releases/tag/* ]] || return 1
  tag="${url##*/tag/}"
  curl -fsSL --max-time 30 "https://github.com/$repo/releases/expanded_assets/$tag" 2>/dev/null \
    | grep -oE "/$repo/releases/download/[^\"]+" | grep -E "/${pattern}\$" \
    | sort -uV | tail -n1 | grep .
}

# Install the .deb asset of a GitHub project's latest release.
#   $1 = owner/repo   $2 = package name (skip if installed)   $3 = ERE for the asset file name
install_github_deb() {
  local repo="$1" pkg="$2" pattern="$3" asset
  if is_installed "$pkg"; then
    ok "$pkg already installed (skipping)."
    return 0
  fi
  if ! asset=$(github_latest_asset "$repo" "$pattern"); then
    warning "Couldn't find a .deb for $pkg on github.com/$repo — skipping."
    return 0
  fi
  install_url_deb "$pkg" "https://github.com$asset"
}

# PXPlay (PlayStation Remote Play) — Linux builds are AppImage only, no .deb.
# Installs the full (non-Demo) AppImage to ~/Applications and adds a menu entry.
# The license key is entered inside the app on first launch.
install_pxplay() {
  local repo="streamingdv/PSPlay-Application-Hosting"
  local appdir="$HOME/Applications" appimg="$HOME/Applications/PXPlay.AppImage"
  local desktop="$HOME/.local/share/applications/pxplay.desktop"
  local icondir="$HOME/.local/share/icons" icon="applications-games" asset tmp

  if [[ -f "$appimg" ]]; then
    ok "PXPlay already in ~/Applications (delete PXPlay.AppImage to reinstall)."
    return 0
  fi

  # AppImages need FUSE 2 at runtime; Ubuntu 24.04+ ships it as libfuse2t64.
  if apt-cache show libfuse2t64 &>/dev/null; then
    try "${APT_INSTALL[@]}" libfuse2t64
  else
    try "${APT_INSTALL[@]}" libfuse2
  fi

  # 'PXPlay_Linux_v' excludes the 'PXPlay_Linux_Demo_v' build on purpose.
  if ! asset=$(github_latest_asset "$repo" 'PXPlay_Linux_v[0-9.]+\.AppImage'); then
    warning "Couldn't find the PXPlay AppImage on github.com/$repo — skipping."
    return 0
  fi

  mkdir -p "$appdir" "$icondir" "${desktop%/*}"
  if ! curl -fsSL --max-time 600 "https://github.com$asset" -o "$appimg.part"; then
    warning "Failed to download ${asset##*/}."
    rm -f "$appimg.part"
    return 0
  fi
  mv "$appimg.part" "$appimg"
  chmod +x "$appimg"

  # Pull the AppImage's own icon (.DirIcon); extraction doesn't need FUSE.
  tmp=$(mktemp -d)
  if (cd "$tmp" && "$appimg" --appimage-extract .DirIcon >/dev/null 2>&1) \
     && [[ -s "$tmp/squashfs-root/.DirIcon" ]]; then
    cp -L "$tmp/squashfs-root/.DirIcon" "$icondir/pxplay.png" && icon="$icondir/pxplay.png"
  fi
  rm -rf "$tmp"

  cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=PXPlay
Comment=PlayStation Remote Play
Exec="$appimg" %U
Icon=$icon
Terminal=false
Categories=Game;
EOF
  update-desktop-database "${desktop%/*}" 2>/dev/null || true
  ok "PXPlay installed (${asset##*/}). Enter your license key on first launch."
}

if [[ "$EUID" -eq 0 ]]; then
  fail "Do not run as root. Run as a regular user."
  exit 1
fi

# Fallback for $USER — with `set -u` an unset USER (some non-login shells) would abort.
USER="${USER:-$(whoami)}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Ask for the sudo password once, then keep the ticket alive in the background
# so a long run never stops mid-way at a password prompt.
sudo -v || { fail "sudo is required."; exit 1; }
while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done 2>/dev/null &

# No desktop pop-ups during the run. While apt upgrades libraries, apps that are
# open (e.g. File Roller's background service) can crash; Apport then opens a
# crash dialog and asks for the password. update-notifier also pops up notes
# left by packages ("Steam Installer: start Steam…"). Both are paused for the
# run; crash reports and notes created meanwhile are discarded on exit.
# update-notifier comes back on the next login (reboot after the script anyway).
RUN_MARKER=$(mktemp)
APPORT_WAS_ACTIVE=0
if systemctl is-active --quiet apport.service 2>/dev/null; then
  APPORT_WAS_ACTIVE=1
  sudo systemctl stop apport.service 2>/dev/null || true
fi
pkill -x update-notifier 2>/dev/null || true
cleanup_run() {
  sudo -n find /var/crash -maxdepth 1 -name '*.crash' -newer "$RUN_MARKER" -delete 2>/dev/null
  sudo -n find /var/lib/update-notifier/user.d -maxdepth 1 -type f -newer "$RUN_MARKER" -delete 2>/dev/null
  rm -f "$RUN_MARKER"
  if ((APPORT_WAS_ACTIVE)); then sudo -n systemctl start apport.service 2>/dev/null; fi
  return 0
}
trap cleanup_run EXIT

# Detect Ubuntu version from /etc/os-release (e.g. "26.04")
UBUNTU_VER="unknown"
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  UBUNTU_VER="$(. /etc/os-release && echo "${VERSION_ID:-unknown}")"
fi

# Non-interactive frontend so apt doesn't prompt during the run
export DEBIAN_FRONTEND=noninteractive


# ─────────────────────────────────────────────
# APP LISTS — shared by the install steps and verify_final
# ─────────────────────────────────────────────
FLATPAK_IDS=(
  # System utilities
  com.mattjakeman.ExtensionManager        # GNOME Extension Manager
  com.github.tchx84.Flatseal              # Flatpak permissions manager
  it.mijorus.gearlever                    # Gear Lever (AppImage manager)
  io.github.bytezz.IPLookup               # IP Lookup
  com.github.ADBeveridge.Raider           # File Shredder
  org.localsend.localsend_app             # LocalSend (LAN file sharing)
  io.gitlab.adhami3310.Converter          # Switcheroo (image format converter)
  io.podman_desktop.PodmanDesktop         # Podman Desktop (container management)
  # NOTE: Resources (net.nokyan.Resources) is NOT installed via Flatpak —
  # Ubuntu 26.04 ships Resources natively as the default system monitor.

  # Multimedia
  org.shotcut.Shotcut                     # Video editor
  org.gnome.gitlab.YaLTeR.VideoTrimmer    # Video trimmer
  hu.irl.cameractrls                      # Camera controls
  net.fasterland.converseen               # Batch image converter

  # Productivity / Creativity
  org.freecad.FreeCAD                     # 3D CAD
  org.upscayl.Upscayl                     # AI image upscaler
  io.github.nokse22.Exhibit               # 3D model viewer
  com.usebottles.bottles                  # Bottles (Windows apps via Wine)

  # Communication
  org.telegram.desktop                    # Telegram

  # Entertainment / Sound / Other
  io.moonfin.moonfin                      # Moonfin (Jellyfin client — verified, Moonfin Team)
  net.krafting.Playlifin                  # Playlifin
  com.rafaelmardojai.Blanket              # Ambient sounds
  de.haeckerfelix.Shortwave               # Internet radio
  org.gnome.Podcasts                      # Podcasts
  nl.hjdskes.gcolor3                      # Color picker
  com.vixalien.sticky                     # Sticky Notes
  com.jeffser.Alpaca                      # Alpaca (local LLM)
)

EXTENSIONS=(
  appindicatorsupport@rgcjonas.gmail.com          # AppIndicator
  blur-my-shell@aunetx                            # Blur my Shell
  BringOutSubmenuOfPowerOffLogoutButton@pratap.fastmail.fm  # Power Off submenu
  caffeine@patapon.info                           # Caffeine
  clipboard-indicator@tudmotu.com                 # Clipboard Indicator
  tilingshell@ferrarodomenico.com                 # Tiling Shell
  Vitals@CoreCoding.com                           # Vitals
  AlphabeticalAppGrid@stuarthayhurst              # Alphabetical App Grid
)

# Installed but left disabled — enable from Extension Manager when needed.
# Key apps verify_final checks for (one representative package per app).
APT_EXPECTED=(
  google-chrome-stable firefox torbrowser-launcher vlc audacity darktable
  handbrake easyeffects obs-studio gimp inkscape blender steam-launcher
  gnome-software packagekit papirus-icon-theme timeshift dreamchess drawing
  file-roller 7zip cpu-x dialect papers qbittorrent remmina deskflow
  balena-etcher lact openlogi claude-desktop chatgpt discord nordvpn
  softmaker-freeoffice-2024 ubuntu-restricted-extras libavcodec-extra
)

# Packages remove_bloat purges; verify_final reports any that are back.
BLOAT_CHECK=(
  showtime decibels totem rhythmbox gnome-music shotwell
  gnome-shell-extension-prefs aisleriot gnome-mahjongg gnome-mines
  gnome-sudoku cheese gnome-tour gnome-weather gnome-maps gnome-notes
  foliate paperboy yelp dconf-editor htop
)

EXTENSIONS_DISABLED=(
  gsconnect@andyholmes.github.io                  # GSConnect
)


show_menu() {
  clear
  echo -e "${BOLD}${BLUE}"
  # Every row is padded with printf to the same inner width, so the right
  # border lines up whatever the username length is.
  local w=62 row
  menu_row() { printf '║  %-*s║\n' $((w - 2)) "$1"; }
  printf '╔%s╗\n' "$(printf '═%.0s' $(seq 1 $w))"
  menu_row "        Ubuntu 26.04 - Custom Post-Install Setup"
  menu_row "        User: ${USER}"
  printf '╠%s╣\n' "$(printf '═%.0s' $(seq 1 $w))"
  for row in \
    "[1] Run EVERYTHING (recommended)" \
    "[2] Update system only" \
    "[3] Remove bloatware only" \
    "[4] Install apps (APT, .deb, FreeOffice)" \
    "[5] Install Flatpaks only" \
    "[6] Install CUDA Toolkit only (driver must already exist)" \
    "[7] Install GNOME extensions only" \
    "[8] Apply visual settings only" \
    "[9] Final verification" \
    "[0] Exit" \
    "[r] Exit and reboot the system"; do
    menu_row "$row"
  done
  printf '╚%s╝\n' "$(printf '═%.0s' $(seq 1 $w))"
  echo -e "${NC}"
  read -rp "  Choose an option: " CHOICE
}

# ─────────────────────────────────────────────
# REPOS
# ─────────────────────────────────────────────
add_repos() {
  info "[REPOS] Adding repositories"

  step "Ensuring keyrings directory exists"
  try sudo install -d -m 0755 /etc/apt/keyrings

  # IMPORTANT: software-properties-common provides 'add-apt-repository' itself —
  # it MUST be installed before any add-apt-repository call. On Desktop installs
  # it's preinstalled, but Server/minimal/container installs need this first.
  step "Installing prerequisites for adding third-party repos"
  try "${APT[@]}" update
  try "${APT_INSTALL[@]}" curl wget gnupg ca-certificates apt-transport-https \
    software-properties-common

  step "Enabling universe, multiverse and i386 (Steam needs 32-bit libraries)"
  # 'universe' provides VLC, OBS, Steam; 'multiverse' provides
  # ubuntu-restricted-extras. -n skips the per-call apt update: a single
  # update runs at the end of this function.
  try sudo add-apt-repository -y -n universe
  try sudo add-apt-repository -y -n multiverse
  # Without i386, Steam fails with "Reached two conflicting assignments".
  try sudo dpkg --add-architecture i386

  # Google Chrome: installed from Google's own .deb in install_apt_packages; the
  # package registers Google's repo and key itself, so nothing to add here.
  # (Adding it manually too produced a duplicate Chrome repo.)

  step "Mozilla Team PPA (native Firefox .deb instead of snap shim)"
  # The 'firefox' package in main is a transitional shim that pulls the snap.
  # The Mozilla Team PPA ships the real .deb. Priority 1001 is mandatory:
  #   - 1001 lets apt downgrade across origins (the snap shim sometimes carries
  #     a higher version string than the PPA, blocking the swap without 1001)
  #   - It also prevents unattended-upgrades from quietly switching back to
  #     the snap on future updates.
  if ! grep -rq 'mozillateam' /etc/apt/sources.list.d/ 2>/dev/null; then
    try sudo add-apt-repository -y -n ppa:mozillateam/ppa
  fi
  sudo tee /etc/apt/preferences.d/mozilla-firefox > /dev/null <<'EOF'
Package: firefox*
Pin: release o=LP-PPA-mozillateam
Pin-Priority: 1001
EOF

  step "Claude Desktop (Anthropic's official apt repository)"
  # Same key path and list file the claude-desktop .deb itself manages, so the
  # package takes over this entry cleanly on install/upgrade/removal.
  CLAUDE_KEY="/usr/share/keyrings/claude-desktop-archive-keyring.asc"
  CLAUDE_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
  if [[ ! -f /etc/apt/sources.list.d/claude-desktop.list ]]; then
    if sudo curl -fsSLo "$CLAUDE_KEY" https://downloads.claude.ai/claude-desktop/key.asc; then
      # Refuse the key unless its fingerprint is Anthropic's published one.
      if gpg --show-keys --with-colons "$CLAUDE_KEY" 2>/dev/null \
           | awk -F: '/^fpr/{print $10}' | grep -qx "$CLAUDE_FPR"; then
        echo "deb [arch=amd64,arm64 signed-by=$CLAUDE_KEY] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
          | sudo tee /etc/apt/sources.list.d/claude-desktop.list > /dev/null
      else
        warning "Claude Desktop signing key fingerprint mismatch — repository NOT added."
        sudo rm -f "$CLAUDE_KEY"
      fi
    else
      warning "Cannot reach downloads.claude.ai — skipping Claude Desktop repository."
    fi
  fi

  try "${APT[@]}" update
}

# ─────────────────────────────────────────────
# SYSTEM UPDATE
# ─────────────────────────────────────────────
update_system() {
  info "[SYSTEM] Updating system"
  try "${APT[@]}" update
  # full-upgrade is a superset of upgrade. --allow-downgrades lets the Mozilla
  # PPA Firefox replace the snap shim, whose '1:' epoch looks "newer" to apt.
  try "${APT[@]}" full-upgrade -y --allow-downgrades
}

# ─────────────────────────────────────────────
# CODECS — ubuntu-restricted-extras + libavcodec-extra + GPU VAAPI
# Equivalent to RPM Fusion's "Multimedia" group on Fedora.
# ─────────────────────────────────────────────
install_codecs() {
  info "[CODECS] Installing multimedia codecs"

  step "Pre-accepting Microsoft EULAs (so the install runs unattended)"
  echo "ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true" \
    | sudo debconf-set-selections
  echo "ttf-mscorefonts-installer msttcorefonts/present-mscorefonts-eula note" \
    | sudo debconf-set-selections

  step "Installing ubuntu-restricted-extras (codecs, MS fonts, lame, libavcodec-extra)"
  # ubuntu-restricted-extras is the canonical entry point: pulls in libavcodec-extra,
  # gstreamer1.0-libav, gstreamer1.0-plugins-ugly, ttf-mscorefonts-installer,
  # unrar, and the right GStreamer plugin set for the desktop.
  try "${APT_INSTALL[@]}" ubuntu-restricted-extras

  step "Installing what --no-install-recommends leaves out of restricted-extras"
  # libavcodec-extra   — full FFmpeg codecs (only a Recommends of restricted-extras)
  # gstreamer1.0-vaapi — VA-API bridge for GStreamer (hardware decode/encode)
  # ffmpeg             — full CLI binary (restricted-extras only pulls the libs)
  try "${APT_INSTALL[@]}" libavcodec-extra gstreamer1.0-vaapi ffmpeg

  step "Hardware video acceleration (VA-API/VDPAU)"
  local gpus
  gpus=$(list_gpus)
  # Whole words only: a bare 'ati' substring matches "Corporation"/"compatible".
  if grep -qiwE 'amd|ati|radeon' <<<"$gpus"; then
    step "AMD GPU detected — installing mesa VA-API/VDPAU drivers"
    # On Ubuntu the mesa-va-drivers / mesa-vdpau-drivers packages from main already
    # include H.264/H.265 support (no 'freeworld' split like on Fedora/RPM Fusion).
    try "${APT_INSTALL[@]}" mesa-va-drivers mesa-vdpau-drivers vainfo vdpauinfo
  fi

  if grep -qiw 'intel' <<<"$gpus"; then
    step "Intel GPU detected — installing intel-media-va-driver-non-free"
    # The 'non-free' variant (from multiverse) enables HEVC/VP9 decode on Gen9+ iGPUs.
    try "${APT_INSTALL[@]}" intel-media-va-driver-non-free i965-va-driver-shaders vainfo
  fi
}

# ─────────────────────────────────────────────
# APT PACKAGES
# Install EVERYTHING before removing anything
# to avoid breaking dependencies
# ─────────────────────────────────────────────
install_apt_packages() {
  info "[APT] Installing APT packages"

  install_codecs

  # Install in logical groups so a failure in one group doesn't silently
  # cascade and skip everything else. Each group has its own try().

  step "Base tools"
  try "${APT_INSTALL[@]}" \
    git wget curl fastfetch pipx papirus-icon-theme \
    build-essential dkms pciutils

  step "papirus-folders (sets Papirus folder colour)"
  # Not packaged for Ubuntu 26.04 (neither in the archive nor in the Papirus
  # PPA), so use the project's official installer.
  if command -v papirus-folders &>/dev/null; then
    ok "papirus-folders already installed."
  else
    local pf_dir
    pf_dir=$(mktemp -d)
    if curl -fsSL --max-time 30 https://raw.githubusercontent.com/PapirusDevelopmentTeam/papirus-folders/master/install.sh -o "$pf_dir/install.sh"; then
      try sh "$pf_dir/install.sh"
    else
      warning "Cannot reach GitHub — papirus-folders not installed (folders stay blue)."
    fi
    rm -rf "$pf_dir"
  fi

  step "Flatpak runtime + GNOME Software integration plugin"
  # flatpak provides the runtime; gnome-software-plugin-flatpak is what makes
  # Flatpak apps show up and update inside GNOME Software's UI.
  # Note: Ubuntu 26.04's App Center does not yet integrate Flatpak (planned for
  # later), but we install gnome-software in [GNOME apps] below, which does.
  try "${APT_INSTALL[@]}" flatpak gnome-software-plugin-flatpak

  step "Browsers (Chrome, Tor)"
  # Firefox is split into its own step below — installing it via apt requires
  # --allow-downgrades to swap the snap shim, and a single failure here would
  # otherwise abort the whole transaction and take Chrome down with it.
  install_url_deb google-chrome-stable \
    https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
  try "${APT_INSTALL[@]}" torbrowser-launcher

  step "Firefox (.deb from Mozilla Team PPA)"
  # Remove the snap FIRST to prevent profile conflicts — if both snap and .deb
  # coexist even briefly, Firefox corrupts its profile on first launch.
  if command -v snap &>/dev/null && snap list firefox &>/dev/null 2>&1; then
    step "Removing Firefox snap before installing .deb (prevents profile conflict)"
    # A running snap Firefox blocks removal — close it first.
    pkill -f '/snap/firefox/' 2>/dev/null && sleep 3
    try sudo snap remove --purge firefox
  fi
  # The PPA pin (priority 1001, set in add_repos) selects this version.
  # --allow-downgrades handles the snap shim's '1:' epoch.
  try "${APT_INSTALL[@]}" firefox

  step "Multimedia apps"
  try "${APT_INSTALL[@]}" \
    vlc audacity darktable handbrake easyeffects obs-studio

  step "EasyEffects / audio plugins (Calf, LSP, ZAM, MDA)"
  # --no-install-recommends would leave EasyEffects without its effect plugins.
  try "${APT_INSTALL[@]}" calf-plugins lsp-plugins-lv2 zam-plugins mda-lv2

  step "Graphics / 3D"
  try "${APT_INSTALL[@]}" \
    gimp inkscape blender

  step "Gaming"
  # Valve's official .deb (package steam-launcher). On Linux every Steam package
  # is a bootstrapper: the client itself (~300 MB) downloads on first launch.
  # Installed WITH recommends so the 32-bit libraries games need come along.
  if is_installed steam-launcher; then
    ok "Steam already installed (skipping)."
  else
    local steam_dir
    steam_dir=$(mktemp -d)
    chmod 755 "$steam_dir"
    if curl -fsSL --max-time 300 https://repo.steampowered.com/steam/archive/stable/steam_latest.deb \
         -o "$steam_dir/steam.deb"; then
      try "${APT[@]}" install -y "$steam_dir/steam.deb"
      note "Open Steam once to let it download the client (~300 MB)."
    else
      warning "Failed to download Steam .deb — skipping."
    fi
    rm -rf "$steam_dir"
  fi

  step "GNOME apps"
  # Note: Ptyxis is the default terminal on Ubuntu 26.04 — no need to install gnome-terminal.
  try "${APT_INSTALL[@]}" \
    gnome-tweaks baobab nautilus deja-dup gnome-boxes gnome-calculator \
    gnome-calendar gnome-snapshot gnome-characters gnome-connections \
    gnome-contacts simple-scan gnome-disk-utility gnome-text-editor \
    gnome-font-viewer gnome-color-manager gnome-clocks \
    gnome-logs evince loupe \
    gnome-software packagekit
    # packagekit is the APT backend for GNOME Software — without it, the store
    # only shows Flatpaks. Our --no-install-recommends flag would otherwise skip it.

  step "Utilities"
  try "${APT_INSTALL[@]}" \
    timeshift dreamchess lm-sensors drawing file-roller 7zip cpu-x dialect papers

  step "qBittorrent + Remmina"
  try "${APT_INSTALL[@]}" qbittorrent \
    remmina remmina-plugin-rdp remmina-plugin-vnc remmina-plugin-secret

  step "balenaEtcher (official .deb from GitHub)"
  install_github_deb balena-io/etcher balena-etcher 'balena-etcher_[0-9.]+_amd64\.deb'

  step "LACT — GPU control (official .deb)"
  # LACT publishes one .deb per Ubuntu release (…ubuntu-2604.deb). Prefer the
  # build for this release; on a release it doesn't build for yet (e.g. 26.10
  # or an interim), fall back to its newest Ubuntu build.
  local lact_asset
  if is_installed lact; then
    ok "lact already installed (skipping)."
  elif lact_asset=$(github_latest_asset ilya-zlobintsev/LACT \
         "lact-[0-9.]+-[0-9]+\.amd64\.ubuntu-${UBUNTU_VER//./}\.deb") \
    || lact_asset=$(github_latest_asset ilya-zlobintsev/LACT \
         'lact-[0-9.]+-[0-9]+\.amd64\.ubuntu-[0-9]{4}\.deb'); then
    [[ "$lact_asset" == *"ubuntu-${UBUNTU_VER//./}.deb" ]] \
      || note "No LACT build for Ubuntu ${UBUNTU_VER} yet — using $(basename "$lact_asset")."
    install_url_deb lact "https://github.com$lact_asset"
  else
    warning "Couldn't find a LACT .deb on github.com/ilya-zlobintsev/LACT — skipping."
  fi
  if is_installed lact; then
    try sudo systemctl enable --now lactd
  fi

  step "PXPlay — PlayStation Remote Play (AppImage, license required)"
  install_pxplay

  step "OpenLogi — Logitech HID++ config (official .deb from GitHub)"
  install_github_deb AprilNEA/OpenLogi openlogi 'openlogi-v[0-9.]+-linux-amd64\.deb'
  if is_installed openlogi; then
    try systemctl --user enable --now openlogi-agent.service
  fi

  # ── Epson L4160 ──
  # Epson's download links change every few weeks, so the official files are
  # kept in the repo (root or ./epson/), as downloaded from Epson's Download
  # Center (Linux Deb x64):
  #   epson-inkjet-printer-escpr_*_amd64.deb   (printer driver)
  #   epson-printer-utility_*_amd64.deb        (ink levels, nozzle check)
  #   epsonscan2-bundle-*.x86_64.deb.tar.gz    (Epson Scan2, extracted here)
  step "Epson L4160 — printer driver, Printer Utility, Epson Scan2"
  local epson_tmp f d scan_debs=()
  epson_tmp=$(mktemp -d)
  chmod 755 "$epson_tmp"
  for d in "$SCRIPT_DIR" "$SCRIPT_DIR/epson"; do
    for f in "$d"/epson-*.deb "$d"/epsonscan2*.deb; do
      [[ -f "$f" ]] && cp "$f" "$epson_tmp/"
    done
    for f in "$d"/epsonscan2*.tar.gz; do
      [[ -f "$f" ]] || continue
      tar -xzf "$f" -C "$epson_tmp" || warning "Couldn't extract $(basename "$f")."
    done
  done
  chmod -R a+rX "$epson_tmp"
  # Printer driver and Printer Utility: one apt call each.
  for f in "$epson_tmp"/epson-*.deb; do
    [[ -f "$f" ]] || continue
    step "$(basename "$f")"
    try "${APT_INSTALL[@]}" "$f"
  done
  # Epson Scan2: core + non-free plugin together (the plugin depends on core).
  while IFS= read -r -d '' f; do scan_debs+=("$f"); done \
    < <(find "$epson_tmp" -name 'epsonscan2*.deb' -print0)
  if ((${#scan_debs[@]})); then
    step "Epson Scan2 ($(( ${#scan_debs[@]} )) packages)"
    try "${APT_INSTALL[@]}" "${scan_debs[@]}"
  fi
  rm -rf "$epson_tmp"
  # No Epson driver file in the repo → Ubuntu's build of the same ESC/P-R driver.
  if ! is_installed epson-inkjet-printer-escpr; then
    try "${APT_INSTALL[@]}" printer-driver-escpr
  fi

  step "Deskflow (share mouse/keyboard across computers — Wayland native)"
  try "${APT_INSTALL[@]}" deskflow

  # ── Claude Desktop — official Anthropic .deb (Linux beta) ──
  step "Claude Desktop"
  if apt-cache show claude-desktop &>/dev/null; then
    # Installed WITH recommends on purpose: they bring qemu-system-x86, ovmf and
    # virtiofsd, which Cowork needs. --no-install-recommends would leave Cowork
    # reporting "Cowork requires QEMU".
    try "${APT[@]}" install -y claude-desktop
    # Cowork also needs /dev/vhost-vsock, which only kvm group members can open.
    try sudo usermod -aG kvm "$USER"
    note "Log out and back in for the kvm group (Cowork) to take effect."
  else
    warning "claude-desktop not found in apt (repo not added — see the [REPOS] step above). Re-run option [4]."
  fi

  # ── ChatGPT — official OpenAI .deb (Linux preview) ──
  # Fixed "latest" URL; the package registers OpenAI's signed apt repository,
  # so later updates arrive through apt.
  step "ChatGPT"
  local arch
  arch="$(dpkg --print-architecture)"
  install_url_deb chatgpt \
    "https://persistent.oaistatic.com/codex-app-prod/linux/deb/latest/chatgpt_${arch}.deb"

  # ── Discord — official .deb (no apt repo; Discord updates itself) ──
  step "Discord"
  install_url_deb discord "https://discord.com/api/download?platform=linux&format=deb"

  # ── NordVPN — official installer (handles repo + GPG + install) ──
  step "NordVPN"
  if command -v nordvpn &>/dev/null; then
    ok "NordVPN already installed (skipping)."
  else
    local nv_dir
    nv_dir=$(mktemp -d)
    if curl -fsSL --max-time 30 https://downloads.nordcdn.com/apps/linux/install.sh -o "$nv_dir/install.sh"; then
      step "Running official NordVPN installer (CLI + GUI)"
      # The installer calls apt without -y and stops at "Do you want to
      # continue? [Y/n]". Run it as root and feed it "y" answers; LC_ALL=C makes
      # apt accept "y" (a pt-BR apt only takes "S").
      # (< <(yes) instead of `yes |`: with pipefail, yes's SIGPIPE exit would
      # make a successful install look like a failure.)
      # shellcheck disable=SC2024  # stdin is just yes's output, no file permissions involved
      if sudo env LC_ALL=C sh "$nv_dir/install.sh" -p nordvpn-gui < <(yes); then
        try sudo systemctl enable --now nordvpnd
        try sudo usermod -aG nordvpn "$USER"
        ok "NordVPN installed. Log in with: nordvpn login"
        note "nordvpn group membership needs logout/reboot (or: newgrp nordvpn)."
      else
        warning "NordVPN installer failed."
      fi
    else
      warning "Cannot reach nordcdn.com — skipping NordVPN."
    fi
    rm -rf "$nv_dir"
  fi
}

# ─────────────────────────────────────────────
# FREEOFFICE
# Replaces LibreOffice (removed afterwards)
# ─────────────────────────────────────────────
install_freeoffice() {
  info "[FREEOFFICE] Installing FreeOffice 2024"

  if is_installed softmaker-freeoffice-2024; then
    ok "FreeOffice already installed (skipping)."
    return
  fi

  local fo_dir
  fo_dir=$(mktemp -d)
  if curl -fsSL --max-time 60 https://softmaker.net/down/install-softmaker-freeoffice-2024.sh \
       -o "$fo_dir/install.sh"; then
    step "Running official SoftMaker installer (also sets up apt repo for future updates)"
    # Strip Windows CR line endings the installer sometimes ships with — they
    # break bash parsing and make the install fail silently.
    tr -d '\r' < "$fo_dir/install.sh" > "$fo_dir/install-unix.sh"
    # stdin from /dev/null + noninteractive: otherwise the apt run inside the
    # installer touches the terminal under sudo's own pty and the kernel
    # suspends it (state "T") right after the package is installed.
    if sudo env DEBIAN_FRONTEND=noninteractive bash "$fo_dir/install-unix.sh" </dev/null; then
      ok "FreeOffice installed."
    else
      warning "FreeOffice installer failed."
    fi
  else
    warning "Cannot reach softmaker.net — skipping FreeOffice (re-run option [4] later)."
  fi
  rm -rf "$fo_dir"
}

# ─────────────────────────────────────────────
# FLATPAKS
# ─────────────────────────────────────────────
install_flatpaks() {
  info "[FLATPAK] Installing apps from Flathub"

  # Defensive: install_apt_packages already installs flatpak +
  # gnome-software-plugin-flatpak; this check only fires when the user runs
  # option [5] standalone without having run [1] or [4] first.
  if ! command -v flatpak &>/dev/null; then
    step "flatpak not found — installing it now"
    try "${APT_INSTALL[@]}" flatpak gnome-software-plugin-flatpak
  fi

  try flatpak remote-add --if-not-exists flathub \
    https://flathub.org/repo/flathub.flatpakrepo


  # One transaction resolves the shared runtimes once (much faster). If any
  # single ref fails, flatpak aborts the whole batch — then retry one by one
  # so one bad app doesn't block the rest.
  step "Installing ${#FLATPAK_IDS[@]} apps in one transaction"
  if ! flatpak install -y --noninteractive flathub "${FLATPAK_IDS[@]}"; then
    warning "Batch install failed — retrying apps one by one."
    for app in "${FLATPAK_IDS[@]}"; do
      step "$app"
      try flatpak install -y --noninteractive flathub "$app"
    done
  fi
}

# ─────────────────────────────────────────────
# CUDA TOOLKIT (driver-less)
# This script intentionally does NOT install the NVIDIA driver itself —
# Ubuntu already exposes that through:
#   • The "Install third-party software" checkbox during a fresh install
#   • Software & Updates → "Additional Drivers" tab (apt: software-properties-gtk)
#   • CLI: sudo ubuntu-drivers install
# This function only adds the FULL CUDA Toolkit (nvcc, cuBLAS, headers,
# samples) on top of an already-installed driver, for build-time workloads.
# ─────────────────────────────────────────────
install_cuda() {
  info "[CUDA] CUDA Toolkit installation"

  if ! list_gpus | grep -qi nvidia; then
    note "No NVIDIA GPU detected — skipping CUDA."
    return
  fi

  GPU_INFO="$(list_gpus | grep -i nvidia | head -1)"
  ok "NVIDIA GPU detected: $GPU_INFO"

  # Driver presence check — CUDA Toolkit needs the proprietary driver to be
  # useful, and our pin (below) blocks NVIDIA's own driver packages, so we
  # warn loudly if none is found.
  if ! dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -qE '^nvidia-driver-[0-9]+$'; then
    warning "No NVIDIA driver detected on this system."
    echo "  CUDA Toolkit needs the proprietary driver. Install it first via:"
    echo "    1. Software & Updates → 'Additional Drivers' tab"
    echo "       (run: sudo apt install software-properties-gtk if not present)"
    echo "    2. CLI:  sudo ubuntu-drivers install"
    echo "    3. The 'Install third-party software' checkbox during Ubuntu setup"
    echo
    read -rp "  Continue with CUDA install anyway? [y/N]: " NO_DRIVER_CONFIRM
    [[ "${NO_DRIVER_CONFIRM,,}" != "y" ]] && { warning "CUDA installation cancelled."; return; }
  else
    ok "NVIDIA driver present — proceeding."
  fi

  echo
  echo -e "${BOLD}── Full CUDA Toolkit (nvcc, cuBLAS, headers, samples) ──${NC}"
  echo "Note: an installed NVIDIA driver already provides CUDA RUNTIME support for"
  echo "apps (Blender, OBS, PyTorch wheels, etc.). This step adds the BUILD-time"
  echo "toolkit on top — only useful if you're compiling CUDA code."
  read -rp "  Add the official NVIDIA CUDA repo and install cuda-toolkit? [y/N]: " CUDA_CONFIRM
  if [[ "${CUDA_CONFIRM,,}" != "y" ]]; then
    ok "Skipped — driver-only CUDA support is sufficient for most applications."
    return
  fi

  # Build the distro tag that NVIDIA's repo expects, e.g. "ubuntu2604"
  DISTRO_TAG="ubuntu${UBUNTU_VER//./}"
  ARCH="$(dpkg --print-architecture)"
  case "$ARCH" in
    amd64)  CUDA_ARCH="x86_64" ;;
    arm64)  CUDA_ARCH="sbsa"   ;;
    *)      CUDA_ARCH=""       ;;
  esac

  if [[ -z "$CUDA_ARCH" ]]; then
    warning "Unsupported architecture for CUDA: $ARCH — skipping."
    return
  fi

  step "Adding NVIDIA CUDA repository for ${DISTRO_TAG} (${CUDA_ARCH})"
  local cuda_dir
  cuda_dir=$(mktemp -d)
  KEYRING_DEB="$cuda_dir/cuda-keyring.deb"
  if curl -fsSL --max-time 30 \
      "https://developer.download.nvidia.com/compute/cuda/repos/${DISTRO_TAG}/${CUDA_ARCH}/cuda-keyring_1.1-1_all.deb" \
      -o "$KEYRING_DEB"; then
    try sudo dpkg -i "$KEYRING_DEB"
    try "${APT[@]}" update

    step "Pinning Ubuntu's NVIDIA driver packages so the CUDA repo doesn't override them"
    # Without this pin, NVIDIA's repo can replace driver packages mid-upgrade
    # and leave a broken module. The pin keeps Ubuntu in charge of the driver
    # while NVIDIA only supplies cuda-toolkit and friends.
    sudo tee /etc/apt/preferences.d/cuda-pin-nvidia-driver > /dev/null <<'EOF'
Package: nvidia-driver-* nvidia-dkms-* nvidia-kernel-* libnvidia-* nvidia-utils-* nvidia-compute-utils-* xserver-xorg-video-nvidia-*
Pin: origin developer.download.nvidia.com
Pin-Priority: -1
EOF

    step "Installing cuda-toolkit (nvcc, libs, headers)"
    try "${APT_INSTALL[@]}" cuda-toolkit
    ok "CUDA Toolkit installed. Run 'nvcc --version' after rebooting."
  else
    warning "Failed to download cuda-keyring.deb — check that ${DISTRO_TAG} is published by NVIDIA yet."
  fi
  rm -rf "$cuda_dir"
}

# ─────────────────────────────────────────────
# GNOME EXTENSIONS
# ─────────────────────────────────────────────
install_gnome_extensions() {
  info "[EXTENSIONS] Installing GNOME extensions"

  export PATH="$HOME/.local/bin:$PATH"

  if ! command -v pipx &>/dev/null; then
    step "Installing pipx"
    try "${APT_INSTALL[@]}" pipx
    try pipx ensurepath
    export PATH="$HOME/.local/bin:$PATH"
  fi

  if ! command -v gext &>/dev/null; then
    step "Installing gnome-extensions-cli via pipx"
    try pipx install gnome-extensions-cli
    export PATH="$HOME/.local/bin:$PATH"
  fi

  # Ubuntu's built-in Tiling Assistant fights Tiling Shell over the same
  # shortcuts and edge snapping — disable it in favour of Tiling Shell.
  if gnome-extensions list 2>/dev/null | grep -q '^tiling-assistant@ubuntu.com$'; then
    step "Disabling Ubuntu Tiling Assistant in favor of Tiling Shell"
    try gnome-extensions disable tiling-assistant@ubuntu.com
  fi

  # Ubuntu's built-in AppIndicator — disable to let the upstream version take over.
  if gnome-extensions list 2>/dev/null | grep -q '^ubuntu-appindicators@ubuntu.com$'; then
    step "Disabling Ubuntu AppIndicators in favor of upstream"
    try gnome-extensions disable ubuntu-appindicators@ubuntu.com
  fi


  if command -v gext &>/dev/null; then
    for ext in "${EXTENSIONS[@]}"; do
      step "$ext"
      try gext install "$ext"
      try gext enable "$ext"
    done
    for ext in "${EXTENSIONS_DISABLED[@]}"; do
      step "$ext (installed, disabled)"
      try gext install "$ext"
      try gext disable "$ext"
    done
    ok "Extensions installed. Some may show errors until the next GNOME Shell update."
  else
    warning "gext not available. Install manually via Extension Manager:"
    printf '    - %s\n' "${EXTENSIONS[@]}" "${EXTENSIONS_DISABLED[@]}"
  fi
}

# ─────────────────────────────────────────────
# BLOATWARE REMOVAL
# Run AFTER installing everything to avoid
# breaking dependencies during installation
# ─────────────────────────────────────────────
remove_bloat() {
  info "[CLEANUP] Removing bloatware"

  # Backup the package list before removing anything (recovery aid)
  BACKUP_FILE="$HOME/ubuntu-y2k-packages-before-cleanup-$(date +%Y%m%d-%H%M%S).txt"
  step "Backing up current package list to $BACKUP_FILE"
  if dpkg-query -W -f='${Package}\n' 2>/dev/null | sort > "$BACKUP_FILE"; then
    ok "Backup saved (restore with: sudo apt-get install \$(cat $BACKUP_FILE))."
  else
    warning "Failed to write backup."
  fi

  step "Removing LibreOffice (replaced by FreeOffice)"
  purge_if_installed 'libreoffice*'

  step "Removing default GNOME media players (replaced by VLC)"
  # Ubuntu 26.04 ships Showtime + Decibels as new defaults. Keep cleanup compatible
  # with upgrades from 24.04/25.10 by also removing legacy Totem/Rhythmbox.
  # purge_if_installed silently skips packages that aren't there (e.g. Decibels
  # may not be in the archives yet, Cheese was removed from default installs).
  purge_if_installed \
    showtime \
    decibels \
    totem \
    totem-plugins \
    rhythmbox \
    rhythmbox-plugins \
    gnome-music

  step "Removing default photo/scanner apps replaced by Loupe / Simple Scan"
  purge_if_installed shotwell

  step "Removing default mail client (using Chrome/web mail)"
  purge_if_installed 'thunderbird*'

  step "Removing default torrent client (replaced by qBittorrent)"
  purge_if_installed 'transmission-*'

  step "Removing GNOME Extensions Manager apt app (replaced by Extension Manager Flatpak)"
  purge_if_installed gnome-shell-extension-prefs

  step "Removing Snap Store / App Center (keeping GNOME Software as default store)"
  # On Ubuntu 26.04 the App Center is delivered as a snap named 'snap-store'.
  # We keep gnome-software (installed in [GNOME apps]) as the unified store —
  # it now handles Flatpaks too via gnome-software-plugin-flatpak. snapd itself
  # stays installed in case any other snap is still in use.
  # SAFETY: only remove snap-store if gnome-software is already present —
  # otherwise we'd leave the system with no app store at all (matters if the
  # user runs option [3] standalone without having run [4] first).
  if ! is_installed gnome-software; then
    warning "gnome-software not installed — skipping snap-store removal to avoid"
    warning "leaving the system without any app store. Run option [4] first."
  elif command -v snap &>/dev/null && snap list snap-store &>/dev/null 2>&1; then
    try sudo snap remove --purge snap-store
  fi
  # Defensive: remove any apt-side shim if it exists under either name.
  purge_if_installed ubuntu-software

  step "Removing Firefox snap (replaced by the native .deb from Mozilla PPA)"
  # SAFETY: only remove the snap if the REAL .deb is installed — not just the
  # snap shim. The shim (package: firefox, version: 1:1snap1-*) is also an apt
  # package, so dpkg -s firefox returns 0 for both. We check the version string:
  # the shim always contains 'snap', the real .deb never does.
  # Without this check, a failed .deb install would cause us to remove the snap
  # and leave the user with no browser at all.
  FIREFOX_VER=$(dpkg-query -W -f='${Version}' firefox 2>/dev/null || true)
  if [[ -z "$FIREFOX_VER" ]] || [[ "$FIREFOX_VER" == *snap* ]]; then
    warning "Firefox .deb not installed (snap shim still active) — skipping snap"
    warning "removal to avoid losing the browser. Run option [4] first."
  elif command -v snap &>/dev/null && snap list firefox &>/dev/null 2>&1; then
    # A running snap Firefox blocks removal — close it first.
    pkill -f '/snap/firefox/' 2>/dev/null && sleep 3
    try sudo snap remove --purge firefox
  fi

  # NOTE: gnome-system-monitor is no longer installed by default on Ubuntu 26.04
  # (replaced upstream by Resources, which is now the apt default). Nothing to remove.

  step "Removing GNOME games"
  purge_if_installed \
    aisleriot \
    gnome-mahjongg \
    gnome-mines \
    gnome-sudoku \
    gnome-2048

  step "Removing unnecessary apps"
  purge_if_installed \
    cheese \
    gnome-tour \
    gnome-weather \
    gnome-maps \
    gnome-notes \
    foliate \
    paperboy \
    yelp \
    yelp-xsl \
    dconf-editor \
    htop

  step "Cleaning orphan dependencies"
  try "${APT[@]}" autoremove --purge -y
  try "${APT[@]}" autoclean -y

  ok "Cleanup complete."
}

# ─────────────────────────────────────────────
# VISUAL SETTINGS & DEFAULT APPS
# ─────────────────────────────────────────────
apply_settings() {
  info "[SETTINGS] Applying GNOME settings and default apps"

  # ── Appearance ──
  try gsettings set org.gnome.desktop.interface icon-theme         'Papirus'
  # Set Papirus folder colour to Yaru (Ubuntu's official orange accent)
  if command -v papirus-folders &>/dev/null; then
    try papirus-folders -C yaru
  fi
  try gsettings set org.gnome.desktop.interface color-scheme       'prefer-dark'
  try gsettings set org.gnome.desktop.interface clock-show-date    true
  try gsettings set org.gnome.desktop.interface clock-show-seconds true

  # ── Title bar buttons: add Minimize and Maximize (right side) ──
  try gsettings set org.gnome.desktop.wm.preferences button-layout 'appmenu:minimize,maximize,close'

  # ── Vitals extension — point to Resources (native Ubuntu 26.04 system monitor) ──
  step "Configuring Vitals monitor command → Resources"
  # Key 'monitor-cmd' (Vitals splits it on spaces and spawns it).
  # The Vitals schema lives inside the extension folder, not in the system
  # schema dir, so plain `gsettings` can't see it — point --schemadir at it.
  local vitals_schemas="$HOME/.local/share/gnome-shell/extensions/Vitals@CoreCoding.com/schemas"
  if [[ -d "$vitals_schemas" ]]; then
    try gsettings --schemadir "$vitals_schemas" \
      set org.gnome.shell.extensions.vitals monitor-cmd 'resources'
  else
    warning "Vitals not installed yet — run option [7], then [8]."
  fi

  # ── Ptyxis terminal — GNOME palette + Yaru orange prompt ──
  step "Setting Ptyxis palette to GNOME"
  PTYXIS_PROFILE=$(gsettings get org.gnome.Ptyxis default-profile-uuid 2>/dev/null | tr -d "'")
  if [[ -n "$PTYXIS_PROFILE" ]]; then
    try gsettings set "org.gnome.Ptyxis.Profile:/org/gnome/Ptyxis/Profiles/${PTYXIS_PROFILE}/" \
      palette 'gnome'
  else
    warning "Ptyxis profile not found — skipping palette configuration."
  fi

  # ── Desktop icons (DING — Desktop Icons NG) ──
  # Hide the Home folder shortcut on the desktop. Trash and other defaults stay.
  step "Hiding Home icon from the desktop"
  try gsettings set org.gnome.shell.extensions.ding show-home false

  # ── Ubuntu Dock layout — centered floating dock at the bottom ──
  # Ubuntu Dock is a fork of Dash to Dock and shares its schema, so the same
  # keys configure both. We don't replace the dock — we just reshape it:
  #   - dock-position=BOTTOM  → move from the default left side to the bottom
  #   - extend-height=false   → don't span the full screen edge; sit centered
  #     on the visible apps only (the Dash to Dock floating look)
  step "Configuring Ubuntu Dock (bottom, centered, not extended)"
  try gsettings set org.gnome.shell.extensions.dash-to-dock dock-position 'BOTTOM'
  try gsettings set org.gnome.shell.extensions.dash-to-dock extend-height false

  # ── Dock favorites (Chrome, Files, Text Editor, Terminal, Calculator) ──
  # Note: Ubuntu 26.04 ships Ptyxis as the default terminal (same as Fedora 41+).
  step "Setting dock shortcuts"
  try gsettings set org.gnome.shell favorite-apps \
    "['google-chrome.desktop', 'org.gnome.Nautilus.desktop', 'org.gnome.TextEditor.desktop', 'org.gnome.Ptyxis.desktop', 'org.gnome.Calculator.desktop']"

  # ── Default browser: Google Chrome ──
  step "Setting Google Chrome as default web browser"
  try xdg-settings set default-web-browser google-chrome.desktop

  # ── Default media player: VLC ──
  # One xdg-mime call sets every type in ~/.config/mimeapps.list, which GNOME
  # honours — no need for gio mime or editing the file by hand as well.
  step "Setting VLC as default audio and video player"
  if [[ -f /usr/share/applications/vlc.desktop ]]; then
    try xdg-mime default vlc.desktop \
      video/mp4 video/x-matroska video/webm video/avi video/quicktime \
      video/x-msvideo video/mpeg video/x-flv video/3gpp video/ogg \
      audio/mpeg audio/ogg audio/flac audio/x-wav audio/aac \
      audio/mp4 audio/x-m4a audio/opus audio/webm
    ok "VLC set as default for audio and video."
  else
    warning "VLC is not installed yet — re-run option [8] after option [4]."
  fi

  # ── Chrome: native Wayland + two-finger back/forward touchpad gestures ──
  # Flags go in a per-user copy of the launcher. (~/.config/chrome-flags.conf is
  # an Arch convention that Google's Chrome on Ubuntu ignores.)
  step "Configuring Chrome for Wayland touchpad gestures"
  DESKTOP_SRC="/usr/share/applications/google-chrome.desktop"
  DESKTOP_DEST="$HOME/.local/share/applications/google-chrome.desktop"
  mkdir -p "$HOME/.local/share/applications"
  if [[ -f "$DESKTOP_SRC" ]]; then
    cp "$DESKTOP_SRC" "$DESKTOP_DEST"
    sed -i 's|^Exec=/usr/bin/google-chrome-stable|& --ozone-platform=wayland --enable-features=TouchpadOverscrollHistoryNavigation|' "$DESKTOP_DEST"
    ok "Chrome configured for Wayland and touchpad gestures."
  else
    warning "google-chrome.desktop not found — Chrome may not be installed yet. Re-run option [8] after installing Chrome."
  fi

  # ── Tiling Shell — import custom layouts exported from Tiling Shell ──
  # Tiling Shell keeps its layouts as a JSON string in the 'layouts-json' key;
  # its export file is that same JSON array. Like Vitals, the schema lives in
  # the extension folder, so --schemadir is required.
  step "Importing Tiling Shell layouts from the repo"
  local ts_schemas="$HOME/.local/share/gnome-shell/extensions/tilingshell@ferrarodomenico.com/schemas"
  local ts_json
  if [[ ! -d "$ts_schemas" ]]; then
    warning "Tiling Shell not installed yet — run option [7], then [8]."
  elif ! gsettings --schemadir "$ts_schemas" list-keys org.gnome.shell.extensions.tilingshell 2>/dev/null \
         | grep -qx 'layouts-json'; then
    warning "This Tiling Shell version has no 'layouts-json' key — import the layouts manually in its settings."
  elif ts_json=$(curl -fsSL --max-time 30 \
         https://raw.githubusercontent.com/felipy2k/Ubuntu-Y2K/main/tilingshell-layouts.json) \
       && python3 -c 'import json,sys; d=json.load(sys.stdin); assert isinstance(d,list) and all("id" in l and "tiles" in l for l in d)' <<<"$ts_json" 2>/dev/null; then
    # Compact the JSON to one line before storing it as a string value.
    ts_json=$(python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), separators=(",",":")))' <<<"$ts_json")
    try gsettings --schemadir "$ts_schemas" set org.gnome.shell.extensions.tilingshell layouts-json "$ts_json"
    ok "Tiling Shell layouts imported."
  else
    warning "Couldn't download a valid tilingshell-layouts.json — layouts not imported."
  fi

  # ── Wallpaper ──
  step "Downloading and applying wallpaper"
  WALLPAPER_URL="https://raw.githubusercontent.com/felipy2k/Ubuntu-Y2K/main/Y2K_Wallpaper.jpeg"
  WALLPAPER_PATH="$HOME/Pictures/Y2K_Wallpaper.jpeg"
  mkdir -p "$HOME/Pictures"
  if curl -fsSL --max-time 60 "$WALLPAPER_URL" -o "$WALLPAPER_PATH"; then
    try gsettings set org.gnome.desktop.background picture-uri      "file://$WALLPAPER_PATH"
    try gsettings set org.gnome.desktop.background picture-uri-dark "file://$WALLPAPER_PATH"
    try gsettings set org.gnome.desktop.background picture-options  'zoom'
    ok "Wallpaper applied."
  else
    warning "Failed to download wallpaper. Check your connection."
  fi

  # ── Prompt — Yaru orange for user@host ──
  # \[\e[38;2;233;84;32m\] = #E95420 (Yaru orange) in 24-bit colour
  step "Setting Yaru orange prompt in .bashrc"
  # Guard uses '# Ubuntu-Y2K' which IS literally written to .bashrc — the old
  # 'YARU_PS1' guard was broken because the heredoc expands the variable.
  if ! grep -q '# Ubuntu-Y2K' "$HOME/.bashrc" 2>/dev/null; then
    cat >> "$HOME/.bashrc" <<'EOF'

# Ubuntu-Y2K — Yaru orange prompt (#E95420)
PS1='\[\e[38;2;233;84;32m\]\u@\h\[\e[0m\]:\[\e[34m\]\w\[\e[0m\]\$ '
EOF
    ok "Prompt set. Restart the terminal or run: source ~/.bashrc"
  else
    ok "Yaru prompt already set in .bashrc."
  fi

  # ── Cedilla fix for pt-BR (US-International keyboard) ──
  # Makes ' + c produce 'ç' instead of 'ć' in GTK/Qt apps. Applied system-wide
  # via /etc/environment so it survives reboots and applies to all users.
  step "Configuring cedilla for pt-BR keyboards"
  if ! grep -q '^GTK_IM_MODULE=cedilla' /etc/environment 2>/dev/null; then
    echo 'GTK_IM_MODULE=cedilla' | sudo tee -a /etc/environment > /dev/null
  fi
  if ! grep -q '^QT_IM_MODULE=cedilla' /etc/environment 2>/dev/null; then
    echo 'QT_IM_MODULE=cedilla' | sudo tee -a /etc/environment > /dev/null
  fi
  ok "Cedilla configured (takes effect after logout/reboot)."

  ok "Settings applied."
}

# Print the packages from "$@" that are NOT installed (one per line).
missing_pkgs() {
  local p
  for p in "$@"; do
    is_installed "$p" || echo "$p"
  done
}

# ─────────────────────────────────────────────
# FINAL VERIFICATION
# ─────────────────────────────────────────────
verify_final() {
  info "[VERIFICATION] Checking final system state"

  echo
  echo -e "${BOLD}── Packages that should have been REMOVED ──${NC}"
  local still=() p
  for p in "${BLOAT_CHECK[@]}"; do is_installed "$p" && still+=("$p"); done
  if dpkg-query -W -f='${Package}\n' 'libreoffice*' 'thunderbird*' 'transmission-*' 2>/dev/null | grep -q .; then
    still+=("libreoffice/thunderbird/transmission packages")
  fi
  if ((${#still[@]})); then warning "Still present: ${still[*]}"; else ok "No unwanted packages found."; fi

  echo
  echo -e "${BOLD}── Apps that should be installed ──${NC}"
  local missing
  missing=$(missing_pkgs "${APT_EXPECTED[@]}")
  if [[ -z "$missing" ]]; then ok "All ${#APT_EXPECTED[@]} expected packages installed."
  else warning "Missing: $(tr '\n' ' ' <<<"$missing")"; fi

  echo
  echo -e "${BOLD}── Default applications ──${NC}"
  BROWSER=$(xdg-settings get default-web-browser 2>/dev/null || echo "not set")
  echo "  Default browser : $BROWSER"
  VIDEO_DEFAULT=$(xdg-mime query default video/mp4 2>/dev/null || echo "not set")
  echo "  Default video   : $VIDEO_DEFAULT"
  AUDIO_DEFAULT=$(xdg-mime query default audio/mpeg 2>/dev/null || echo "not set")
  echo "  Default audio   : $AUDIO_DEFAULT"
  BUTTONS=$(gsettings get org.gnome.desktop.wm.preferences button-layout 2>/dev/null || echo "not set")
  echo "  Title bar btns  : $BUTTONS"
  if [[ "$BROWSER" == *"google-chrome"* ]]; then ok "Chrome is default browser."; else warning "Chrome is NOT the default browser."; fi
  if [[ "$VIDEO_DEFAULT" == *"vlc"* ]];     then ok "VLC is default video player."; else warning "VLC is NOT the default video player."; fi
  if [[ "$AUDIO_DEFAULT" == *"vlc"* ]];     then ok "VLC is default audio player."; else warning "VLC is NOT the default audio player."; fi
  if [[ "$BUTTONS" == *"minimize,maximize"* ]]; then ok "Minimize/Maximize buttons active."; else warning "Minimize/Maximize buttons not set."; fi

  echo
  echo -e "${BOLD}── Flatpaks ──${NC}"
  local fp_missing=() installed_fp
  installed_fp=$(flatpak list --app --columns=application 2>/dev/null)
  for p in "${FLATPAK_IDS[@]}"; do grep -qx "$p" <<<"$installed_fp" || fp_missing+=("$p"); done
  if ((${#fp_missing[@]})); then warning "Missing Flatpaks: ${fp_missing[*]}"
  else ok "All ${#FLATPAK_IDS[@]} Flatpaks installed."; fi

  echo
  echo -e "${BOLD}── PXPlay (AppImage) ──${NC}"
  if [[ -x "$HOME/Applications/PXPlay.AppImage" ]]; then
    ok "PXPlay installed in ~/Applications."
  else
    warning "PXPlay not installed."
  fi

  echo
  echo -e "${BOLD}── Epson L4160 ──${NC}"
  if is_installed epson-inkjet-printer-escpr || is_installed printer-driver-escpr; then
    ok "ESC/P-R printer driver installed."
  else warning "ESC/P-R printer driver not installed."; fi
  if is_installed epson-printer-utility; then ok "Epson Printer Utility installed."
  else warning "Epson Printer Utility not installed (file missing from the repo?)."; fi
  if is_installed epsonscan2; then ok "Epson Scan2 installed."
  else warning "Epson Scan2 not installed (add its .deb files to the repo)."; fi

  echo
  echo -e "${BOLD}── NVIDIA GPU ──${NC}"
  if list_gpus | grep -qi nvidia; then
    if dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -qE '^nvidia-driver-[0-9]+$|^nvidia-dkms-[0-9]+$'; then
      ok "NVIDIA driver installed."
      nvidia-smi 2>/dev/null | head -4 || warning "nvidia-smi not available (reboot to load the module)."
      if command -v nvcc &>/dev/null; then
        ok "Full CUDA Toolkit present: $(nvcc --version | grep release)"
      else
        echo "  ℹ CUDA Toolkit (nvcc) not installed — driver-only CUDA support active."
      fi
    else
      warning "NVIDIA GPU detected but driver NOT installed."
      echo "  Install via: Software & Updates → Additional Drivers, or:"
      echo "    sudo ubuntu-drivers install"
    fi
  else
    ok "No NVIDIA GPU (no driver needed)."
  fi

  echo
  echo -e "${BOLD}── GNOME Extensions ──${NC}"
  if command -v gnome-extensions &>/dev/null; then
    gnome-extensions list --enabled 2>/dev/null || true
  else
    warning "gnome-extensions not available."
  fi
}

# ─────────────────────────────────────────────
# RUN EVERYTHING
# Correct order: install everything → remove bloat
# ─────────────────────────────────────────────
run_all() {
  echo
  echo -e "${YELLOW}This will run all steps in the correct order.${NC}"
  echo -e "${CYAN}Order: repos → update → APT pkgs → FreeOffice → Flatpaks → CUDA → Extensions → Remove bloat → Settings${NC}"
  echo

  # Disk space check — full install needs roughly 15+ GB free
  AVAIL_GB=$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc '0-9')
  if [[ -n "$AVAIL_GB" ]]; then
    echo -e "${BOLD}Free space on /: ${AVAIL_GB} GB${NC}"
    if [[ "$AVAIL_GB" -lt 15 ]]; then
      warning "Less than 15 GB free — full install may run out of space (Steam + Blender + CUDA can easily exceed this)."
      read -rp "Continue anyway? [y/N]: " DISK_CONFIRM
      [[ "${DISK_CONFIRM,,}" != "y" ]] && { warning "Cancelled."; return; }
    fi
  fi

  read -rp "Confirm? [y/N]: " CONFIRM
  [[ "${CONFIRM,,}" != "y" ]] && { warning "Cancelled."; return; }

  # Reset warning counter for clean final summary
  WARN_COUNT=0

  add_repos
  update_system
  install_apt_packages  # Installs everything (including codecs)
  install_freeoffice    # FreeOffice before removing LibreOffice
  install_flatpaks
  install_cuda          # CUDA Toolkit only — driver is user's responsibility
  install_gnome_extensions
  remove_bloat          # Removes LibreOffice and bloat AFTER installing everything
  apply_settings        # Visual settings + default apps
  verify_final

  echo
  echo -e "${BOLD}════════════════════════════════════════${NC}"
  echo -e "${BOLD}   SETUP SUMMARY${NC}"
  echo -e "${BOLD}════════════════════════════════════════${NC}"
  if [[ "$WARN_COUNT" -eq 0 ]]; then
    ok "Setup complete with no warnings!"
  else
    warning "Setup complete with $WARN_COUNT warning(s) — review the log above."
  fi
  echo "  Full log saved to: $LOG_FILE"
  echo -e "${YELLOW}⚠ Reboot the system to activate all drivers and settings.${NC}"
}

# ─────────────────────────────────────────────
# MAIN LOOP
# ─────────────────────────────────────────────
while true; do
  show_menu

  case "$CHOICE" in
    1) run_all ;;
    2) add_repos; update_system ;;
    3) remove_bloat ;;
    4) add_repos; install_apt_packages; install_freeoffice ;;
    5) install_flatpaks ;;
    6) install_cuda ;;
    7) install_gnome_extensions ;;
    8) apply_settings ;;
    9) verify_final ;;
    0) echo "Exiting."; exit 0 ;;
    r|R) echo "Rebooting..."; cleanup_run; sudo reboot; exit 0 ;;
    *) warning "Invalid option." ;;
  esac

  echo
  read -rp "Press ENTER to return to the menu..." _
done
