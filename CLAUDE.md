@AGENTS.md

## Guardrail Quick Reference

- **Authoritative Rules**: Follow `AGENTS.md` (single source of truth for compliance boundaries, execution laws, and platform invariants).
- **Primary References**: `docs/SunDeck_PRD.md`, `docs/PROTOCOL.md`, and `packages/protocol-schemas/`.
- **Non-Negotiables**:
  - Zero Sunshine/Moonlight source, headers, or libraries in-repo; process-boundary integration only.
  - Dependency whitelist: `MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `Zlib`, `BSL-1.0` only (no GPL/AGPL/static-LGPL; no Qt; no Go/Wails).
  - Windows stack: `C++20 + CMake + vcpkg + Win32 + WebView2`.
  - Atomic backup (`sunshine.conf.bak`) + `rename(2)` before editing Sunshine configs; redact tokens/PINs/clipboard bodies in logs; verify each Milestone locally before moving to the next.
