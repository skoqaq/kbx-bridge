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
: "${BACKUP_TRANSPORT:=}"
: "${KEYBOX_PATH:=/data/adb/tricky_store/keybox.xml}"
: "${STATE_DIR:=/data/adb/sync-keybox}"
: "${DUCKD_BIN:=/data/adb/modules/duck-toolbox/bin/duckd}"
: "${EXTRA_BIN_DIR:=$STATE_DIR/bin}"
: "${WORKER_KEY:=keybox.xml.age}"
: "${PRODUCER_MODEL:=}"
: "${PROVISION_MIN_REMAIN_DAYS:=4}"
: "${LOCAL_SYNC_AFTER_PUSH:=1}"
: "${SYNC_SECURITY_PATCH:=1}"
: "${PATCH_SYSTEM_MODE:=prop}"
: "${TRICKYSTORE_ZIP:=}"

[ -d "$EXTRA_BIN_DIR" ] && PATH="$EXTRA_BIN_DIR:$PATH"
export PATH
if [ -z "${SSL_CERT_FILE:-}" ] && [ -f "$STATE_DIR/cacert.pem" ]; then
  SSL_CERT_FILE="$STATE_DIR/cacert.pem"
  export SSL_CERT_FILE
fi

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

cert_remaining_days() {
  file="$1"
  [ -s "$file" ] || return 1
  if command -v openssl >/dev/null 2>&1; then
    not_after="$(awk '/-----BEGIN CERTIFICATE-----/{f=1} f{gsub(/\r/,""); sub(/^[ \t]+/,""); print} /-----END CERTIFICATE-----/{if(f) exit}' "$file" \
      | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    if [ -n "$not_after" ]; then
      end_ts="$(date -u -d "$not_after" +%s 2>/dev/null || true)"
      if [ -n "$end_ts" ]; then
        now_ts="$(date -u +%s)"
        echo $(( (end_ts - now_ts) / 86400 ))
        return 0
      fi
    fi
  fi
  # Zero-dependency fallback for Android (no openssl): parse 2nd ASN.1 UTCTime/GeneralizedTime
  b64_cmd="base64 -d"
  if ! printf 'dGVzdA==' | base64 -d >/dev/null 2>&1; then
    b64_cmd="busybox base64 -d"
  fi
  raw_time="$(awk '/-----BEGIN CERTIFICATE-----/{f=1; next} /-----END CERTIFICATE-----/{if(f) exit} f{gsub(/[ \t\r]/,""); print}' "$file" \
    | $b64_cmd 2>/dev/null | tr -cd '0-9A-Z' | grep -oE '[0-9]{12}Z|[0-9]{14}Z' | sed -n '2p' || true)"
  # Better binary-safe extraction using strings if available
  if command -v strings >/dev/null 2>&1 || [ -x /data/adb/ksu/bin/busybox ]; then
    str_cmd="strings"
    command -v strings >/dev/null 2>&1 || str_cmd="/data/adb/ksu/bin/busybox strings"
    cand="$(awk '/-----BEGIN CERTIFICATE-----/{f=1; next} /-----END CERTIFICATE-----/{if(f) exit} f{gsub(/[ \t\r]/,""); print}' "$file" \
      | $b64_cmd 2>/dev/null | $str_cmd 2>/dev/null | grep -oE '[0-9]{12}Z|[0-9]{14}Z' | sed -n '2p' || true)"
    [ -n "$cand" ] && raw_time="$cand"
  fi
  [ -n "$raw_time" ] || return 1
  if [ "${#raw_time}" -eq 13 ]; then
    yy="$(printf '%s' "$raw_time" | cut -c1-2)"
    if [ "$yy" -ge 50 ]; then raw_time="19${raw_time}"; else raw_time="20${raw_time}"; fi
  fi
  date_cmd="date"
  if [ -x /data/adb/ksu/bin/busybox ]; then
    date_cmd="/data/adb/ksu/bin/busybox date"
  elif command -v busybox >/dev/null 2>&1; then
    date_cmd="busybox date"
  fi
  end_ts="$($date_cmd -u -D '%Y%m%d%H%M%SZ' -d "$raw_time" +%s 2>/dev/null || true)"
  [ -n "$end_ts" ] || end_ts="$(date -u -d "$(printf '%s' "$raw_time" | sed 's/^\(....\)\(..\)\(..\)\(..\)\(..\)\(..\)Z$/\1-\2-\3 \4:\5:\6/')" +%s 2>/dev/null || true)"
  [ -n "$end_ts" ] || return 1
  now_ts="$(date -u +%s)"
  echo $(( (end_ts - now_ts) / 86400 ))
  return 0
}

if [ "$PROVISION" -eq 1 ]; then
  SKIP_PROVISION=0
  if [ "$FORCE" -eq 0 ] && [ "$PROVISION_MIN_REMAIN_DAYS" -gt 0 ] 2>/dev/null && [ -s "$KEYBOX_PATH" ]; then
    REM_DAYS="$(cert_remaining_days "$KEYBOX_PATH" || true)"
    if [ -n "$REM_DAYS" ] && [ "$REM_DAYS" -ge "$PROVISION_MIN_REMAIN_DAYS" ] 2>/dev/null; then
      log "Keybox still valid for ${REM_DAYS}d (>= ${PROVISION_MIN_REMAIN_DAYS}d), skipping duckd provision."
      SKIP_PROVISION=1
    fi
  fi
  if [ "$SKIP_PROVISION" -eq 0 ]; then
    [ -x "$DUCKD_BIN" ] || die "duckd not executable: $DUCKD_BIN"
    log "Requesting device-backed RKP keybox via duckd..."
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN: would run $DUCKD_BIN rkp-device provision --acknowledge-limitations --output $KEYBOX_PATH"
    else
      PROV_OUT="$("$DUCKD_BIN" rkp-device provision --acknowledge-limitations --output "$KEYBOX_PATH" 2>&1)" || die "duckd rkp-device provision failed: $PROV_OUT"
    fi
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

upload_via() {
  mode="$1"
  case "$mode" in
    worker)
      command -v curl >/dev/null 2>&1 || { log "WARN: curl not found for worker upload"; return 1; }
      [ -n "${WORKER_URL:-}" ] || { log "WARN: WORKER_URL is not set"; return 1; }
      [ -n "${PUSH_TOKEN:-}" ] || { log "WARN: PUSH_TOKEN is not set"; return 1; }
      TARGET="${WORKER_URL%/}/${WORKER_KEY}"
      curl -fsS -X PUT \
        -H "Authorization: Bearer ${PUSH_TOKEN}" \
        -H "X-Content-SHA256: ${ENC_SHA}" \
        -H "Content-Type: application/octet-stream" \
        --data-binary "@${TMP_ENC}" \
        "$TARGET" >/dev/null || { log "WARN: Worker PUT failed"; return 1; }
      log "Uploaded via Worker (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}..., plain_sha256=${PLAIN_SHA%"${PLAIN_SHA#????????}"}..)"
      ;;
    rclone)
      command -v rclone >/dev/null 2>&1 || { log "WARN: rclone not found for rclone upload"; return 1; }
      [ -n "${RCLONE_REMOTE:-}" ] || { log "WARN: RCLONE_REMOTE is not set"; return 1; }
      RC_ARGS="--no-check-dest"
      [ -n "${RCLONE_CONFIG:-}" ] && [ -f "$RCLONE_CONFIG" ] && RC_ARGS="--config $RCLONE_CONFIG --no-check-dest"
      # shellcheck disable=SC2086
      rclone copyto $RC_ARGS "$TMP_ENC" "$RCLONE_REMOTE" || { log "WARN: rclone upload ciphertext failed"; return 1; }
      # shellcheck disable=SC2086
      rclone copyto $RC_ARGS "$TMP_SUM" "${RCLONE_REMOTE}.sha256" || { log "WARN: rclone upload sha256 failed"; return 1; }
      log "Uploaded via rclone (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}..)"
      ;;
    s3)
      command -v curl >/dev/null 2>&1 || { log "WARN: curl not found for s3 upload"; return 1; }
      [ -n "${S3_ENDPOINT:-}" ] || { log "WARN: S3_ENDPOINT is not set"; return 1; }
      [ -n "${S3_REGION:-}" ] || { log "WARN: S3_REGION is not set"; return 1; }
      [ -n "${S3_ACCESS_KEY_ID:-}" ] || { log "WARN: S3_ACCESS_KEY_ID is not set"; return 1; }
      [ -n "${S3_SECRET_ACCESS_KEY:-}" ] || { log "WARN: S3_SECRET_ACCESS_KEY is not set"; return 1; }
      S3_OBJ_KEY="${S3_KEY:-$WORKER_KEY}"
      S3_BASE="${S3_ENDPOINT%/}/${S3_OBJ_KEY}"
      SUM_SHA="$(sha256sum "$TMP_SUM" | awk '{print tolower($1)}')"
      curl -fsS -X PUT \
        --aws-sigv4 "aws:amz:${S3_REGION}:s3" \
        --user "${S3_ACCESS_KEY_ID}:${S3_SECRET_ACCESS_KEY}" \
        -H "x-amz-content-sha256: ${ENC_SHA}" \
        -H "Content-Type: application/octet-stream" \
        --data-binary "@${TMP_ENC}" \
        "$S3_BASE" >/dev/null || { log "WARN: S3 PUT ciphertext failed"; return 1; }
      curl -fsS -X PUT \
        --aws-sigv4 "aws:amz:${S3_REGION}:s3" \
        --user "${S3_ACCESS_KEY_ID}:${S3_SECRET_ACCESS_KEY}" \
        -H "x-amz-content-sha256: ${SUM_SHA}" \
        -H "Content-Type: text/plain" \
        --data-binary "@${TMP_SUM}" \
        "${S3_BASE}.sha256" >/dev/null || { log "WARN: S3 PUT sha256 failed"; return 1; }
      log "Uploaded via S3 (cipher_sha256=${ENC_SHA%"${ENC_SHA#????????}"}..)"
      ;;
    *)
      log "WARN: Unsupported transport: $mode (expected worker, rclone, or s3)"
      return 1
      ;;
  esac
}

SUCCESS_COUNT=0
if upload_via "$TRANSPORT"; then
  SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
fi
if [ -n "$BACKUP_TRANSPORT" ] && [ "$BACKUP_TRANSPORT" != "$TRANSPORT" ]; then
  if upload_via "$BACKUP_TRANSPORT"; then
    SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
  fi
fi
[ "$SUCCESS_COUNT" -gt 0 ] || die "All configured transports failed"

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
