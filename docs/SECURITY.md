# Security & privacy

## Network exposure
- The API listens on port 5780 with **TLS**, using a per-install ECDSA P-256 self-signed certificate. The certificate's private key is protected with DPAPI.
- It is meant **only** for your local network or a private VPN (Tailscale or WireGuard). The docs and the UI say never to port-forward it. **Settings → Mobile API** can restrict it to loopback.
- The Python worker and Ollama listen on loopback only. The worker also requires a random bearer token.

## Device pairing
- Pairing codes have 8 digits. Each code works once, lasts 5 minutes and locks after 5 wrong attempts. The server also limits attempts to 10 every 10 minutes per IP address.
- Device tokens are 256-bit random values. The server stores only their SHA-256 hash. Revoking a device on the PC takes effect immediately.
- The iPhone pins the certificate fingerprint, which the user confirms against the PC during pairing, and stores the token in the Keychain (`AfterFirstUnlockThisDeviceOnly`).
- Access levels are **owner**, **family** and **viewer**. Only the owner can change data: approve or reject findings, merge, run research or manage skills.

## Privacy enforcement (server-side)
- `PrivacyPolicy.CanView` is applied to every person and every relationship chain the API returns.
  - **Minors** are visible to the owner only.
  - **Living people** need `family` or `public` visibility before a non-owner can see them.
- **Guardian** blocks automated research on living private individuals and minors. Revoking consent blocks that person's tasks.
- Online content is treated as untrusted input and sanitised before storage. It never becomes a "verified" fact without independent corroboration or owner approval.

## Media
- Media is processed only with an explicit processing permission (owned / authorized / public record).
- There is **no facial identification of unknown people**. Being photographed together is never treated as evidence of a relationship. Statements found in media become *proposed* leads with quotes and timestamps.

## Social accounts
- Only official OAuth or your own data exports are used. Raw passwords are never stored. Tokens are kept in DPAPI-protected storage on Windows.
- A mutual follow is recorded as `mutual_follow`. A *confirmed_friend* is created only when you confirm it.
- No scraping, and no bypassing private accounts, CAPTCHAs or rate limits.

## Evolution Lab sandbox
Skills run in a separate Python process (`-I -S -B`):
- an empty environment and a temporary working directory, with a timeout
- static AST checks: an import allow-list, no dunder escapes, no eval/exec/open
- a PEP 578 audit hook that blocks file, network, process, ctypes and introspection access beyond the granted permissions
- a result line tagged with a per-run nonce, and a memory limit on POSIX

A skill installs only when its tests pass **and** the owner approves it. Skills are disabled automatically after repeated errors, and every version can be rolled back.
