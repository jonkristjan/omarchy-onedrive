#!/bin/bash
# Make OneDrive Office files open in the Office web apps.
#
#   ./install-office-opener.sh              link the opener and make it the default for Office files
#   ./install-office-opener.sh --uninstall  put back defaults the opener still holds and remove its links
#
# Links (not copies) point into this checkout, so `omarchy plugin update`
# updates the opener too.

set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BIN="$HOME/.local/bin"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/onedrive-office"
SAVED="$STATE/previous-defaults"
DESKTOP="onedrive-office.desktop"

TYPES=(
  application/vnd.openxmlformats-officedocument.spreadsheetml.sheet
  application/vnd.ms-excel.sheet.macroEnabled.12
  application/vnd.ms-excel.sheet.binary.macroEnabled.12
  application/vnd.ms-excel
  application/vnd.openxmlformats-officedocument.wordprocessingml.document
  application/vnd.ms-word.document.macroEnabled.12
  application/msword
  application/vnd.openxmlformats-officedocument.presentationml.presentation
  application/vnd.ms-powerpoint.presentation.macroEnabled.12
  application/vnd.ms-powerpoint
  application/vnd.openxmlformats-officedocument.presentationml.slideshow
)

MIMEAPPS="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"

# The full desktop id list for a type under [Default Applications], or "".
explicit_default() {
  [[ -f $MIMEAPPS ]] || return 0
  awk -v type="$1" '
    /^\[/ { section = $0; next }
    section == "[Default Applications]" && index($0, type "=") == 1 {
      print substr($0, length(type) + 2); exit
    }' "$MIMEAPPS"
}

# Drop our id from a ;-separated desktop id list.
without_ours() {
  local id out=""
  local IFS=';'
  for id in $1; do
    [[ -n $id && $id != "$DESKTOP" ]] && out+="$id;"
  done
  printf '%s' "$out"
}

# A link at $1 that this checkout made (it points into $DIR/office).
ours_link() {
  [[ -L $1 && $(readlink "$1") == "$DIR/office/"* ]]
}

# Link $2 -> $1 unless something else already lives at $2.
link() {
  # A link to the opener in another checkout (the plugin moved) is ours too.
  if [[ -e $2 || -L $2 ]] && [[ $(readlink "$2" 2>/dev/null) != */office/"${1##*/}" ]]; then
    echo "Not replacing $2: it is not a link this installer made. Move it aside and run again." >&2
    exit 1
  fi
  ln -sfn "$1" "$2"
}

install() {
  for cmd in onedrive omarchy-launch-webapp python3 xdg-mime; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }
  done
  command -v libreoffice >/dev/null || echo "Note: LibreOffice is not installed; files outside OneDrive will have no local app." >&2

  mkdir -p "$BIN" "$APPS" "$STATE"

  # Remember the default lists set explicitly in mimeapps.list, once, so
  # --uninstall can restore them. Not `xdg-mime query default`: for a type with
  # no default it reports a guess, and restoring that would pin an app nobody chose.
  if [[ ! -f $SAVED ]]; then
    for type in "${TYPES[@]}"; do
      echo "$type=$(without_ours "$(explicit_default "$type")")"
    done >"$SAVED"
  fi

  link "$DIR/office/onedrive-office-open" "$BIN/onedrive-office-open"
  link "$DIR/office/$DESKTOP" "$APPS/$DESKTOP"
  update-desktop-database "$APPS" 2>/dev/null || true

  xdg-mime default "$DESKTOP" "${TYPES[@]}"
  echo "Office files under your OneDrive folder now open in the Office web apps."
  echo "Undo with: $0 --uninstall"
}

# Print mimeapps.list ($1) without us. For a type whose default is still the
# opener, put back the list saved at install; a type whose default was changed
# since keeps that choice. Our id is taken out of every other list, and a list
# left empty is dropped. Lines that never mentioned us are left as they are.
without_opener() {
  awk -v ours="$DESKTOP" -v saved="$SAVED" '
    BEGIN {
      while ((getline line < saved) > 0) {
        i = index(line, "=")
        if (i > 1) previous[substr(line, 1, i - 1)] = substr(line, i + 1)
      }
    }
    /^\[/ { section = $0; print; next }
    (section == "[Default Applications]" || section == "[Added Associations]") && index($0, "=") > 1 {
      i = index($0, "="); type = substr($0, 1, i - 1); value = substr($0, i + 1)
      n = split(value, ids, ";"); first = ""; mentioned = 0; kept = ""
      for (k = 1; k <= n; k++) {
        if (ids[k] == "") continue
        if (first == "") first = ids[k]
        if (ids[k] == ours) mentioned = 1; else kept = kept ids[k] ";"
      }
      if (!mentioned) { print; next }
      if (section == "[Default Applications]" && first == ours && previous[type] != "") {
        print type "=" previous[type]; next
      }
      if (kept == "") next
      if (value !~ /;$/) sub(/;$/, "", kept)
      print type "=" kept
      next
    }
    { print }' "$1"
}

# Replace mimeapps.list atomically: stage the new file beside the real one
# (following a dotfiles symlink, which stays a link), with the same mode, and
# rename it over the target only if the target still matches what was read.
# If something else edits the file meanwhile, start again from its new content.
restore_mimeapps() {
  [[ -f $MIMEAPPS ]] || return 0
  local target snapshot staged attempt
  target=$(readlink -f -- "$MIMEAPPS")
  for attempt in 1 2 3; do
    snapshot=$(mktemp)
    staged=$(mktemp "$(dirname -- "$target")/.${target##*/}.XXXXXX")
    trap 'rm -f -- "$snapshot" "$staged"' EXIT
    cp -- "$target" "$snapshot"
    without_opener "$snapshot" >"$staged"
    chmod --reference="$target" -- "$staged"
    if cmp -s -- "$snapshot" "$target"; then
      mv -f -- "$staged" "$target"
      rm -f -- "$snapshot"
      trap - EXIT
      return 0
    fi
    rm -f -- "$snapshot" "$staged"
    trap - EXIT
  done
  echo "$MIMEAPPS kept changing while this ran; left it untouched. Run --uninstall again." >&2
  exit 1
}

uninstall() {
  restore_mimeapps
  rm -f "$SAVED"
  for path in "$BIN/onedrive-office-open" "$APPS/$DESKTOP"; do
    if ours_link "$path"; then
      rm -f "$path"
    elif [[ -e $path || -L $path ]]; then
      echo "Left $path alone: it is not a link into this checkout." >&2
    fi
  done
  update-desktop-database "$APPS" 2>/dev/null || true
  rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/onedrive-office"
  echo "Removed. Office files open with their previous apps again."
}

case "${1:-}" in
  "") install ;;
  --uninstall) uninstall ;;
  -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac
