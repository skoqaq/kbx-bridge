# Security Policy

## Supported Versions

Only the latest commit on the `main` branch is actively supported.

## Reporting a Vulnerability

Do not open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately via GitHub's **Private vulnerability reporting** ("Security" -> "Advisories" -> "Report a vulnerability") on this repository. Include reproduction steps, affected files, and impact assessment.

## Credential Hygiene

If you accidentally expose a `PUSH_TOKEN`, `PULL_TOKEN`, AWS IAM key, or `age` private identity:

1. Rotate the token or IAM key immediately.
2. Generate a new `age` keypair and re-encrypt the remote payload.
3. Update `/data/adb/sync-keybox/sync-keybox.env` (`chmod 600`) on each device.
