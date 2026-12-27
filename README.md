# sync-keybox

Encrypted, atomic `keybox.xml` synchronization for Android root devices running `Duck-ToolBox` and `TrickyStore` (KernelSU / APatch / Magisk).

## Architecture

```text
Producer (e.g., Xiaomi-17 / SM8850)
  duckd rkp-device provision (optional)
    -> SHA-256 change detection
    -> Client-side encryption (age, preferred)
    -> PUT to private S3/R2 (via Cloudflare Worker gateway or rclone)

Consumers (e.g., Redmi-K70E, Xiaomi-Pad-7-Pro)
  busybox crond
    -> GET ciphertext + SHA-256 (curl / busybox wget / rclone)
    -> Verify SHA-256 digest
    -> Decrypt locally (age)
    -> Validate <AndroidAttestation> XML structure
    -> Backup previous keybox.xml.bak & atomic mv (chmod 600)
```

Using the optional Cloudflare Worker + R2 gateway (`worker/`) keeps S3/R2 credentials completely off mobile devices. Consumers only hold a read-only Bearer token and the `age` decryption identity.

## Prerequisites

- **Producer**: Android device with root + `duck-toolbox` (`duckd`), plus `age` (recommended) or `rclone` (if pushing directly to S3/R2 without the Worker gateway).
- **Consumer**: Android device with root + `tricky_store`, `busybox` (`crond`), `sha256sum`, `curl` (or `rclone`), and `age`.
- **Note for devices without `/system/bin/curl`**: Install a static `curl` or `rclone` arm64 binary (for example, under `/data/adb/sync-keybox/bin/`), since stock `busybox wget` on Android often lacks full TLS 1.3 / SNI support.

## Quick start

### 1. Generate an `age` keypair (once)

```bash
age-keygen -o keybox-identity.txt
# Copy the public key (age1...) to AGE_RECIPIENT on the producer
# Copy keybox-identity.txt securely to each consumer (chmod 600)
```

### 2. Deploy the optional Cloudflare Worker + R2 gateway

```bash
cd worker
npx wrangler r2 bucket create sync-keybox
npx wrangler secret put PUSH_TOKEN   # Producer-only write token
npx wrangler secret put PULL_TOKEN   # Consumer read-only token
npx wrangler deploy
```

### 3. Configure producer and consumers

Copy `config.example.env` to `/data/adb/sync-keybox/sync-keybox.env` (`chmod 600`) on each device and fill in the values.

- **On the producer (`Xiaomi-Pad-7-Pro` / `24091RPADC`, also acts as consumer)**:

  ```sh
  sh /data/adb/sync-keybox/push-keybox.sh --config /data/adb/sync-keybox/sync-keybox.env
  # Optional: generate a fresh keybox with duckd before pushing
  sh /data/adb/sync-keybox/push-keybox.sh --config /data/adb/sync-keybox/sync-keybox.env --provision
  # Install both push and pull schedules
  sh /data/adb/sync-keybox/install-cron.sh --role both --schedule "0 */12 * * *"
  ```

- **On each consumer (`Xiaomi-17`, `Redmi-K70E`)**:

  ```sh
  sh /data/adb/sync-keybox/pull-keybox.sh --config /data/adb/sync-keybox/sync-keybox.env
  # Install periodic sync (default: every 12 hours)
  sh /data/adb/sync-keybox/install-cron.sh --role pull --schedule "0 */12 * * *"
  ```

### 4. TrickyStore setup and monthly security patch sync

`scripts/ensure-trickystore.sh` runs automatically during `pull-keybox.sh` (and after `push-keybox.sh` when `LOCAL_SYNC_AFTER_PUSH=1`). It ensures `/data/adb/tricky_store/` exists, optionally installs a local TrickyStore module zip (`--install-zip` / `TRICKYSTORE_ZIP`), and updates `security_patch.txt` atomically to the 1st of the current month (`YYYY-MM-01`):

```ini
system=prop
boot=2026-12-01
vendor=2026-12-01
```

## Security notes

- Never commit `sync-keybox.env`, `keybox-identity.txt`, `keybox.xml`, or any S3/R2 tokens.
- Always encrypt `keybox.xml` client-side before uploading to object storage.
- Avoid aggressive rotation schedules across many devices to reduce unnecessary RKP provisioning calls.

## License

MIT
