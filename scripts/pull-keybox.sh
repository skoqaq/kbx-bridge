#!/bin/sh
# Consumer script: download encrypted keybox, verify SHA-256, decrypt with age, validate XML, atomic install.
set -eu

CONFIG=""
FORCE=0
DRY_RUN=0

usage() {
  echo "Usage: $0 --config <file> [--force] [--dry-run]" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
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
: "${BACKUP_TRANSPORT:=}"
: "${KEYBOX_PATH:=/data/adb/tricky_store/keybox.xml}"
: "${STATE_DIR:=/data/adb/sync-keybox}"
: "${EXTRA_BIN_DIR:=$STATE_DIR/bin}"
: "${WORKER_KEY:=keybox.xml.age}"
: "${SYNC_SECURITY_PATCH:=1}"
: "${PATCH_SYSTEM_MODE:=prop}"
: "${TRICKYSTORE_ZIP:=}"

[ -d "$EXTRA_BIN_DIR" ] && PATH="$EXTRA_BIN_DIR:$PATH"
export PATH
if [ -z "${SSL_CERT_FILE:-}" ] && [ -f "$STATE_DIR/cacert.pem" ]; then
  SSL_CERT_FILE="$STATE_DIR/cacert.pem"
  export SSL_CERT_FILE
fi

log() { echo "[pull-keybox] $(date '+%Y-%m-%d %H:%M:%S') $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
command -v age >/dev/null 2>&1 || die "age binary not found (place arm64 binary in $EXTRA_BIN_DIR)"
[ -n "${AGE_IDENTITY:-}" ] && [ -f "$AGE_IDENTITY" ] || die "AGE_IDENTITY file not found: ${AGE_IDENTITY:-}"

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

TMP_ENC="$STATE_DIR/.pull.$$.age"
TMP_SUM="$STATE_DIR/.pull.$$.sha256"
TMP_HDR="$STATE_DIR/.pull.$$.hdr"
TMP_DEC="$STATE_DIR/.pull.$$.xml"
cleanup() { rm -f "$TMP_ENC" "$TMP_SUM" "$TMP_HDR" "$TMP_DEC"; }
trap cleanup EXIT INT TERM

EXPECTED_SHA=""
ACTUAL_SHA=""
download_and_verify() {
  mode="$1"
  rm -f "$TMP_ENC" "$TMP_SUM" "$TMP_HDR"
  EXPECTED_SHA=""
  ACTUAL_SHA=""
  case "$mode" in
    worker)
      command -v curl >/dev/null 2>&1 || { log "WARN: curl not found (install static curl arm64 or switch TRANSPORT=rclone)"; return 1; }
      [ -n "${WORKER_URL:-}" ] || { log "WARN: WORKER_URL is not set"; return 1; }
      [ -n "${PULL_TOKEN:-}" ] || { log "WARN: PULL_TOKEN is not set"; return 1; }
      TARGET="${WORKER_URL%/}/${WORKER_KEY}"
      curl -fsS -D "$TMP_HDR" \
        -H "Authorization: Bearer ${PULL_TOKEN}" \
        -o "$TMP_ENC" \
        "$TARGET" || { log "WARN: Worker GET failed"; return 1; }
      EXPECTED_SHA="$(awk 'tolower($1)=="x-content-sha256:" {gsub(/\r/,"",$2); print tolower($2)}' "$TMP_HDR" | tail -n 1)"
      ;;
    rclone)
      command -v rclone >/dev/null 2>&1 || { log "WARN: rclone not found"; return 1; }
      [ -n "${RCLONE_REMOTE:-}" ] || { log "WARN: RCLONE_REMOTE is not set"; return 1; }
      RC_ARGS=""
      [ -n "${RCLONE_CONFIG:-}" ] && [ -f "$RCLONE_CONFIG" ] && RC_ARGS="--config $RCLONE_CONFIG"
      # shellcheck disable=SC2086
      rclone copyto $RC_ARGS "$RCLONE_REMOTE" "$TMP_ENC" || { log "WARN: rclone download ciphertext failed"; return 1; }
      # shellcheck disable=SC2086
      rclone copyto $RC_ARGS "${RCLONE_REMOTE}.sha256" "$TMP_SUM" || { log "WARN: rclone download sha256 failed"; return 1; }
      EXPECTED_SHA="$(awk '{print tolower($1)}' "$TMP_SUM" | head -n 1)"
      ;;
    s3)
      command -v curl >/dev/null 2>&1 || { log "WARN: curl not found for s3 download"; return 1; }
      [ -n "${S3_ENDPOINT:-}" ] || { log "WARN: S3_ENDPOINT is not set"; return 1; }
      [ -n "${S3_REGION:-}" ] || { log "WARN: S3_REGION is not set"; return 1; }
      [ -n "${S3_ACCESS_KEY_ID:-}" ] || { log "WARN: S3_ACCESS_KEY_ID is not set"; return 1; }
      [ -n "${S3_SECRET_ACCESS_KEY:-}" ] || { log "WARN: S3_SECRET_ACCESS_KEY is not set"; return 1; }
      S3_OBJ_KEY="${S3_KEY:-$WORKER_KEY}"
      S3_BASE="${S3_ENDPOINT%/}/${S3_OBJ_KEY}"
      curl -fsS \
        --aws-sigv4 "aws:amz:${S3_REGION}:s3" \
        --user "${S3_ACCESS_KEY_ID}:${S3_SECRET_ACCESS_KEY}" \
        -H "x-amz-content-sha256: UNSIGNED-PAYLOAD" \
        -o "$TMP_ENC" \
        "$S3_BASE" || { log "WARN: S3 GET ciphertext failed"; return 1; }
      curl -fsS \
        --aws-sigv4 "aws:amz:${S3_REGION}:s3" \
        --user "${S3_ACCESS_KEY_ID}:${S3_SECRET_ACCESS_KEY}" \
        -H "x-amz-content-sha256: UNSIGNED-PAYLOAD" \
        -o "$TMP_SUM" \
        "${S3_BASE}.sha256" || { log "WARN: S3 GET sha256 failed"; return 1; }
      EXPECTED_SHA="$(awk '{print tolower($1)}' "$TMP_SUM" | head -n 1)"
      ;;
    *)
      log "WARN: Unsupported transport: $mode (expected worker, rclone, or s3)"
      return 1
      ;;
  esac

  [ -s "$TMP_ENC" ] || { log "WARN: downloaded ciphertext is empty ($mode)"; return 1; }
  ACTUAL_SHA="$(sha256sum "$TMP_ENC" | awk '{print tolower($1)}')"
  [ -n "$EXPECTED_SHA" ] || { log "WARN: missing expected SHA-256 digest from $mode"; return 1; }
  [ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] || { log "WARN: SHA-256 mismatch from $mode (expected $EXPECTED_SHA, got $ACTUAL_SHA)"; return 1; }
  log "Downloaded and verified via $mode (cipher_sha256=${ACTUAL_SHA%"${ACTUAL_SHA#????????}"}..)"
  return 0
}

if ! download_and_verify "$TRANSPORT"; then
  if [ -n "$BACKUP_TRANSPORT" ] && [ "$BACKUP_TRANSPORT" != "$TRANSPORT" ]; then
    log "WARN: primary transport '$TRANSPORT' failed, falling back to '$BACKUP_TRANSPORT'"
    download_and_verify "$BACKUP_TRANSPORT" || die "Both primary ($TRANSPORT) and backup ($BACKUP_TRANSPORT) transports failed"
  else
    die "Primary transport ($TRANSPORT) failed"
  fi
fi

if [ "$SYNC_SECURITY_PATCH" -eq 1 ] && [ -f "$STATE_DIR/ensure-trickystore.sh" ]; then
  ZIP_ARGS=""
  [ -n "$TRICKYSTORE_ZIP" ] && ZIP_ARGS="--install-zip $TRICKYSTORE_ZIP"
  if [ "$DRY_RUN" -eq 1 ]; then
    # shellcheck disable=SC2086
    sh "$STATE_DIR/ensure-trickystore.sh" --system-mode "$PATCH_SYSTEM_MODE" $ZIP_ARGS --dry-run
  else
    # shellcheck disable=SC2086
    sh "$STATE_DIR/ensure-trickystore.sh" --system-mode "$PATCH_SYSTEM_MODE" $ZIP_ARGS
  fi
fi

LAST_CIPHER_FILE="$STATE_DIR/last_pulled.sha256"
if [ "$FORCE" -eq 0 ] && [ -f "$LAST_CIPHER_FILE" ] && [ "$(cat "$LAST_CIPHER_FILE")" = "$ACTUAL_SHA" ] && [ -s "$KEYBOX_PATH" ]; then
  log "Ciphertext unchanged (sha256=${ACTUAL_SHA%"${ACTUAL_SHA#????????}"}...), skipping install."
  exit 0
fi

age -d -i "$AGE_IDENTITY" -o "$TMP_DEC" "$TMP_ENC" || die "age decryption failed"
[ -s "$TMP_DEC" ] || die "decrypted keybox is empty"
grep -q "<AndroidAttestation" "$TMP_DEC" || die "invalid decrypted keybox XML (missing <AndroidAttestation)"
grep -q "</AndroidAttestation>" "$TMP_DEC" || die "invalid decrypted keybox XML (missing </AndroidAttestation>)"

if [ "$DRY_RUN" -eq 1 ]; then
  log "DRY-RUN: verified and decrypted ok (cipher_sha256=${ACTUAL_SHA%"${ACTUAL_SHA#????????}"}...), skipping install."
  exit 0
fi

KEYBOX_DIR="$(dirname "$KEYBOX_PATH")"
mkdir -p "$KEYBOX_DIR"
[ -f "$KEYBOX_PATH" ] && cp -f "$KEYBOX_PATH" "${KEYBOX_PATH}.bak"

TMP_INSTALL="$KEYBOX_DIR/.keybox.xml.$$.tmp"
cp "$TMP_DEC" "$TMP_INSTALL"
chmod 600 "$TMP_INSTALL"
mv -f "$TMP_INSTALL" "$KEYBOX_PATH"

printf '%s\n' "$ACTUAL_SHA" > "$LAST_CIPHER_FILE"
chmod 600 "$LAST_CIPHER_FILE"
log "Updated $KEYBOX_PATH atomically (cipher_sha256=${ACTUAL_SHA%"${ACTUAL_SHA#????????}"}..)"
