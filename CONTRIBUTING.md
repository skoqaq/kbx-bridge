# Contributing

Contributions are welcome. Please keep changes minimal, focused, and free of any secrets or device-specific credentials.

## Local checks

Before opening a pull request, run:

```bash
node --test tests/test_worker.mjs
python3 -m unittest discover -s tests -p "test_*.py" -v
sh -n scripts/*.sh module/*.sh
python3 -m py_compile scripts/build-module.py scripts/local-test-server.py
python3 scripts/build-module.py
```

## Guidelines

- Never commit `.env` files (other than `config.example.env`), private keys, `keybox.xml`, or real cloud tokens.
- Keep shell scripts POSIX `sh` compatible so they run cleanly under Android `toybox`/`busybox`.
- Use LF line endings for all `.sh` files.
- Open a pull request against `main` and ensure CI checks pass.
