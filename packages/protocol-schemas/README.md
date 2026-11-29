# SunDeck Protocol Schemas

Authoritative JSON Schema (Draft 2020-12) definitions shared across `apps/mac-companion`, `apps/mac-cli`, and `apps/win-companion`.

See [docs/PROTOCOL.md](../../docs/PROTOCOL.md) for wire transport, TLS pinning, anti-loop state rules, and HTTP headers.

## Schema Index

| File | Scope |
| :--- | :--- |
| `common-error.schema.json` | Canonical `ErrorCode` enum, `ErrorDetail`, and `ErrorResponse` envelope |
| `ipc.schema.json` | Local Unix Domain Socket IPC (`session_start`, `session_stop`, `status`) |
| `pairing.schema.json` | 6-digit PIN pairing (`POST /api/v1/pair`) and server status (`GET /api/v1/status`, including `license_key` distribution) |
| `clipboard.schema.json` | WebSocket clipboard sync frames (`clipboard_sync` with text & HTTP Blob image ref, `clipboard_ack`, `ping`, `pong`, `error`) |
| `file-upload.schema.json` | HTTP multipart upload (`POST /api/v1/files/upload`) and clipboard blob (`POST /api/v1/blobs`) responses |
| `keymap.schema.json` | Legacy M2 Windows keymap schema (retained for reference; M3+ routes keymapping exclusively via macOS B2 `CGEventTap`) |
| `license.schema.json` | Ed25519 single-line offline license key (`SUNDECK1.<payload_b64>.<sig_b64>`) and decoded payload |
