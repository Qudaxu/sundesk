# SunDeck Protocol Schemas

Authoritative JSON Schema (Draft 2020-12) definitions shared across `apps/mac-companion`, `apps/mac-cli`, and `apps/win-companion`.

See [docs/PROTOCOL.md](../../docs/PROTOCOL.md) for wire transport, TLS pinning, anti-loop state rules, remote control semantics, bidirectional file transfer, and HTTP headers.

## Generation 2

Use [g2](g2/) for network traffic. Validate [samples](samples/) from the repository root with `uv run --with jsonschema==4.26.0 scripts/verify-protocol.py`. The root schemas retain beta payloads, IPC, license format and definitions explicitly referenced by G2.

## Beta Schema Index

| File | Scope |
| :--- | :--- |
| `common-error.schema.json` | Canonical `ErrorCode` enum, `ErrorDetail`, and `ErrorResponse` envelope |
| `ipc.schema.json` | Local Unix Domain Socket IPC (`session_start`, `session_stop`, `status`) |
| `pairing.schema.json` | 6-digit PIN pairing (`POST /api/v1/pair`) and server status (`GET /api/v1/status`, including `license_key` & V1.0 capabilities) |
| `sunshine-pair.schema.json` | Bearer-authenticated Sunshine 4-digit PIN proxy (`POST /api/v1/sunshine/pair`) |
| `clipboard.schema.json` | WebSocket clipboard sync frames (`clipboard_sync` with text & HTTP Blob image ref, `clipboard_ack`, `ping`, `pong`, `error`) |
| `remote-control.schema.json` | WebSocket remote control & host state sync frames (`remote_control_request`, `remote_state_sync`) |
| `file-transfer.schema.json` | WebSocket Mac → Win file delivery signaling (`file_offer`, `file_transfer_ack`) paired with `GET /api/v1/files/download/<transfer_id>` |
| `ws-envelope.schema.json` | Unified WebSocket frame envelope (`oneOf` union of all `/api/v1/ws` message types) |
| `file-upload.schema.json` | HTTP multipart upload (`POST /api/v1/files/upload`) and clipboard blob (`POST /api/v1/blobs`) responses |
| `keymap.schema.json` | Legacy M2 Windows keymap schema (retained for reference; M3+ routes keymapping exclusively via macOS B2 `CGEventTap`) |
| `license.schema.json` | Ed25519 single-line offline license key (`SUNDECK1.<payload_b64>.<sig_b64>`) and decoded payload |
