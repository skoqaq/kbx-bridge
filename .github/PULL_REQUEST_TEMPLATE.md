## Summary

Describe what changed and why.

## Verification

- [ ] `node --test tests/test_worker.mjs`
- [ ] `python3 -m unittest discover -s tests -p "test_*.py" -v`
- [ ] `sh -n scripts/*.sh module/*.sh`
- [ ] No secrets, tokens, or `keybox.xml` files included
