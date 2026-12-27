#!/bin/sh
# Producer script: optionally provision via duckd, encrypt with age, push to Worker+R2 or S3 via rclone.
set -eu

CONFIG=""
PROVISION=0
FORCE=0
DRY_RUN=0

usage() {
  echo "Usage: $0 --config <file> [--provision] [--force] [--dry-run]" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
    --provision) PROVISION=1; shift ;;
    --force) FORCE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$CONFIG" ] && [ -f "$CONFIG" ] || { echo "Config file not found: $CONFIG" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONFIG"

: "${TRANSPORT:=worker}"
: "${KEYBOX_PATH:=/data/adb/tricky_store/keybox.xml}"
: "${STATE_DIR:=/data/adb/sync-keybox}"
: "${DUCKD_BIN:=/data/adb/modules/duck-toolbox/bin/duckd}"
: "${EXTRA_BIN_DIR:=$STATE_DIR/bin}"
: "${WORKER_KEY:=keybox.xml.age}"
: "${PRODUCER_MODEL:=}"
: "${LOCAL_SYNC_AFTER_PUSH:=1}"
: "${SYNC_SECURITY_PATCH:=1}"
: "${PATCH_SYSTEM_MODE:=prop}"
: "${TRICKYSTORE_ZIP:=}"

[ -d "$EXTRA_BIN_DIR" ] && PATH="$EXTRA_BIN_DIR:$PATH"
export PATH

log() { echo "[push-keybox] $(date '+%Y-%m-%d %H:%M:%S') $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
command -v age >/dev/null 2>&1 || die "age binary not found (place arm64 binary in $EXTRA_BIN_DIR)"
[ -n "${AGE_RECIPIENT:-}" ] || die "AGE_RECIPIENT is not set"

if [ -n "$PRODUCER_MODEL" ] && command -v getprop >/dev/null 2>&1; then
  ACTUAL_MODEL="$(getprop ro.product.model | tr -d '\r')"
  if [ "$ACTUAL_MODEL" != "$PRODUCER_MODEL" ]; then
    die "Producer guard blocked push: device model '$ACTUAL_MODEL' != PRODUCER_MODEL '$PRODUCER_MODEL'"
  fi
fi

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

if [ "$PROVISION" -eq 1 ]; then
  [ -x "$DUCKD_BIN" ] || die "duckd not executable: $DUCKD_BIN"
  log "Requesting device-backed RKP keybox via duckd..."
  if [ "$DRY_RUN" -eq 1 ]; then
    log "DRY-RUN: would run $DUCKD_BIN rkp-device provision"
  else
    "$DUCKD_BIN" rkp-device provision >/dev/null || die "duckd rkp-device provision failed"
  fi
fi

[ -s "$KEYBOX_PATH" ] || die "keybox file missing or empty: $KEYBOX_PATH"
grep -q "<AndroidAttestation" "$KEYBOX_PATH" || die "invalid keybox XML (missing <AndroidAttestation)"
grep -q "</AndroidAttestation>" "$KEYBOX_PATH" || die "invalid keybox XML (missing </AndroidAttestation>)"

PLAIN_SHA="$(sha256sum "$KEYBOX_PATH" | awk '{print $1}')"
LAST_SHA_FILE="$STATE_DIR/last_pushed.sha256"
if [ "$FORCE" -eq 0 ] && [ -f "$LAST_SHA_FILE" ] && [ "$(cat "$LAST_SHA_FILE")" = "$PLAIN_SHA" ]; then
  log "Keybox unchanged (sha256=${PLAIN_SHA%"${PLAIN_SHA#????????}"}...), skipping upload."
  exit 0
fi

TMP_ENC="$STATE_DIR/.push.$$.age"
TMP_SUM="$STATE_DIR/.push.$$.sha256"
cleanup() { rm -f "$TMP_ENC" "$TMP_SUM"; }
trap cleanup EXIT INT TERM

age -r "$AGE_RECIPIENT" -o "$TMP_ENC" "$KEYBOX_PATH" || die "age encryption failed"
chmod 600 "$TMP_ENC"
ENC_SHA="$(sha256sum "$TMP_ENC" | awk '{print $1}')"
printf '%s  %s\n' "$ENC_SHA" "$WORKER_KEY" > "$TMP_SUM"

if [ "$DRY_RUN" -eq 1 ]; then
  log "DRY-RUN: encrypted ok (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}...), skipping upload."
  exit 0
fi

case "$TRANSPORT" in
  worker)
    command -v curl >/dev/null 2>&1 || die "curl not found"
    [ -n "${WORKER_URL:-}" ] || die "WORKER_URL is not set"
    [ -n "${PUSH_TOKEN:-}" ] || die "PUSH_TOKEN is not set"
    TARGET="${WORKER_URL%/}/${WORKER_KEY}"
    curl -fsS -X PUT \
      -H "Authorization: Bearer ${PUSH_TOKEN}" \
      -H "X-Content-SHA256: ${ENC_SHA}" \
      -H "Content-Type: application/octet-stream" \
      --data-binary "@${TMP_ENC}" \
      "$TARGET" >/dev/null || die "Worker PUT failed"
    log "Uploaded via Worker (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}..., plain_sha256=${PLAIN_SHA%"${PLAIN_SHA#????????}"}..)"
    ;;
  rclone)
    command -v rclone >/dev/null 2>&1 || die "rclone not found"
    [ -n "${RCLONE_REMOTE:-}" ] || die "RCLONE_REMOTE is not set"
    RC_ARGS=""
    [ -n "${RCLONE_CONFIG:-}" ] && [ -f "$RCLONE_CONFIG" ] && RC_ARGS="--config $RCLONE_CONFIG"
    # shellcheck disable=SC2086
    rclone copyto $RC_ARGS "$TMP_ENC" "$RCLONE_REMOTE" || die "rclone upload ciphertext failed"
    # shellcheck disable=SC2086
    rclone copyto $RC_ARGS "$TMP_SUM" "${RCLONE_REMOTE}.sha256" || die "rclone upload sha256 failed"
    log "Uploaded via rclone (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}..)"
    ;;
  *)
    die "Unsupported TRANSPORT: $TRANSPORT (expected worker or rclone)"
    ;;
esac

printf '%s\n' "$PLAIN_SHA" > "$LAST_SHA_FILE"
chmod 600 "$LAST_SHA_FILE"

if [ "$LOCAL_SYNC_AFTER_PUSH" -eq 1 ]; then
  printf '%s\n' "$ENC_SHA" > "$STATE_DIR/last_pulled.sha256"
  chmod 600 "$STATE_DIR/last_pulled.sha256"
  if [ "$SYNC_SECURITY_PATCH" -eq 1 ] && [ -f "$STATE_DIR/ensure-trickystore.sh" ]; then
    ZIP_ARGS=""
    [ -n "$TRICKYSTORE_ZIP" ] && ZIP_ARGS="--install-zip $TRICKYSTORE_ZIP"
    # shellcheck disable=SC2086
    sh "$STATE_DIR/ensure-trickystore.sh" --system-mode "$PATCH_SYSTEM_MODE" $ZIP_ARGS || log "WARN: ensure-trickystore.sh failed"
  fi
fi
