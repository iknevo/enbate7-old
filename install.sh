#!/bin/sh
# Installs Enbate7 on macOS or Linux, for this person only and without sudo:
#
#   curl -fsSL https://iknevo.github.io/enbate7/install.sh | sh
#
# Running it again updates Enbate7, and it replaces a copy from when Enbate7 was
# called Oolha. To remove it, add "-s -- --uninstall" after "sh". Settings,
# history and models are never touched.
#
# On Linux, ENBATE7_INSTALL=nix builds the flake with Nix instead of downloading
# the finished app, and running this again then updates that. ENBATE7_INSTALL=download
# goes back to the finished app.
set -eu

downloads=${ENBATE7_DOWNLOADS:-https://github.com/iknevo/enbate7/releases/latest/download}
flake=${ENBATE7_FLAKE:-github:iknevo/enbate7-source}
id=io.github.iknevo.oolha

say() { printf '%s\n' "$*"; }
fail() {
  printf 'Enbate7: %s\n' "$*" >&2
  exit 1
}

# Downloads $1 into $work and checks it against the published SHA-256.
fetch() {
  say "Downloading Enbate7…"
  curl -fL --retry 3 --progress-bar -o "$work/$1" "$downloads/$1" ||
    fail "the download failed. Check your connection and try again."
  curl -fsSL --retry 3 -o "$work/SHA256SUMS" "$downloads/SHA256SUMS" ||
    fail "the list of checksums could not be downloaded."
  expected=$(awk -v name="$1" '$2 == name || $2 == "*" name { print $1 }' "$work/SHA256SUMS")
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$work/$1" | awk '{ print $1 }')
  else
    actual=$(shasum -a 256 "$work/$1" | awk '{ print $1 }')
  fi
  if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    fail "the download is damaged or is not the published file. Try again."
  fi
}

# Whether the program at $1 itself is running; another copy of Enbate7 elsewhere
# doesn't count and is left alone.
running() {
  if [ "$system" = mac ]; then
    ps -axo comm= | grep -Fxq "$1"
    return
  fi
  target=$(readlink -f "$1" 2>/dev/null || printf '%s' "$1")
  # A Nix install's bin/enbate7 is a makeWrapper script; the process it starts
  # is the real program in libexec beside it.
  real=
  case "$target" in
    */bin/enbate7)
      candidate="${target%/bin/enbate7}/libexec/enbate7/enbate7"
      [ ! -e "$candidate" ] || real=$candidate
      ;;
  esac
  for process in /proc/[0-9]*/exe; do
    exe=$(readlink "$process" 2>/dev/null) || continue
    [ "$exe" != "$1" ] || return 0
    [ "$exe" != "$target" ] || return 0
    [ -z "$real" ] || [ "$exe" != "$real" ] || return 0
  done
  return 1
}

# Asks the program at $1 to quit, and waits for it.
quit_running() {
  running "$1" || return 0
  say "Closing the running Enbate7…"
  "$1" quit >/dev/null 2>&1 || fail "it is busy. Finish your dictation or quit it, then try again."
  tries=0
  while running "$1"; do
    tries=$((tries + 1))
    [ "$tries" -lt 40 ] || fail "it is still open. Quit it, then try again."
    sleep 1
  done
}

# Whether the app at $1 is a Mac copy from when Enbate7 was called Oolha.
former_mac() {
  [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]
}

quit_former_mac() {
  quit_running "$1/Contents/MacOS/oolha"
  quit_running "$1/Contents/MacOS/enbate7"
}

mac_folder() {
  if [ -n "${ENBATE7_FOLDER:-}" ]; then
    printf '%s' "$ENBATE7_FOLDER"
  elif [ -w /Applications ]; then
    printf /Applications
  else
    printf '%s/Applications' "$HOME"
  fi
}

install_mac() {
  [ "$(uname -m)" = arm64 ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] ||
    fail "this needs a Mac with Apple silicon (M1 or newer)."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || fail "this needs macOS 15 or later."
  folder=$(mac_folder)
  app="$folder/Enbate7.app"
  fetch Enbate7-macos-arm64.zip
  ditto -x -k "$work/Enbate7-macos-arm64.zip" "$work/new"
  codesign --verify --deep --strict "$work/new/Enbate7.app" 2>/dev/null ||
    fail "the downloaded app is damaged. Try again."
  quit_running "$app/Contents/MacOS/enbate7"
  former="$folder/Oolha.app"
  if former_mac "$former"; then quit_former_mac "$former"; else former=; fi
  mkdir -p "$folder"
  if [ -e "$app" ]; then
    mv "$app" "$work/old.app" || fail "the old version in $folder could not be replaced."
  fi
  if ! ditto "$work/new/Enbate7.app" "$app"; then
    rm -rf "$app"
    [ ! -e "$work/old.app" ] || mv "$work/old.app" "$app"
    fail "it could not be copied to $folder."
  fi
  [ -z "$former" ] || rm -rf "$former"
  say "Enbate7 is installed in $folder."
  [ -n "${ENBATE7_NO_OPEN:-}" ] || open "$app"
  say "Allow the microphone and Accessibility when it asks."
}

uninstall_mac() {
  app="$(mac_folder)/Enbate7.app"
  former="$(mac_folder)/Oolha.app"
  if [ ! -e "$app" ] && former_mac "$former"; then app=$former; fi
  [ -e "$app" ] || fail "it is not in $(mac_folder)."
  quit_former_mac "$app"
  rm -rf "$app"
  say "Enbate7 is removed. Your settings, history and models are still in"
  say "$HOME/Library/Application Support/oolha."
}

nix_cmd() {
  nix --extra-experimental-features 'nix-command flakes' "$@"
}

# A profile of Enbate7's own, so installing and removing it never changes the
# person's normal Nix profile. src/linux/login_item.rs looks for it here too.
nix_paths() {
  profile_dir="${XDG_STATE_HOME:-$HOME/.local/state}/enbate7"
  profile="$profile_dir/profile"
  nix_program="$profile/bin/enbate7"
}

# Whether to install the flake: only when asked to, or when that is how the
# Enbate7 already here was installed. Having Nix is not enough, as the flake
# is built from source and may not be public.
install_with_nix() {
  case "${ENBATE7_INSTALL:-}" in
    nix) return 0 ;;
    download) return 1 ;;
  esac
  [ -L "$profile" ]
}

# Removes Enbate7's Nix profile. Nix frees the space when it next collects
# garbage.
remove_nix_profile() {
  rm -f "$profile" "$profile"-[0-9]*-link
  rmdir "$profile_dir" 2>/dev/null || true
}

# Writes the desktop entry that points at the launcher at $1, unless the user
# replaced our entry with one of their own.
write_desktop_entry() {
  entry="$menu/$id.desktop"
  if [ ! -e "$entry" ] || grep -q '^X-Oolha-Managed=true' "$entry"; then
    cat > "$entry" <<ENTRY
[Desktop Entry]
Type=Application
Name=Enbate7
Comment=Speak Egyptian Arabic, type English
Exec="$1"
Icon=$id
Terminal=false
Categories=Utility;Accessibility;
StartupWMClass=$id
X-KDE-DBUS-Restricted-Interfaces=org.kde.KWin.ScreenShot2
X-Oolha-Managed=true
ENTRY
  fi
}

install_linux() {
  [ "$(id -u)" != 0 ] || fail "run this as yourself, not as root."
  case "${ENBATE7_INSTALL:-}" in
    ''|nix|download) ;;
    *) fail "ENBATE7_INSTALL must be nix or download." ;;
  esac
  nix_paths
  if install_with_nix; then
    install_linux_nix
  else
    install_linux_download
  fi
}

install_linux_nix() {
  case "$(uname -m)" in
    x86_64) ;;
    aarch64) ;;
    *) fail "this needs a 64-bit Intel, AMD or ARM computer." ;;
  esac
  if [ "$(uname -m)" = x86_64 ]; then
    [ ! -r /proc/cpuinfo ] || grep -qw avx2 /proc/cpuinfo ||
      fail "this needs a processor with AVX2 (2013 or newer)."
  fi
  command -v nix >/dev/null 2>&1 ||
    fail "Nix is not installed. Install Nix, or run with ENBATE7_INSTALL=download."

  folder="$HOME/.local/opt/enbate7"
  former="$HOME/.local/opt/oolha"
  bin="$HOME/.local/bin"
  menu="${XDG_DATA_HOME:-$HOME/.local/share}/applications"

  # Built before anything is closed or replaced: it can take long, and when it
  # fails the Enbate7 already here goes on working.
  say "Building Enbate7 with Nix. The first time can take a while…"
  built=$(nix_cmd build --refresh --no-link --print-out-paths "$flake") ||
    fail "Nix could not build Enbate7 from $flake. To install the finished app instead, set ENBATE7_INSTALL=download."
  [ -x "$built/bin/enbate7" ] || fail "Nix finished without building an enbate7 program."

  [ ! -x "$nix_program" ] || quit_running "$nix_program"
  [ ! -x "$folder/enbate7" ] || quit_running "$folder/enbate7"
  [ ! -x "$former/oolha" ] || quit_running "$former/oolha"
  [ ! -x "$former/enbate7" ] || quit_running "$former/enbate7"

  mkdir -p "$profile_dir" "$bin" "$menu"
  nix_cmd build --no-link --profile "$profile" "$built" ||
    fail "Nix could not install Enbate7."
  [ -x "$nix_program" ] || fail "Nix finished without installing an enbate7 program."

  launcher="$bin/enbate7"
  if [ ! -e "$bin/enbate7" ] || [ -L "$bin/enbate7" ]; then
    ln -sfn "$nix_program" "$bin/enbate7"
  else
    launcher=$nix_program
    say "Left $bin/enbate7 alone: it is another program."
  fi
  case "$(readlink "$bin/oolha" 2>/dev/null || true)" in
    "$former/oolha"|"$folder/enbate7"|"$nix_program")
      ln -sfn "$nix_program" "$bin/oolha"
      ;;
  esac

  # From here on the new install is in place and runnable. Drop the copies the
  # old installer made, after updating the launchers so none point at them.
  write_desktop_entry "$launcher"
  if [ -d "$folder" ]; then rm -rf "$folder"; fi
  if [ -d "$former" ]; then rm -rf "$former"; fi
  rm -rf "$HOME/.local/opt/.Oolha-update-"*

  say "Enbate7 is installed. Open it from your apps, or run $launcher"
  say "Updates come from Nix: run this installer again to update."
}

# Names the system libraries the program at $1 can't find, and how to get them.
missing_libraries() {
  missing=$(ldd "$1" 2>/dev/null | awk '/not found/ { print $1 }' | sort -u)
  if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q 'libvulkan\.so\.1'; then
    missing="$missing libvulkan.so.1"
  fi
  [ -n "$(printf %s "$missing" | tr -d ' ')" ] || return 0
  say ""
  say "Enbate7 still needs these system libraries:"
  for library in $missing; do say "  $library"; done
  if command -v apt-get >/dev/null 2>&1; then
    say "On Ubuntu or Debian: sudo apt install libasound2t64 libvulkan1 mesa-vulkan-drivers libxkbcommon-x11-0 libopenblas0"
    say "(Debian 12 calls the first one libasound2.)"
  elif command -v dnf >/dev/null 2>&1; then
    say "On Fedora: sudo dnf install alsa-lib vulkan-loader mesa-vulkan-drivers libxkbcommon-x11 openblas"
  elif command -v pacman >/dev/null 2>&1; then
    say "On Arch: sudo pacman -S --needed alsa-lib vulkan-icd-loader libxkbcommon-x11 openblas openssl-3"
  fi
}

install_linux_download() {
  [ "$(uname -m)" = x86_64 ] || fail "this needs a 64-bit Intel or AMD computer (x86_64)."
  [ "$(id -u)" != 0 ] || fail "run this as yourself, not as root."
  [ ! -r /proc/cpuinfo ] || grep -qw avx2 /proc/cpuinfo ||
    fail "this needs a processor with AVX2 (2013 or newer)."
  glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{ print $2 }')
  case "$glibc" in
    2.*) [ "${glibc#2.}" -ge 36 ] || fail "this needs a newer Linux, such as Debian 12 or Ubuntu 24.04." ;;
    *) fail "this needs a Linux with glibc, such as Debian, Ubuntu, Fedora or Arch." ;;
  esac
  folder="$HOME/.local/opt/enbate7"
  former="$HOME/.local/opt/oolha"
  bin="$HOME/.local/bin"
  menu="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  fetch enbate7-linux-x64.tar.gz
  mkdir -p "$work/new"
  tar -xzf "$work/enbate7-linux-x64.tar.gz" -C "$work/new"
  [ -x "$work/new/enbate7/enbate7" ] || fail "the downloaded file is not what was expected."
  quit_running "$folder/enbate7"
  quit_running "$former/oolha"
  [ ! -x "$nix_program" ] || quit_running "$nix_program"
  mkdir -p "$HOME/.local/opt" "$bin" "$menu"
  # Copied beside the old one first, so a full disk never leaves half a copy.
  rm -rf "$folder.new"
  cp -R "$work/new/enbate7" "$folder.new"
  rm -rf "$folder"
  mv "$folder.new" "$folder"
  # What an update made in the app may have left beside it.
  rm -rf "$HOME/.local/opt/.Oolha-update-"*
  if [ ! -e "$bin/enbate7" ] || [ -L "$bin/enbate7" ]; then
    ln -sfn "$folder/enbate7" "$bin/enbate7"
  else
    say "Left $bin/enbate7 alone: it is another program."
  fi
  # The command people already use goes on working.
  case "$(readlink "$bin/oolha" 2>/dev/null || true)" in
    "$former/oolha"|"$nix_program") ln -sfn "$folder/enbate7" "$bin/oolha" ;;
  esac
  rm -rf "$former"
  write_desktop_entry "$folder/enbate7"
  # It takes the place of a copy installed with Nix.
  if [ -L "$profile" ]; then remove_nix_profile; fi
  say "Enbate7 is installed. Open it from your apps, or run $folder/enbate7"
  missing_libraries "$folder/enbate7"
  if [ -n "${WAYLAND_DISPLAY:-}" ]; then
    for tool in wl-copy:wl-clipboard wtype:wtype; do
      command -v "${tool%%:*}" >/dev/null 2>&1 || say "To paste on Wayland, also install ${tool##*:}."
    done
  fi
}

uninstall_linux() {
  folder="$HOME/.local/opt/enbate7"
  former="$HOME/.local/opt/oolha"
  data="${XDG_DATA_HOME:-$HOME/.local/share}"
  nix_paths

  have_nix=
  if [ -L "$profile" ] || [ -e "$profile" ]; then
    have_nix=1
    quit_running "$nix_program"
  fi
  old_program=
  if [ -d "$folder" ]; then
    old_program="$folder/enbate7"
    quit_running "$old_program"
  fi
  former_program=
  if [ -d "$former" ]; then
    [ ! -e "$former/oolha" ] || { former_program="$former/oolha"; quit_running "$former_program"; }
    [ ! -e "$former/enbate7" ] || { former_program="$former/enbate7"; quit_running "$former_program"; }
  fi
  if [ -z "$have_nix" ] && [ -z "$old_program" ] && [ -z "$former_program" ]; then
    fail "it is not installed."
  fi

  if [ -n "$have_nix" ]; then remove_nix_profile; fi
  if [ -n "$old_program" ]; then rm -rf "$folder"; fi
  if [ -n "$former_program" ]; then rm -rf "$former"; fi
  if [ -n "$old_program$former_program" ]; then rm -rf "$HOME/.local/opt/.Oolha-update-"*; fi

  for command in enbate7 oolha; do
    link="$HOME/.local/bin/$command"
    # Only a link this installer made: a file here is another program.
    [ -L "$link" ] || continue
    case "$(readlink "$link")" in
      "$nix_program"|"$folder/enbate7"|"$former/oolha"|"$former/enbate7")
        rm -f "$link"
        ;;
    esac
  done
  for entry in "$data/applications/$id.desktop" "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/$id.desktop"; do
    if grep -qs '^X-Oolha-Managed=true' "$entry"; then rm -f "$entry"; fi
  done
  say "Enbate7 is removed. Your settings, history and models are still in"
  say "$data/oolha."
}

# Everything runs from here, so a script cut off midway does nothing.
main() {
  action=install
  case "${1:-}" in
    '') ;;
    --uninstall) action=uninstall ;;
    *) fail "unknown option $1." ;;
  esac
  case "$(uname -s)" in
    Darwin) system=mac ;;
    Linux) system=linux ;;
    *) fail "on Windows, use the PowerShell command from the site." ;;
  esac
  work=$(mktemp -d "${TMPDIR:-/tmp}/enbate7-install.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  trap 'exit 1' HUP INT TERM
  "${action}_$system"
}

main "$@"
