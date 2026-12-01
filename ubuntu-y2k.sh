#!/usr/bin/env bash

set -uo pipefail

SCRIPT_VERSION="2026.12.01-r13"
if [[ "${1:-}" == --version ]]; then
  printf 'Ubuntu Y2K %s\n' "$SCRIPT_VERSION"
  exit 0
fi

LOG_FILE=""
start_log() {
  [[ -z "$LOG_FILE" ]] || return 0
  LOG_FILE=$(mktemp "$HOME/ubuntu-y2k-$(date +%Y%m%d-%H%M%S)-XXXXXX.log") || return 1
  exec {original_stdout}>&1 {original_stderr}>&2
  exec > >(trap '' INT TERM; exec tee -i -a "$LOG_FILE") 2>&1
  printf 'Ubuntu Y2K %s | Log: %s\n' "$SCRIPT_VERSION" "$LOG_FILE"
}

RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
BLUE='\033[1;94m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "\n${GREEN}▶ $*${NC}"; }
step()    { echo -e "  ${CYAN}→ $*${NC}"; }
note()    { echo -e "  ${CYAN}ℹ $*${NC}"; }
warning() { echo -e "  ${YELLOW}⚠ $*${NC}"; ((WARN_COUNT++)) || true; }
fail()    { echo -e "${RED}✗ $*${NC}"; }
ok()      { echo -e "  ${GREEN}✓ $*${NC}"; }

# Counter to summarize warnings at the end
WARN_COUNT=0

# Robust try() — runs a command, logs a warning if it fails, and always
# returns 0 for ordinary failures. Cancellation (130/143) stops the script.
# NOTE: the script intentionally does NOT use `set -e`. The previous local
# `set +e / set -e` toggle was removed because it left `-e` ENABLED after
# every try() call, which could silently abort the script on the next
# unguarded command. With no global `-e`, the toggle was unnecessary.
try() {
  "$@"
  local rc=$?
  case "$rc" in
    130) handle_signal INT 130 ;;
    143) handle_signal TERM 143 ;;
  esac
  if [[ $rc -ne 0 ]]; then
    warning "Failed (exit $rc), continuing: $*"
  fi
  return 0
}

# ─────────────────────────────────────────────
# SUDO KEEPALIVE
# Validate sudo once and keep the timestamp fresh in the background so long
# install steps never pause to ask for the password again. Started lazily,
# only when a privileged action is actually chosen.
# ─────────────────────────────────────────────
SUDO_KEEPALIVE_PID=""
ensure_sudo() {
  if ! sudo -v; then
    fail "sudo authentication failed."
    return 1
  fi
  if [[ -z "$SUDO_KEEPALIVE_PID" ]]; then
    ( while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null; sleep 60; done ) &>/dev/null &
    SUDO_KEEPALIVE_PID=$!
  fi
  return 0
}

cleanup() {
  [[ -n "${SUDO_KEEPALIVE_PID:-}" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null
  return 0
}
handle_signal() {
  local signal="$1" status="$2"
  # A second Ctrl+C must not interrupt cancellation reporting or EXIT cleanup.
  trap '' INT TERM
  printf '\nInstallation cancelled (%s). No further stages will run. Log: %s\n' "$signal" "$LOG_FILE" >&2
  exit "$status"
}
trap cleanup EXIT
trap 'handle_signal INT 130' INT
trap 'handle_signal TERM 143' TERM

# ─────────────────────────────────────────────
# GRAPHICAL SESSION DETECTION
# gsettings, dconf and `gext enable` all require a running user D-Bus session.
# Running over SSH or a bare TTY would otherwise produce a flood of confusing
# errors, so the visual steps are skipped (with a clear message) in that case.
# ─────────────────────────────────────────────
has_gui_session() {
  local desktop="${XDG_CURRENT_DESKTOP:-}"
  [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]] &&
    [[ "${desktop,,}" == *gnome* ]] &&
    { [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] || [[ -S "/run/user/${UID}/bus" ]]; }
}

if [[ "$EUID" -eq 0 ]]; then
  fail "Do not run as root. Run as a regular user."
  exit 1
fi

. /etc/os-release
[[ "$ID" == ubuntu && ( "$VERSION_ID" == 26.04 || "$VERSION_ID" == 26.10 ) ]] || { fail "Requer Ubuntu 26.04 ou 26.10."; exit 1; }
gpu_devices_from_sysfs() {
  local path class vendor device seen=0
  local -a records=()
  for path in /sys/bus/pci/devices/*; do
    [[ -d "$path" ]] || continue
    read -r class < "$path/class" || return 1
    seen=1
    [[ "${class,,}" == 0x03* ]] || continue
    read -r vendor < "$path/vendor" || return 1
    read -r device < "$path/device" || return 1
    records+=("${path##*/} ${class:2:4}: ${vendor:2}:${device:2}")
  done
  [[ "$seen" -eq 1 ]] || return 1
  if [[ ${#records[@]} -gt 0 ]]; then
    printf '%s\n' "${records[@],,}"
  fi
  return 0
}

gpu_devices() {
  local devices
  if command -v lspci >/dev/null && devices=$(LC_ALL=C lspci -Dn); then
    awk '$2 ~ /^03[[:xdigit:]][[:xdigit:]]:$/ {print tolower($0)}' <<< "$devices"
    return 0
  fi
  # PCI sysfs does not require pciutils or an installed NVIDIA driver.
  gpu_devices_from_sysfs
}

gpu_vendor_present() {
  awk -v vendor="$1" '$3 ~ ("^" vendor ":") {found=1} END {exit !found}' <<< "$GPU_DEVICES"
}

FLATPAK_IDS=(
    io.github.bytezz.IPLookup
    # System utilities
    com.mattjakeman.ExtensionManager        # GNOME Extension Manager
    net.nokyan.Resources                    # Resource monitor
    com.github.tchx84.Flatseal              # Flatpak permissions manager
    com.github.ADBeveridge.Raider           # File Shredder
    org.localsend.localsend_app             # LocalSend (LAN file sharing)
    io.gitlab.adhami3310.Converter          # Switcheroo (image format converter)
    io.podman_desktop.PodmanDesktop         # Podman Desktop (container management)

    it.mijorus.gearlever                    # AppImage manager

    # Multimedia
    org.shotcut.Shotcut                     # Video editor
    org.gnome.gitlab.YaLTeR.VideoTrimmer    # Video trimmer
    net.fasterland.converseen               # Batch image converter

    net.krafting.Playlifin                  # Jellyfin music client

    # Productivity / Creativity
    org.gimp.GIMP                          # GIMP (PhotoGIMP customization is separate)
    org.freecad.FreeCAD                     # 3D CAD
    org.upscayl.Upscayl                     # AI image upscaler
    io.github.nokse22.Exhibit               # 3D model viewer

    # Entertainment / Sound / Other
    org.telegram.desktop                   # Telegram
    com.discordapp.Discord                  # Discord
    com.rafaelmardojai.Blanket              # Ambient sounds
    de.haeckerfelix.Shortwave               # Internet radio
    org.gnome.Podcasts                      # Podcasts
    nl.hjdskes.gcolor3                      # Color picker
    com.vixalien.sticky                     # Sticky Notes
    com.jeffser.Alpaca                      # Alpaca (local LLM)
)

EXTENSIONS=(
    AlphabeticalAppGrid@stuarthayhurst                  # Alphabetical App Grid
    ubuntu-appindicators@ubuntu.com              # AppIndicator (system tray support)
    blur-my-shell@aunetx                                # Blur my Shell (blur panel, dash, overview)
    BringOutSubmenuOfPowerOffLogoutButton@pratap.fastmail.fm  # Bring Out Submenu Of Power Off Button
    caffeine@patapon.info                               # Caffeine (prevent suspend)
    clipboard-indicator@tudmotu.com                     # Clipboard Indicator (clipboard manager)
    ubuntu-dock@ubuntu.com                       # Dash to Dock
    gsconnect@andyholmes.github.io                      # GSConnect (KDE Connect for GNOME)
    tilingshell@ferrarodomenico.com                     # Tiling Shell
    Vitals@CoreCoding.com                               # Vitals (CPU/RAM/temp/network monitor in panel)
)

extension_installed() {
  [[ -f "${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$1/metadata.json" ||
     -f "/usr/share/gnome-shell/extensions/$1/metadata.json" ]]
}

install_gnome_extensions() {
  info "[EXTENSIONS] Installing GNOME extensions"
  local ext warnings_before=$WARN_COUNT

  if ! has_gui_session; then
    warning "No graphical session detected (no D-Bus session bus)."
    warning "GNOME extensions need a running GNOME session to install and enable."
    warning "Execute em uma sessão GNOME para configurar as extensões."
    return 1
  fi

  export PATH="$HOME/.local/bin:$PATH"

  if ! command -v gext &>/dev/null; then
    step "Installing gnome-extensions-cli via pipx"
    if ! command -v pipx >/dev/null; then
      ensure_sudo && apt_install pipx || return 1
    fi
    pipx install gnome-extensions-cli || { warning "Could not install extension manager CLI."; return 1; }
    export PATH="$HOME/.local/bin:$PATH"
  fi


  if command -v gext &>/dev/null; then
    local extension_failures=0
    for ext in "${EXTENSIONS[@]}"; do
      ext="${ext%%#*}"
      ext="${ext//[[:space:]]/}"
      [[ -z "$ext" ]] && continue
      step "$ext"
      if extension_installed "$ext" || { gext install "$ext" && extension_installed "$ext"; }; then
        ok "$ext installation confirmed."
        try gext enable "$ext"
      else
        warning "$ext installation failed. See $LOG_FILE"
        extension_failures=$((extension_failures + 1))
      fi
    done
    if [[ "$extension_failures" -eq 0 ]]; then
      ok "All requested extensions are installed."
    else
      warning "$extension_failures extension(s) failed to install."
    fi
    note "Log out and back in (or reboot) to activate them — on Wayland, GNOME Shell does not reload extensions live."
    note "Some extensions may need a compatibility update before they load on GNOME 50."
  else
    warning "gext not available. Install manually via Extension Manager."
    echo "  Required extensions:"
    printf '    - %s\n' "${EXTENSIONS[@]}"
  fi
  [[ "$WARN_COUNT" -eq "$warnings_before" ]]
}

# ─────────────────────────────────────────────
configure_chrome_launcher() {
  local source="$1" destination="$2" temporary
  [[ -f "$source" ]] || { warning "Chrome launcher not found."; return 1; }
  mkdir -p "${destination%/*}" || return 1
  # Keep user customizations and modify only Chrome Exec entries.
  [[ ! -f "$destination" ]] || source="$destination"
  if ! grep -qE '^Exec=/usr/bin/google-chrome-stable([[:space:]]|$)' "$source"; then
    warning "Custom Chrome launcher uses an unexpected executable; keeping it unchanged."
    return 1
  fi
  temporary=$(mktemp "${destination}.XXXXXX") || return 1
  if ! awk '
    /^Exec=\/usr\/bin\/google-chrome-stable([[:space:]]|$)/ {
      if ($0 !~ /--ozone-platform=/)
        sub(/^Exec=\/usr\/bin\/google-chrome-stable/, "& --ozone-platform=wayland")
      if ($0 !~ /TouchpadOverscrollHistoryNavigation/) {
        if (match($0, /--enable-features=[^[:space:]]+/))
          $0=substr($0,1,RSTART+RLENGTH-1) ",TouchpadOverscrollHistoryNavigation" substr($0,RSTART+RLENGTH)
        else
          sub(/^Exec=\/usr\/bin\/google-chrome-stable/, "& --enable-features=TouchpadOverscrollHistoryNavigation")
      }
    }
    {print}
  ' "$source" > "$temporary"; then
    rm -f -- "$temporary"
    return 1
  fi
  if [[ -f "$destination" ]] && ! cmp -s "$temporary" "$destination"; then
    cp -p -- "$destination" "${destination}.backup-$(date +%Y%m%d-%H%M%S)" || {
      rm -f -- "$temporary"; return 1;
    }
  fi
  if ! chmod 644 "$temporary" || ! mv -f -- "$temporary" "$destination"; then
    rm -f -- "$temporary"
    return 1
  fi
}

set_media_defaults() {
  local mime actual failures=0
  for mime in "$@"; do
    # Native tools preserve unrelated Added/Removed Associations sections.
    xdg-mime default vlc.desktop "$mime" || true
    gio mime "$mime" vlc.desktop >/dev/null 2>&1 || true
    actual=$(xdg-mime query default "$mime") || actual=""
    if [[ "$actual" != vlc.desktop ]]; then
      warning "Could not confirm VLC as the default for $mime."
      failures=$((failures + 1))
    fi
  done
  [[ "$failures" -eq 0 ]]
}

apply_settings() {
  info "[SETTINGS] Applying GNOME settings and default apps"
  local warnings_before=$WARN_COUNT wallpaper_tmp
  local DESKTOP_SRC DESKTOP_DEST WALLPAPER_URL WALLPAPER_PATH
  local -a MEDIA_TYPES
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"

  if ! has_gui_session; then
    warning "No graphical session detected (no D-Bus session bus)."
    warning "Visual settings rely on gsettings/gio and must run inside your GNOME session."
    warning "Execute em uma sessão GNOME para aplicar o visual."
    return 1
  fi

  # ── Appearance ──
  try gsettings set org.gnome.desktop.interface icon-theme         'Papirus'
  try gsettings set org.gnome.desktop.interface color-scheme       'prefer-dark'
  try gsettings set org.gnome.desktop.interface clock-show-date    true
  try gsettings set org.gnome.desktop.interface clock-show-seconds true

  # ── Title bar buttons: add Minimize and Maximize (right side) ──
  try gsettings set org.gnome.desktop.wm.preferences button-layout 'appmenu:minimize,maximize,close'

  # ── Dock favorites (Chrome, Files, Text Editor, Terminal, Calculator) ──
  # The App Grid button is always shown automatically by Dash to Dock — no config needed
  step "Setting dock shortcuts"
  try gsettings set org.gnome.shell favorite-apps \
    "['google-chrome.desktop', 'org.gnome.Nautilus.desktop', 'org.gnome.TextEditor.desktop', 'org.gnome.Ptyxis.desktop', 'org.gnome.Calculator.desktop']"

  # ── Default browser: Google Chrome ──
  step "Setting Google Chrome as default web browser"
  if [[ -f /usr/share/applications/google-chrome.desktop ]]; then
    try xdg-settings set default-web-browser google-chrome.desktop
  else
    warning "Chrome is absent; keeping the current default browser."
  fi

  # ── Default media player: VLC ──
  step "Setting VLC as default audio and video player"

  if [[ ! -f /usr/share/applications/vlc.desktop ]]; then
    warning "VLC is not installed yet — skipping default media player setup."
    warning "Instale o VLC para configurar as associações de mídia."
  else
    MEDIA_TYPES=(
    video/mp4
    video/x-matroska
    video/webm
    video/avi
    video/quicktime
    video/x-msvideo
    video/mpeg
    video/x-flv
    video/3gpp
    video/ogg
    audio/mpeg
    audio/ogg
    audio/flac
    audio/x-wav
    audio/aac
    audio/mp4
    audio/x-m4a
    audio/opus
    audio/webm
  )

  if set_media_defaults "${MEDIA_TYPES[@]}"; then
    ok "VLC defaults confirmed for the requested media types."
  fi
  fi

  # Apply Wayland flags only in a Wayland session. Preserve existing launchers.
  if [[ "${XDG_SESSION_TYPE:-}" == wayland || -n "${WAYLAND_DISPLAY:-}" ]]; then
    step "Configuring Chrome for Wayland touchpad gestures"
    DESKTOP_SRC="/usr/share/applications/google-chrome.desktop"
    DESKTOP_DEST="$data_home/applications/google-chrome.desktop"
    if configure_chrome_launcher "$DESKTOP_SRC" "$DESKTOP_DEST"; then
      ok "Chrome launcher configured; existing arguments preserved."
    else
      warning "Chrome launcher configuration was not completed."
    fi
  fi

  # ── Wallpaper ──
  step "Downloading and applying wallpaper"
  WALLPAPER_URL="https://raw.githubusercontent.com/felipy2k/Ubuntu-Y2K/main/Y2K_Wallpaper.jpeg"
  WALLPAPER_PATH="$HOME/Pictures/Y2K_Wallpaper.jpeg"
  if mkdir -p "$HOME/Pictures" && wallpaper_tmp=$(mktemp "$HOME/Pictures/.y2k-wallpaper.XXXXXX"); then
    if curl --proto '=https' --proto-redir '=https' -fL --retry 2 \
        --connect-timeout 15 --max-time 180 "$WALLPAPER_URL" -o "$wallpaper_tmp" &&
        [[ -s "$wallpaper_tmp" ]] && mv -f -- "$wallpaper_tmp" "$WALLPAPER_PATH"; then
      if gsettings set org.gnome.desktop.background picture-uri "file://$WALLPAPER_PATH" &&
         gsettings set org.gnome.desktop.background picture-uri-dark "file://$WALLPAPER_PATH" &&
         gsettings set org.gnome.desktop.background picture-options zoom; then
        ok "Wallpaper applied."
      else
        warning "Wallpaper downloaded, but desktop settings could not be applied."
      fi
    else
      rm -f -- "$wallpaper_tmp"
      warning "Wallpaper download failed; previous image preserved."
    fi
  else
    warning "Cannot create the wallpaper download file."
  fi

  if [[ "$WARN_COUNT" -eq "$warnings_before" ]]; then
    ok "Settings applied."
  else
    warning "Some settings could not be applied; review the messages above."
    return 1
  fi
}
apt_install() { sudo apt-get -o DPkg::Lock::Timeout=120 --no-remove install "$@"; }
installed() { [[ $(dpkg-query -W -f='${Status}' "$1" 2>/dev/null) == 'install ok installed' ]]; }
refresh() { sudo apt-get -o APT::Update::Error-Mode=any update; }
update_system() { refresh && sudo apt-get -o DPkg::Lock::Timeout=120 upgrade; }
apps() {
  if [[ ${1:-} != --indexes-current ]]; then
    refresh || return 1
  fi
  apt_install software-properties-common curl || return 1
  sudo add-apt-repository -y universe && sudo add-apt-repository -y multiverse && refresh || return 1
  local p

  for p in "${packages[@]}"; do
    installed "$p" || try apt_install -y "$p"
  done
  if GPU_DEVICES=$(gpu_devices); then
    if gpu_vendor_present 1002; then try apt_install mesa-va-drivers; fi
    if gpu_vendor_present 8086; then try apt_install intel-media-va-driver; fi
  fi
}
flatpaks() {
  command -v flatpak >/dev/null || apt_install flatpak || return 1
  flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || return 1
  local app
  for app in "${FLATPAK_IDS[@]}" com.usebottles.bottles org.gnome.Connections; do
    flatpak info --system "$app" >/dev/null 2>&1 || flatpak info --user "$app" >/dev/null 2>&1 || try flatpak install --user -y flathub "$app"
  done
  user_apps
}
cleanup_apps() {
  local -a targets=()
  local p
  if installed vlc; then
    for p in rhythmbox totem gnome-music; do installed "$p" && targets+=("$p"); done
  fi
  if installed softmaker-freeoffice-2024; then
    for p in libreoffice-writer libreoffice-calc libreoffice-impress; do installed "$p" && targets+=("$p"); done
  fi
  if (( ${#targets[@]} )); then sudo apt-get remove "${targets[@]}"; fi
}
desktop() {
  has_gui_session || { note "Abra pelo terminal do GNOME."; return 1; }
  local warnings_before=$WARN_COUNT settings_status=0
  apply_settings || settings_status=$?
  try gsettings set org.gnome.shell.extensions.dash-to-dock dock-position BOTTOM
  try gsettings set org.gnome.shell.extensions.dash-to-dock extend-height false
  # DING draws desktop icons, including mounted volumes and personal files.
  # Disabling it leaves the files accessible through Nautilus.
  local extensions
  extensions=$(gnome-extensions list) || return 1
  if grep -Fxq 'ding@rastersoft.com' <<< "$extensions"; then
    try gnome-extensions disable ding@rastersoft.com
  fi
  if grep -Fxq 'ubuntu-dock@ubuntu.com' <<< "$extensions"; then
    try gnome-extensions enable ubuntu-dock@ubuntu.com
  fi
  (( settings_status == 0 && WARN_COUNT == warnings_before ))
}
vendor_deb() (
  local package="$1" url="$2" work file
  installed "$package" && return 0
  work=$(mktemp -d) || return 1
  trap 'rm -rf -- "$work"' EXIT
  file="$work/package.deb"
  curl --proto '=https' --proto-redir '=https' -fL --retry 2 "$url" -o "$file" &&
    [[ $(dpkg-deb -f "$file" Package) == "$package" ]] &&
    [[ $(dpkg-deb -f "$file" Architecture) == "$(dpkg --print-architecture)" || $(dpkg-deb -f "$file" Architecture) == all ]] &&
    apt_install -y "$file" && installed "$package"
)
vendor_script() (
  local package="$1" url="$2" file
  shift 2
  installed "$package" && return 0
  file=$(mktemp) || return 1
  trap 'rm -f -- "$file"' EXIT
  curl --proto '=https' --proto-redir '=https' -fL --retry 2 "$url" -o "$file" || return 1
  step "Installing $package"
  # Let interactive vendor installers and their APT children use the original terminal.
  if [[ -t 0 && -t ${original_stdout:-1} && -t ${original_stderr:-2} ]]; then
    sudo bash "$file" "$@" >&"${original_stdout:-1}" 2>&"${original_stderr:-2}" || return $?
  else
    sudo bash "$file" "$@" || return $?
  fi
  installed "$package"
)
release_deb() {
  local package="$1" repo="$2" arch url
  installed "$package" && return 0
  arch=$(dpkg --print-architecture) || return 1
  url=$(curl -fsSL --retry 2 "https://api.github.com/repos/$repo/releases/latest" |
    python3 -c 'import json,sys
arch=sys.argv[1]
aliases={"amd64":("amd64","x86_64"),"arm64":("arm64","aarch64")}.get(arch,(arch,))
all_assets=json.load(sys.stdin)["assets"]
assets=[a for a in all_assets if a["name"].lower().endswith(".deb") and any(t in a["name"].lower() for t in aliases) and "debug" not in a["name"].lower()]
if not assets and sys.argv[2]=="moonfin":
    assets=[a for a in all_assets if a["name"].startswith("Moonfin_Linux_v") and a["name"].endswith(".deb")]
if len(assets)!=1: sys.exit("No unique DEB for "+arch)
print(assets[0]["browser_download_url"])' "$arch" "$package") || return 1
  vendor_deb "$package" "$url"
}
user_apps() {
  local dest="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  mkdir -p "$dest" || return 1
  cat > "$dest/ubuntu-y2k-drive.desktop" <<'ENTRY'
[Desktop Entry]
Type=Application
Name=Google Drive
Icon=web-browser
Exec=xdg-open https://drive.google.com/
Categories=Network;
ENTRY
  if ! [[ -d "$HOME/.var/app/org.gimp.GIMP/config/GIMP" ]]; then
    note "PhotoGIMP: abra e feche o GIMP uma vez e repita a opção 5 para aplicar o perfil."
    return 0
  fi
  local answer
  read -rp 'Aplicar o perfil PhotoGIMP ao GIMP atual? [s/N] ' answer || return 1
  if [[ ${answer,,} == s ]]; then
    ( work=$(mktemp -d) || exit 1
      trap 'rm -rf -- "$work"' EXIT
      git clone --depth 1 https://github.com/Diolinux/PhotoGIMP.git "$work/profile" &&
        cd "$work/profile" && bash install.sh )
  fi
}
vendor_debs() {
  local arch
  arch=$(dpkg --print-architecture) || return 1
  try vendor_deb google-chrome-stable "https://dl.google.com/linux/direct/google-chrome-stable_current_${arch}.deb"
  try vendor_deb chatgpt "https://persistent.oaistatic.com/codex-app-prod/linux/deb/latest/chatgpt_${arch}.deb"
  try release_deb openlogi AprilNEA/OpenLogi
  try release_deb balena-etcher balena-io/etcher
  try vendor_script softmaker-freeoffice-2024 https://softmaker.net/down/install-softmaker-freeoffice-2024.sh
  try vendor_script nordvpn-gui https://downloads.nordcdn.com/apps/linux/install.sh -p nordvpn-gui
  if installed nordvpn; then try sudo usermod -aG nordvpn "$(id -un)"; fi
  try release_deb moonfin Moonfin-Client/Moonfin-Core
  try release_deb distroav DistroAV/DistroAV
}
packages=(
    cpu-x
    lact
    software-properties-common
    git
    wget
    curl
    flatpak
    fastfetch
    pipx
    papirus-icon-theme
    firefox
    torbrowser-launcher
    vlc
    audacity
    darktable
    handbrake
    easyeffects
    obs-studio
    inkscape
    blender
    steam-installer
    gnome-tweaks
    baobab
    nautilus
    deja-dup
    gnome-boxes
    gnome-calculator
    gnome-calendar
    gnome-characters
    apport-gtk
    gnome-system-monitor
    gnome-contacts
    simple-scan
    gnome-disk-utility
    gnome-text-editor
    gnome-font-viewer
    gnome-color-manager
    gnome-software
    gnome-clocks
    gnome-logs
    evince
    loupe
    file-roller
    drawing
    papers
    libnautilus-extension-papers
    dialect
    gnome-sushi
    timeshift
    dreamchess
    lm-sensors
    deskflow
    qbittorrent
    remmina
    remmina-plugin-rdp
    remmina-plugin-vnc
    calf-plugins
    rygel
    malcontent-control
    gnome-control-center
    ptyxis
    ffmpeg
    gstreamer1.0-plugins-good
    gstreamer1.0-plugins-bad
    gstreamer1.0-plugins-ugly
    gstreamer1.0-libav
    gnome-software-plugin-flatpak
    gnome-shell-extension-ubuntu-dock
    gnome-shell-extension-appindicator
  )
working_nvidia_gpu() {
  local devices
  devices=$(LC_ALL=C nvidia-smi -L 2>/dev/null) && [[ "$devices" =~ (^|$'\n')GPU[[:space:]][0-9]+: ]]
}
cuda_toolkit() {
  if ! working_nvidia_gpu; then
    warning "CUDA requires a working NVIDIA driver."
    return 1
  fi
  local plan
  plan=$(LC_ALL=C apt-get -s --no-install-recommends --no-remove install nvidia-cuda-toolkit) || return 1
  if grep -Eq '^Inst (cuda-drivers|nvidia-(driver|open|utils|compute-utils|firmware|dkms|kernel|headless)|linux-(modules|objects|signatures)-nvidia|libnvidia-|xserver-xorg-video-nvidia)' <<< "$plan"; then
    warning "APT requested driver changes. CUDA installation skipped."
    return 1
  fi
  apt_install --no-install-recommends nvidia-cuda-toolkit && nvcc --version
}
verify_final() {
  local item missing=0
  for item in "${packages[@]}" google-chrome-stable chatgpt openlogi balena-etcher softmaker-freeoffice-2024 nordvpn-gui moonfin distroav; do
    installed "$item" || { printf 'Missing package: %s\n' "$item"; missing=1; }
  done
  for item in "${FLATPAK_IDS[@]}" com.usebottles.bottles org.gnome.Connections; do
    flatpak info --user "$item" >/dev/null 2>&1 || flatpak info --system "$item" >/dev/null 2>&1 || { echo "Missing Flatpak: $item"; missing=1; }
  done
  for item in "${EXTENSIONS[@]}"; do
    extension_installed "$item" || { echo "Missing extension: $item"; missing=1; }
  done
  (( missing == 0 )) && ok "Package and extension inventory complete."
}
run_all() {
  update_system && apps --indexes-current || return 1
  try vendor_debs
  try flatpaks
  local answer
  if working_nvidia_gpu && read -rp 'Install optional CUDA Toolkit? [y/N] ' answer && [[ ${answer,,} == y ]]; then
    try cuda_toolkit
  fi
  try install_gnome_extensions
  try cleanup_apps
  try desktop
  verify_final
}
while true; do
  cat <<'MENU'
📁 Menu — Ubuntu Y2K r13
Option  Action
[1]     ✅ Run EVERYTHING (recommended)
[2]     🔄 Update system only
[3]     🗑️ Remove bloatware only
[4]     📦 Install APT packages only
[5]     📦 Install Flatpaks only
[6]     🎮 Install CUDA Toolkit only (driver must already exist)
[7]     🧩 Install GNOME extensions only
[8]     🎨 Apply visual settings only
[9]     🔍 Final verification
[r]     🔁 Reboot
MENU
  read -rp 'Option (0 or Enter to exit): ' choice || break
  case "${choice,,}" in
    ''|0) break ;;
    [1-9]|r) start_log || exit 1 ;;
    *) echo 'Invalid option.'; continue ;;
  esac
  option_warnings=$WARN_COUNT
  case "${choice,,}" in
    1) run_all ;;
    2) update_system ;;
    3) cleanup_apps ;;
    4) apps && vendor_debs ;;
    5) flatpaks ;;
    6) cuda_toolkit ;;
    7) install_gnome_extensions ;;
    8) desktop ;;
    9) verify_final ;;
    r) read -rp 'Reboot now? [y/N] ' answer && { [[ ${answer,,} != y ]] || sudo reboot; } ;;
    *) echo 'Invalid option.' ;;
  esac && (( WARN_COUNT == option_warnings )) || warning "Option incomplete. See $LOG_FILE"
done
