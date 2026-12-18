# Security Policy

FBD is a small MIT-licensed display utility; there is no dedicated security
team.

## Reporting a vulnerability

- **Public repo (issues):** open a GitHub issue at
  https://github.com/FisiFla/FBD/issues with `[security]` in the title.
  Do **not** include exploit details in a public issue — describe the
  affected area and how to reproduce privately instead.
- **Private disclosure:** email the maintainer via the address in the git
  history / release notes, or open a draft PR fixing the issue.

## What we care about

- The local HTTP API (`127.0.0.1`) auth token handling and its
  constant-time comparison. The token (and the LG TV pairing key) live in the
  login Keychain (generic password, service `dev.fisifla.fbd`, this-device-only),
  not in UserDefaults; token generation fails closed (no token = API refuses
  all requests). The server answers only to `Host: 127.0.0.1|localhost|[::1]:<port>`
  and rejects any request carrying an `Origin` header, and emits no CORS
  headers, to block DNS rebinding and browser access. Concurrent connections
  are capped.
- `fbdcli` never sends the token. It finds the app through a port number in
  UserDefaults, so its request may reach some other listener; it sends an
  `X-FBD-Signature` instead (HMAC-SHA256 over a timestamp, the method, the path
  and the body, keyed with the token, valid for 30 seconds). The plain token
  headers remain for your own scripts — send them only to a port you know is
  FBD. A captured signature can be replayed for the same request within those
  30 seconds; it cannot be turned into a different request or into the token.
- Automation rules are stored in UserDefaults, which any process running as you
  can write, so a stored rule is not trusted by itself. The app runs a rule on
  its event only if it carries a seal (HMAC-SHA256, key in the login Keychain)
  made when you added or approved that exact rule in Settings → Automation. A
  rule added with `fbdcli automation add`, or edited outside the app, is listed
  as "Not approved" and does not run until you approve it. There is no
  fallback: without the key, or with a seal that does not verify, nothing runs.
- Automation scripts: `FBD_DISPLAY_NAME` and `FBD_DISPLAY_IDENTITY` are
  sanitised to ASCII letters, digits, space and `- _ . ( )` before being
  exported to shell rules. URL automation rules are restricted to `http`,
  `https`, and `shortcuts` URLs passed after `--` to `/usr/bin/open`.
- Unsigned builds are identified by their code hash, so an updated binary is a
  *different* client to the Keychain: the token item's access control list
  prompts again after every update. The read happens off the main thread, so
  the prompt never freezes the app, and the request that needed the token
  fails with 401 until it is answered. FBD does not widen the item's ACL to
  avoid the prompt — a signed build ([#6](https://github.com/FisiFla/FBD/issues/6))
  keeps the grant across updates instead.
- Network TV/AVR control (LG webOS, Samsung Tizen, Philips jointSPACE,
  Yamaha AVR) speaks those devices' plaintext LAN protocols (`ws://`,
  `http://`). Pairing keys and commands are readable by anyone on the same
  network; use it on networks you trust. Host validation rejects loopback,
  unspecified, and link-local metadata addresses (`127.0.0.0/8`, `::1`,
  `0.0.0.0`, `169.254.169.254`, `localhost`).
- `fbd://` URLs are logged without their query, which carries the token.
- Secrets: never commit `.env` files or tokens; the repo gitignores them.
- Private-API usage: every private symbol is a forward-compatibility risk —
  see `docs/PRIVATE_APIS.md`.

## Scope

This policy covers the FBD app, `fbdcli`, and the release workflows. It does
not cover macOS itself or third-party frameworks (Sparkle, SkyLight).
