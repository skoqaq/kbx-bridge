#!/bin/sh
# Ensure TrickyStore directory/module and set security_patch.txt to the 1st of the current month.
set -eu

TRICKY_DIR="/data/adb/tricky_store"
MODULE_DIR="/data/adb/modules/tricky_store"
PATCH_SYSTEM_MODE="prop"
PATCH_DATE=""
INSTALL_ZIP=""
DRY_RUN=0

usage() {
  echo "Usage: $0 [--tricky-dir <dir>] [--system-mode prop|date] [--date YYYY-MM-01] [--install-zip <path>] [--dry-run]" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --tricky-dir) TRICKY_DIR="$2"; shift 2 ;;
    --system-mode) PATCH_SYSTEM_MODE="$2"; shift 2 ;;
    --date) PATCH_DATE="$2"; shift 2 ;;
    --install-zip) INSTALL_ZIP="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

log() { echo "[ensure-trickystore] $(date '+%Y-%m-%d %H:%M:%S') $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

if [ -z "$PATCH_DATE" ]; then
  PATCH_DATE="$(date '+%Y-%m-01')"
fi
echo "$PATCH_DATE" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' || die "Invalid patch date format: $PATCH_DATE (expected YYYY-MM-DD)"

# Optionally install TrickyStore module zip if not present
if [ ! -d "$MODULE_DIR" ]; then
  if [ -n "$INSTALL_ZIP" ]; then
    [ -f "$INSTALL_ZIP" ] || die "TrickyStore module zip not found: $INSTALL_ZIP"
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN: would install TrickyStore module from $INSTALL_ZIP"
    elif command -v ksud >/dev/null 2>&1; then
      log "Installing TrickyStore via ksud..."
      ksud module install "$INSTALL_ZIP" || die "ksud module install failed"
    elif command -v apd >/dev/null 2>&1; then
      log "Installing TrickyStore via apd..."
      apd module install "$INSTALL_ZIP" || die "apd module install failed"
    elif command -v magisk >/dev/null 2>&1; then
      log "Installing TrickyStore via magisk..."
      magisk --install-module "$INSTALL_ZIP" || die "magisk --install-module failed"
    else
      die "No root module installer found (expected ksud, apd, or magisk)"
    fi
  else
    log "WARN: $MODULE_DIR not found. Pass --install-zip <TrickyStore.zip> to install automatically."
  fi
fi

case "$PATCH_SYSTEM_MODE" in
  prop) SYS_VAL="prop" ;;
  date) SYS_VAL="$PATCH_DATE" ;;
  *) die "Unsupported --system-mode: $PATCH_SYSTEM_MODE (expected prop or date)" ;;
esac

PATCH_FILE="$TRICKY_DIR/security_patch.txt"
DESIRED="$(printf 'system=%s\nboot=%s\nvendor=%s\n' "$SYS_VAL" "$PATCH_DATE" "$PATCH_DATE")"

mkdir -p "$TRICKY_DIR"
if [ -f "$PATCH_FILE" ] && [ "$(cat "$PATCH_FILE")" = "$DESIRED" ]; then
  log "security_patch.txt already set to $PATCH_DATE (system=$SYS_VAL)."
  exit 0
fi

if [ "$DRY_RUN" -eq 1 ]; then
  log "DRY-RUN: would write $PATCH_FILE with system=$SYS_VAL boot=$PATCH_DATE vendor=$PATCH_DATE"
  exit 0
fi

[ -f "$PATCH_FILE" ] && cp -f "$PATCH_FILE" "${PATCH_FILE}.bak"
TMP_PATCH="$TRICKY_DIR/.security_patch.$$.tmp"
printf '%s\n' "$DESIRED" > "$TMP_PATCH"
chmod 600 "$TMP_PATCH"
mv -f "$TMP_PATCH" "$PATCH_FILE"
log "Updated $PATCH_FILE (system=$SYS_VAL, boot=$PATCH_DATE, vendor=$PATCH_DATE)"
