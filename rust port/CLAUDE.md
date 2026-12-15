# Emotion Overlay: Rust port (branch `rust-port`)

This branch rewrites Emotion Overlay from Python into Rust as a Tauri 2 desktop app.
The Python app in `src/emotion_overlay/` is the reference implementation and stays
untouched until the Rust version matches it. The full plan, with phases and
checklists, is in `RUST_PORT_PLAN.md`. Read it before starting any work, and tick
items off there as they're done.

## What the app does (one paragraph)

Mic audio is split into sentences by Silero VAD, transcribed by Whisper, and scored
for emotion two ways: the words (a DistilRoBERTa text model) and the tone of voice
(a Vox-Profile WavLM model). The scores are fused, adjusted by the user's
calibration, and run through a state machine that decides which emotion to show.
An image picker chooses the user's image for that emotion and a local server pushes
it over a WebSocket to an overlay page in OBS. Extras: word triggers, slang
handling, hotkeys, OBS scene/filter control, quick and long-recording calibration,
backup/import, Live Subtitles link.

## Hard rules

1. **The web UI does not change.** `web/` (setup, overlay, subtitles pages) must work
   unmodified against the Rust server. Every route, query parameter, status code,
   JSON field name and WebSocket message shape stays exactly as the Python server
   produces it. `docs/api-contract.md` (made in Phase 0) is the source of truth.
2. **Existing users' data loads as-is.** Same `config.yaml` schema and
   `config_version` migrations, same `data/` layout (image manifest, triggers.json,
   calibration store), same per-user folders as `paths.py`. Don't use Tauri's
   default app-data folder.
3. **Parity is tested, not assumed.** Pure logic is checked against golden JSON
   fixtures generated from the Python code (`tools/golden/`). Model outputs are
   checked against Python reference outputs on the same audio and text.
4. **Security behaviour carries over in full:** Host check, Origin check on
   state-changing requests and WebSocket upgrades, CSP and other headers
   (`server/security.py`); SSRF protection on every fetched URL and every redirect
   (`fetch.py`); untrusted-zip handling on import (`backup.py`); content-based image
   validation with size limits (`images.py`). Port the comments that explain why.
5. **Privacy promises carry over:** audio never leaves the PC, transcripts are only
   logged at debug level, nothing goes online after the first model download
   (cache first, like `model_cache.py`).
6. **Never commit model files** (`*.onnx`, `*.bin`, `*.safetensors` are gitignored).
   Models are downloaded at first run.
7. **No `unsafe`** outside FFI wrappers that need it, each with a `// SAFETY:` note.
8. **Writing style:** don't use em dashes in docs, comments, commit messages or UI text.

## Layout (Cargo workspace)

```
Cargo.toml                 workspace
crates/
  eo-core/                 pure logic: emotions, fusion, state machine, transcript
                           window, slang, trigger matching, calibration maths,
                           personalize, long-form auto bias. No I/O, no clocks.
  eo-config/               config schema, load/save, migrations, live settings
  eo-store/                images, triggers, calibration store, backup zip
  eo-audio/                cpal capture, rtrb ring buffer, rubato resampling,
                           device listing and pick-by-name, utterance segmenter
  eo-models/               Silero VAD, Whisper (whisper-rs), text and voice
                           models (ort + tokenizers), device selection, hf-hub
  eo-pipeline/             the actors that wire audio -> models -> state
  eo-server/               axum routes, WebSocket hub, security middleware,
                           embedded web/ (rust-embed)
  eo-integrations/         OBS (obws), Live Subtitles probe, URL fetch, media decode
src-tauri/                 Tauri 2 app: tray, window, single instance, hotkeys, CLI
tools/golden/              Python scripts that dump golden fixtures (Phase 0)
tools/export/              Python scripts that export models to ONNX/GGML (Phase 0)
```

## Commands

- Build: `cargo build --workspace`
- Test: `cargo test --workspace`
- Lint: `cargo clippy --workspace --all-targets -- -D warnings` and `cargo fmt --check`
- Run the app: `cargo tauri dev` (from repo root, needs the Tauri CLI)
- Regenerate golden fixtures: `uv run python tools/golden/dump_all.py`
- Python reference app: `uv run emotion-overlay` (still works on this branch)

Run build, clippy and the tests before every commit. Commit in small steps with
clear messages, one checklist item (or a few small ones) per commit.

## Working notes

- When porting a module, read the Python file in full first, including comments:
  they record real bugs that were fixed (stale PortAudio device lists, Whisper
  hallucinating "Thank you." on noise, faster-whisper hanging on a second CUDA
  attempt, provisional-window rules in the state machine).
- Keep the Python file's module docstring as the Rust module's `//!` doc, updated.
- Prefer channels and owned state over shared locks. Where state must be shared,
  use `ArcSwap` for read-mostly data (models, config) and atomics for flags.
- Live-editable settings: the Python code mutates config objects in place so every
  component sees edits. In Rust, keep the config in an `ArcSwap` and have each
  component load it when it needs it (per frame or per utterance), never cache it.
- Ask the user before: adding a heavy native dependency not in the plan, changing
  any user-visible behaviour, or rehosting a model file anywhere public.
