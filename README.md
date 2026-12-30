# kbx-bridge

Encrypted, atomic `keybox.xml` synchronization for rooted Android devices running `Duck-ToolBox` and `TrickyStore` (KernelSU / APatch / Magisk).

## Architecture

```text
Producer (single device, guarded by PRODUCER_MODEL)
  duckd rkp-device provision --acknowledge-limitations --output <KEYBOX_PATH>
    -> Remaining validity check (skip when notAfter >= PROVISION_MIN_REMAIN_DAYS)
    -> SHA-256 change detection
    -> Client-side encryption (age)
    -> Dual-write PUT to:
         1. Primary: Cloudflare Worker + R2 gateway (worker/)
         2. Backup (optional): Direct S3 via curl --aws-sigv4 or rclone

Consumers (including the producer itself when LOCAL_SYNC_AFTER_PUSH=1)
  busybox crond (managed by module/)
    -> GET ciphertext + SHA-256 from primary transport
    -> Automatic failover to BACKUP_TRANSPORT on failure
    -> Verify SHA-256 digest
    -> Decrypt locally (age)
    -> Validate <AndroidAttestation> XML structure
    -> Backup previous keybox.xml.bak & atomic mv (chmod 600)
```

Using the Cloudflare Worker + R2 gateway (`worker/`) keeps S3/R2 credentials completely off mobile devices. Consumers only hold a read-only Bearer token and the `age` decryption identity.

## Prerequisites

- **Producer**: Rooted Android device with `duck-toolbox` (`duckd`), `age`, `curl`, and `sha256sum`.
- **Consumer**: Rooted Android device with `tricky_store`, `busybox` (`crond`), `sha256sum`, `curl` (or `rclone`), and `age`.
- **Devices without `/system/bin/curl`**: Place a static `curl` arm64 binary (plus `cacert.pem` and a `ping`-based `--resolve` wrapper if `/etc/resolv.conf` is absent) under `/data/adb/sync-keybox/bin/`.

## Quick start

### 1. Generate an `age` keypair (once)

```bash
age-keygen -o keybox-identity.txt
# Copy the public key (age1...) to AGE_RECIPIENT on the producer
# Copy keybox-identity.txt securely to each consumer (chmod 600)
```

### 2. Deploy the Cloudflare Worker + R2 gateway

```bash
cd worker
npx wrangler r2 bucket create kbx-bridge
npx wrangler secret put PUSH_TOKEN   # Producer-only write token
npx wrangler secret put PULL_TOKEN   # Consumer read-only token
npx wrangler deploy
```

### 3. Local testing without deploying to Cloudflare

Run the stdlib-only local test gateway that mirrors `worker/src/index.js`:

```bash
PUSH_TOKEN=dev-push PULL_TOKEN=dev-pull \
  python3 scripts/local-test-server.py --host 127.0.0.1 --port 18787
```

Pair it with `adb reverse tcp:18787 tcp:18787` and set `WORKER_URL=http://127.0.0.1:18787` in your device test config.

### 4. Configure producer and consumers

Copy `config.example.env` to `/data/adb/sync-keybox/sync-keybox.env` (`chmod 600`) on each device and fill in the values.

- **Optional dual-write and automatic failover**: Set `BACKUP_TRANSPORT=s3` along with `S3_ENDPOINT`, `S3_REGION`, `S3_KEY`, `S3_ACCESS_KEY_ID`, and `S3_SECRET_ACCESS_KEY` (uses native `curl --aws-sigv4`).
- **On the producer (guarded by `PRODUCER_MODEL`)**:

  ```sh
  sh /data/adb/sync-keybox/push-keybox.sh --config /data/adb/sync-keybox/sync-keybox.env --provision
  sh /data/adb/sync-keybox/install-cron.sh --role both --schedule "0 */12 * * *"
  ```

- **On each consumer**:

  ```sh
  sh /data/adb/sync-keybox/pull-keybox.sh --config /data/adb/sync-keybox/sync-keybox.env
  sh /data/adb/sync-keybox/install-cron.sh --role pull --schedule "0 */12 * * *"
  ```

### 5. Install the Magisk / KernelSU module for `crond` auto-start

Build the flashable zip from `module/`:

```bash
python3 scripts/build-module.py
# Output: dist/kbx-bridge-v0.1.0.zip
```

Install the zip via Magisk / KernelSU / APatch. On boot, `module/service.sh` waits for `sys.boot_completed=1`, ensures `/data/adb/sync-keybox/cron/root` exists, and launches `busybox crond -c /data/adb/sync-keybox/cron` without creating duplicates.

### 6. TrickyStore setup and monthly security patch sync

`scripts/ensure-trickystore.sh` runs automatically during `pull-keybox.sh` (and after `push-keybox.sh` when `LOCAL_SYNC_AFTER_PUSH=1`). It ensures `/data/adb/tricky_store/` exists, optionally installs a local TrickyStore module zip (`--install-zip` / `TRICKYSTORE_ZIP`), and atomically updates `security_patch.txt` to the 1st of the current month (`YYYY-MM-01`):

```ini
system=prop
boot=2026-12-01
vendor=2026-12-01
```

## Development

```bash
node --test tests/test_worker.mjs
python3 -m unittest discover -s tests -p "test_*.py" -v
sh -n scripts/*.sh module/*.sh
python3 -m py_compile scripts/build-module.py scripts/local-test-server.py
```

## Security notes

- Never commit `sync-keybox.env`, `keybox-identity.txt`, `keybox.xml`, or any S3/R2 tokens.
- Always encrypt `keybox.xml` client-side before uploading to object storage.
- Keep `PROVISION_MIN_REMAIN_DAYS` enabled (default `4`) to avoid unnecessary RKP provisioning calls.

## License

MIT
