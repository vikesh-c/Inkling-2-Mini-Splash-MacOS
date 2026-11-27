# Security

## Reporting a vulnerability

Use GitHub's private vulnerability reporting (the Security tab's "Report a vulnerability" button). Include the affected script or config, how to reproduce the problem, its impact, and a suggested fix if you have one. There is no bounty program.

## Design

- **Loopback only.** The server listens on `127.0.0.1`; `start.sh` and `bootstrap.sh` refuse any other host, even one set in a local `config/profile.json`.
- **Authenticated.** An API key is created once, stored outside the repo at mode `0600`, and handed to Splash through the environment, never as a command-line argument. The recipe's own curl calls receive the key on standard input, so it does not appear in `ps`.
- **Pinned.** Model and draft are pinned to full commit hashes, every pinned file is checked against its size and sha256, and `start.sh` refuses to serve any other revision. Every later start is offline.
- **Tested versions only.** `bootstrap.sh` and `start.sh` refuse a Splash version other than the tested one, and `bootstrap.sh` refuses a Mac older than an M3, unless `SPLASH_ALLOW_UNTESTED=1` is set.
- **No half-started server.** If a start-up check fails, `start.sh` stops the server it launched.
- **No sudo.** Nothing in this repo changes a system setting.
- **Checked in CI.** `validate.sh` rejects API keys, tokens, private keys, absolute user paths and tailnet addresses.

One trust boundary: Splash has no install command, so the first run needs one online start, which downloads and loads the files before the sha256 checks run. Up to that point the commit pins are the control.

## Not accepted

- Committing an API key, token or private key.
- Binding to a public interface.
- Dropping the revision pins or the sha256 checks without updating the README.
- Raising the memory budget without re-measuring the README's memory section.
