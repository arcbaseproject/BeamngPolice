#!/bin/sh
# Installs BeamNG Police Sim on Linux or macOS.
#   sh install.sh              install, and add a launcher that updates the mod before you play
#   sh install.sh --play       what the launcher runs: update the mod, then start BeamNG
#   sh install.sh --uninstall  remove the mod and the launcher
# Set BEAMNG_MODS to choose the mods folder yourself.
set -eu

URL="${POLICE_SIM_URL:-https://raw.githubusercontent.com/arcbaseproject/BeamngPolice/main}"
DATA="$HOME/.local/share/beamng-police-sim"
DESKTOP_FILE="$HOME/.local/share/applications/beamng-police-sim.desktop"
MAC_LAUNCHER="$HOME/Desktop/BeamNG Police Sim.command"

say() { printf '%s\n' "$*"; }
die() { say "Error: $*" >&2; exit 1; }
is_mac() { [ "$(uname)" = Darwin ]; }

hash_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum <"$1"; else shasum -a 256 <"$1"; fi | cut -d' ' -f1
}

find_mods() {
  if [ -n "${BEAMNG_MODS:-}" ]; then say "$BEAMNG_MODS"; return; fi
  wine='drive_c/users/*/AppData/Local/BeamNG/BeamNG.drive/current'
  steam='steamapps/compatdata/284160/pfx'
  IFS= # so the patterns below can match paths with spaces
  for dir in "$HOME"/.local/share/BeamNG/BeamNG.drive/current \
    "$HOME"/.var/app/com.valvesoftware.Steam/.local/share/BeamNG/BeamNG.drive/current \
    "$HOME"/.local/share/Steam/$steam/$wine "$HOME"/.steam/steam/$steam/$wine \
    "$HOME/Library/Application Support/CrossOver/Bottles"/*/$wine \
    "$HOME"/Library/Containers/com.isaacmarovitz.Whisky/Bottles/*/$wine "$HOME"/.wine/$wine; do
    if [ -d "$dir" ]; then say "$dir/mods"; return; fi
  done
  say "BeamNG's user folder was not found. The BeamNG launcher shows it under Manage User Folder." >&2
  printf 'Path of the folder that contains "mods" (blank to cancel): ' >&2
  read -r dir || true
  [ -z "$dir" ] || say "$dir/mods"
}

# fails, leaving the installed mod alone, if anything goes wrong
update_mod() {
  mods=$1
  want=$(curl -fsSL --max-time 15 "$URL/dist/police_sim.zip.sha256") || { say "Could not check for updates."; return 1; }
  if [ -f "$mods/police_sim.zip" ] && [ "$(hash_of "$mods/police_sim.zip")" = "$want" ]; then
    say "Police Sim is up to date."
    return 0
  fi
  if pgrep -f 'BeamNG\.drive\.x64' >/dev/null 2>&1; then say "Close BeamNG to update Police Sim."; return 1; fi
  say "Downloading Police Sim..."
  new="$mods/police_sim.zip.new"
  if curl -fsSL --max-time 120 "$URL/dist/police_sim.zip" -o "$new" && [ "$(hash_of "$new")" = "$want" ]; then
    mv -f "$new" "$mods/police_sim.zip"
    say "Police Sim was updated."
  else
    rm -f "$new"
    say "The download failed or was damaged. Try again in a few minutes."
    return 1
  fi
}

add_launcher() {
  if is_mac; then
    printf '#!/bin/sh\nexec sh "%s/install.sh" --play\n' "$DATA" >"$MAC_LAUNCHER"
    chmod +x "$MAC_LAUNCHER"
    say "Installed. Open \"BeamNG Police Sim\" on your desktop to update, then start BeamNG."
  else
    mkdir -p "${DESKTOP_FILE%/*}"
    printf '[Desktop Entry]\nType=Application\nName=BeamNG Police Sim\nComment=Update the mod and start BeamNG\nExec=sh "%s/install.sh" --play\nTerminal=true\nCategories=Game;\n' "$DATA" >"$DESKTOP_FILE"
    say "Installed. Start the game with \"BeamNG Police Sim\" in your app menu to get updates."
  fi
}

case ${1:-} in
  '')
    [ -f "$0" ] || die "download install.sh first, then run: sh install.sh"
    mods=$(find_mods)
    [ -n "$mods" ] && [ -d "${mods%/*}" ] || die "BeamNG's folder was not found. Start the game once, then try again."
    [ ! -d "$mods/unpacked/trafficstops" ] || die "$mods/unpacked/trafficstops is already installed and would conflict."
    say "Mods folder: $mods"
    mkdir -p "$mods" "$DATA"
    update_mod "$mods" || exit 1
    say "$mods" >"$DATA/mods_dir"
    [ "$0" -ef "$DATA/install.sh" ] || cp "$0" "$DATA/install.sh"
    add_launcher
    ;;
  --play)
    [ -f "$DATA/mods_dir" ] || die "Police Sim is not installed."
    update_mod "$(cat "$DATA/mods_dir")" || true # play even if the update fails
    if is_mac; then
      say "Start BeamNG now."
    else
      say "Starting BeamNG..."
      xdg-open steam://rungameid/284160 >/dev/null 2>&1 || say "Start BeamNG yourself."
      sleep 3
    fi
    ;;
  --uninstall)
    if [ -f "$DATA/mods_dir" ]; then rm -f "$(cat "$DATA/mods_dir")/police_sim.zip"; fi
    rm -f "$DATA/mods_dir" "$DATA/install.sh"
    if is_mac; then rm -f "$MAC_LAUNCHER"; else rm -f "$DESKTOP_FILE"; fi
    rmdir "$DATA" 2>/dev/null || true
    say "Police Sim was removed."
    ;;
  *) die "unknown option $1" ;;
esac
