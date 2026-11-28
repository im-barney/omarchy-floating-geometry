#!/usr/bin/env bash
# Install floating-geometry for Omarchy: copy the module into ~/.config/hypr
# and load it from hyprland.lua, right after Omarchy's toggles.
#
#   ./install.sh            install or update
#   ./install.sh --uninstall
#
# Set NO_RELOAD=1 to skip `hyprctl reload` at the end.
set -euo pipefail

HYPR_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
CONFIG="$HYPR_DIR/hyprland.lua"
MODULE="$HYPR_DIR/floating-geometry.lua"
SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/floating-geometry.lua"
REQUIRE='require("hypr.floating-geometry")'
ANCHOR='require("default.hypr.toggles")'

die() { echo "error: $*" >&2; exit 1; }

backup() { cp "$1" "$1.bak.$(date +%s)"; }

reload() {
  if [[ -n "${NO_RELOAD:-}" ]] || ! command -v hyprctl >/dev/null || [[ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
    echo "Reload Hyprland (hyprctl reload) or log in again to apply."
    return
  fi
  hyprctl reload >/dev/null
  sleep 1
  local errors
  errors="$(hyprctl configerrors 2>/dev/null | tr -d '\n')"
  if [[ -n "$errors" ]]; then
    echo "Hyprland reported config errors:" >&2
    hyprctl configerrors >&2
    exit 1
  fi
  echo "Reloaded Hyprland, no config errors."
}

[[ -f "$CONFIG" ]] || die "$CONFIG not found. This needs Omarchy 4.5 or later (Lua config)."

if [[ "${1:-}" == "--uninstall" ]]; then
  if grep -qF "$REQUIRE" "$CONFIG"; then
    backup "$CONFIG"
    # Drop the require line and the two comment lines install.sh put above it.
    awk -v req="$REQUIRE" '
      { lines[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          if (index(lines[i], req)) {
            skip[i] = 1
            if (lines[i-1] ~ /^-- Must load after toggles/ && lines[i-2] ~ /^-- Floating workspaces: reopen each app/) {
              skip[i-1] = 1; skip[i-2] = 1
              if (i > 3 && lines[i-3] == "") skip[i-3] = 1
            }
          }
        }
        for (i = 1; i <= NR; i++) if (!skip[i]) print lines[i]
      }' "$CONFIG" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
    echo "Removed the require line from $CONFIG (backup saved next to it)."
  fi
  rm -f "$MODULE"
  echo "Removed $MODULE. Saved positions are left in ${XDG_STATE_HOME:-$HOME/.local/state}/hypr/floating-windows.state."
  reload
  exit 0
fi

[[ -f "$SOURCE" ]] || die "floating-geometry.lua not found next to install.sh."
grep -qF "$ANCHOR" "$CONFIG" || die "$CONFIG has no line $ANCHOR. Add $REQUIRE after Omarchy's toggles by hand."

if [[ -f "$MODULE" ]] && cmp -s "$SOURCE" "$MODULE"; then
  echo "$MODULE is already up to date."
else
  [[ -f "$MODULE" ]] && backup "$MODULE"
  install -m 644 "$SOURCE" "$MODULE"
  echo "Installed $MODULE."
fi

if grep -qF "$REQUIRE" "$CONFIG"; then
  echo "$CONFIG already loads it."
else
  backup "$CONFIG"
  awk -v anchor="$ANCHOR" -v req="$REQUIRE" '
    { print }
    !done && index($0, anchor) == 1 {
      print ""
      print "-- Floating workspaces: reopen each app at its last floating size and position."
      print "-- Must load after toggles, so its rules win over the floating mode'\''s own."
      print req
      done = 1
    }' "$CONFIG" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
  echo "Added $REQUIRE to $CONFIG after Omarchy's toggles (backup saved next to it)."
fi

reload
