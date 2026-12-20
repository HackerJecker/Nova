# Changelog

All notable changes to Nova are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com); versioning is SemVer.

## [0.1.0] — initial release

### Added
- **Cloudflare Worker control plane** (`backend/`): Connect-JSON RPC
  (`nova.v1.Api`, 17 unary RPCs), Google + GitHub one-click OAuth, JWT access
  tokens (15 min) with rotating hashed refresh tokens (30 days), R2 streaming
  with HMAC-signed 1-hour range-capable URLs, WebSocket job progress hub,
  HMAC-verified runner callbacks.
- **Official website** (`ui/public/`): vanilla-JS PWA — landing page with
  click-auth buttons, library, search + acquire, live jobs feed, settings,
  player with resume and automatic SRT→WebVTT subtitles. Payload gated at
  120 KB gzipped in CI.
- **Job runners** (`.github/workflows/acquire.yml`, `subtitle.yml`):
  `repository_dispatch`-triggered — aria2c download, MKV→MP4 remux, Groq
  Whisper ASR in 10-minute chunks, agentic line-by-line translation (the LLM
  never sees timestamps), R2 upload, optional Google Drive mirror, HMAC
  finalize callback.
- **API contract** (`proto/nova/v1/nova.proto`) with optional `buf generate`
  config for typed clients.
- **Rust core** (`core/`): SRT parsing, release scoring, stream-token signing
  — mirrors of the Worker algorithms, with tests.
- **CI/CD**: `ci.yml` (typecheck, unit tests, budget gate, dry-run build,
  artifacts), `deploy.yml` (provision D1/R2 → migrate → deploy → sync secrets
  on every push to main), `release.yml` (tagged releases with bundle assets).
- **Bootstrap**: `bootstrap/setup.sh` — clone-to-live in one command with
  `wrangler login` (no manual Cloudflare credentials).
- Tests: backend (vitest), Rust core (cargo test), subtitle pipeline (unittest).
