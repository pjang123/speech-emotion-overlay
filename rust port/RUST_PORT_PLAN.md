# Rust port plan

Goal: the same app, rewritten in Rust as a Tauri 2 desktop app, with these gains:

| Gain | How |
|---|---|
| One installer, no Python, no PyTorch, much smaller download | Rust binary + ONNX Runtime + whisper.cpp; `web/` embedded |
| AMD, Intel and Apple GPUs supported, not "untested" | whisper.cpp Vulkan/Metal; ONNX Runtime DirectML/CoreML |
| Real-time-safe audio, no dropped blocks | lock-free ring buffer in the audio callback, proper resampler |
| Concurrency bugs caught at compile time | actors with typed channels, `ArcSwap`, atomics |
| Hotkeys on Windows, macOS and Linux (X11) | `tauri-plugin-global-shortcut` |
| Typed WebSocket messages | serde tagged enums, snapshot-tested against Python |
| No console window to keep open | Tauri window plus tray icon, close-to-tray |

Non-goals: changing the web UI, changing models, changing what's detected or how
it's decided. Latency should end up equal or slightly better; it's dominated by the
400 ms end-of-sentence pause and model inference, which are native code already.

Each phase ends with something that builds, passes its tests and is committed.

---

## Phase 0: Reference material (Python side)

The Python repo has no committed test suite, so parity needs fixtures first.

- [ ] Create `docs/api-contract.md` from `server/app.py`, `server/hub.py`,
      `server/display.py`, `pipeline.py` and the three JS files: every route
      (method, path, request body, response body, status codes, errors) and every
      WebSocket message type (`status`, `vad`, `debug`, `state`, `calibration`,
      `longform`, `obs`, `subtitles`, and any others found), with example JSON.
      Note which types are debug-only (`hub.DEBUG_TYPES`).
- [ ] `tools/golden/`: scripts that run the Python functions on many inputs and dump
      JSON fixtures into `tests/golden/` for:
  - [ ] `fusion.score_utterance` and `apply_bias` (random and edge-case scores)
  - [ ] `state_machine` traces: sequences of (scores, now, provisional, activity,
        tick) events with several configs, recording every emitted state
  - [ ] `classify/window.TranscriptWindow`
  - [ ] `slang.plain_english`, `slang.canonical`, `triggers.match`, `normalize`
  - [ ] `audio/vad.UtteranceSegmenter` fed synthetic speech-probability sequences
        (fake `speech_prob`), recording utterance boundaries, pauses, forced cuts
  - [ ] `audio/capture.resample` and `pick_device`
  - [ ] `calibration.fit_bias`, `calibrate`, `loo_scores`
  - [ ] `personalize.personalize`
  - [ ] `longform.auto_voice_bias`
  - [ ] `images.prefer_tier` and the display picker in `server/display.py`
  - [ ] `config` migrations from every old `config_version`
  - [ ] JSON of every WebSocket message type and every API response (start the
        server with fake models, record real responses)
- [ ] `tools/export/`: model exports, run once on the dev PC:
  - [ ] Silero VAD: use the `silero_vad.onnx` that ships inside the `silero_vad`
        pip package. Note how `silero_vad`'s ONNX wrapper feeds it (state tensor,
        sample rate input, the 64-sample context it prepends at 16 kHz).
  - [ ] Text model `j-hartmann/emotion-english-distilroberta-base`: ONNX export
        (fp32; plus fp16 for GPU) and `tokenizer.json` (save a fast tokenizer).
  - [ ] Voice model `tiantiaf/wavlm-large-categorical-emotion`: reuse
        `classify/onnx_voice.convert` for the int8 CPU copy; also export an fp16
        copy for GPU. Keep `vox_profile.normalise` behaviour documented, it must
        be reimplemented in Rust.
  - [ ] Whisper: use whisper.cpp GGML files (`ggml-base.en.bin` for CPU,
        `ggml-large-v3-turbo.bin` or a quantised variant for GPU) from the
        `ggerganov/whisper.cpp` Hugging Face repo. No export needed.
  - [ ] Reference outputs: run the Python models on ~30 WAV clips and ~200 text
        lines, save scores to `tests/reference/` (scores only; no clips of real
        people in git unless the user records them for this).
- [ ] **Licences, ask the user before acting:** check the licences of the text and
      voice models. If they allow redistribution, host the exported ONNX files
      (GitHub Release assets or the user's own Hugging Face repo). If not, decide
      with the user how users get them.

## Phase 1: Workspace and pure logic (`eo-core`)

- [ ] Workspace, crates, CI job running build + clippy + fmt + tests on
      Windows, macOS and Linux.
- [ ] Port `emotions`, `fusion`, `state_machine`, `classify/window`, `slang`,
      trigger matching, calibration maths, `personalize`, long-form auto bias.
      Use `f64` throughout to match Python floats. Time is passed in as
      `now: f64` seconds, as in Python.
- [ ] All Phase 0 golden fixtures for these pass. Add `proptest` tests for
      invariants (scores sum to 1 after bias, state machine never shows an emotion
      below its threshold, ties broken deterministically).

## Phase 2: Config and storage (`eo-config`, `eo-store`)

- [ ] Config structs with serde, validated with `garde` (same bounds as the
      pydantic `Field(ge=, le=)` limits). Note `serde_yaml` is archived: pick a
      maintained YAML crate (check `serde_norway` or `serde-saphyr`) and confirm
      it round-trips the existing `config.yaml` files.
- [ ] `config_version` migrations (currently version 5), golden-tested.
- [ ] Same folders as `paths.py` (`user_dir`, `cache_dir`), plus the folder used
      when run from source. Existing installs must open with their settings,
      images, triggers and calibration intact.
- [ ] Live-editable settings (`settings.py`): validate, commit, apply, reset.
- [ ] Image store: validation by content with the `image` crate restricted to the
      same four formats, decoder limits against decompression bombs, random hex IDs,
      validated manifest. Tiers and default image.
- [ ] Trigger store, calibration store, debug recorder (off by default).
- [ ] Backup export/import with the `zip` crate: only named entries read, entry
      count and size caps enforced on bytes actually read, images revalidated,
      only live-editable settings applied.

## Phase 3: Server (`eo-server`)

- [ ] axum on `127.0.0.1:8765` (configurable), every route from the contract.
- [ ] `web/` embedded with `rust-embed`, served with the same revalidation
      behaviour as `_RevalidatedStaticFiles`.
- [ ] Security middleware: Host allow-list, Origin check on state-changing methods
      and WebSocket upgrades (close 1008), CSP and headers identical to
      `security.py`, including the `frame-src` for the Live Subtitles port.
- [ ] WebSocket hub: `tokio::sync::broadcast` (or per-client bounded `mpsc`),
      latest-message-per-type snapshot for new clients, debug types only to
      clients that ask for them, slow clients dropped, not blocking.
- [ ] Messages as a serde enum tagged by `"type"`, snapshot tests against the
      Phase 0 JSON.
- [ ] Milestone: run the server with stub models and click through every page of
      the unmodified setup page and overlay in a browser. Nothing breaks.

## Phase 4: Audio (`eo-audio`, Silero in `eo-models`)

- [ ] `cpal` capture on the host's default API (WASAPI on Windows), mono, 32 ms
      blocks. The callback only pushes samples into an `rtrb` ring buffer and
      counts overflows in an `AtomicU64`. Nothing else runs in the callback.
- [ ] Resample to 16 kHz with `rubato` when the device won't open at 16 kHz.
- [ ] Device listing and pick-by-name-then-hostapi logic from `capture.py`;
      confirm a mic plugged in after start shows up (the PortAudio rescan problem)
      and that a missing saved mic falls back to the default with the same message.
- [ ] Silero VAD via `ort`, fed exactly like the Python ONNX wrapper. Parity: same
      speech probabilities as Python on the reference clips within 1e-3.
- [ ] Utterance segmenter port (hysteresis, preroll padding, min/max lengths,
      calibration silence override, pause/probability stats). Golden tests pass.
- [ ] Milestone: speak into the mic, the setup page's Live view shows Speaking.

## Phase 5: Models (`eo-models`)

- [ ] Model download and cache with `hf-hub`: cache first, online only when a model
      was never downloaded. Progress shown in the status message.
- [ ] Whisper via `whisper-rs`: greedy or beam per config, language, no timestamps,
      no context carry-over. Drop segments whose no-speech probability exceeds
      `no_speech_threshold`, like both Python backends do (check which whisper.cpp
      API exposes the per-segment value in the `whisper-rs` version used).
      CPU uses `asr.model`, GPU uses `asr.gpu_model`, mapped to GGML files.
- [ ] Text model via `ort` + `tokenizers` (truncate to 256 tokens, softmax, keep
      only labels in the emotion set).
- [ ] Voice model via `ort` (int8 on CPU, fp16 on GPU), `normalise` reimplemented.
- [ ] Device selection mirroring `compute.py` (`cpu`, `cuda` meaning "the GPU",
      `auto`), with a warning and CPU fallback when the GPU isn't usable. Execution
      providers: DirectML on Windows (any GPU vendor), CUDA optional, CoreML on
      macOS; whisper.cpp Vulkan on Windows/Linux, Metal on macOS, CUDA optional.
- [ ] Warm-up run for each model at load, as in Python.
- [ ] Hot switch CPU/GPU (`reload_models`): load new models in the background, swap
      with `ArcSwap`, old ones keep serving until then.
- [ ] Voice model load and unload when tone of voice is toggled (frees memory).
- [ ] `--self-test` flag: load and run every model once without a mic, non-zero
      exit on failure.
- [ ] Parity against `tests/reference/`: text and voice scores within 1e-2,
      same top emotion on at least 99% of clips; Whisper transcripts compared by
      word error rate against Python's on the same clips (expect small differences
      between faster-whisper and whisper.cpp; report them, don't hide them).

## Phase 6: Pipeline (`eo-pipeline`)

Replace the Python thread-and-lock design with actors:

```
audio callback --rtrb--> VAD thread --Job channel--> ASR worker --> state actor --> hub
                              |                          ^
                              +--> (utterance audio) --> voice worker
```

- [ ] `enum Job { Interim(Vec<f32>), Utterance(Utterance) }`; `enum VoiceState
      { Off, Loading, Ready, Failed }`; status as a typed struct, not a dict.
- [ ] Interim logic exactly as `_maybe_interim` / `_handle_interim`: only when the
      ASR worker is idle and the queue is empty, never during trailing silence,
      skipped if the finished sentence is already waiting, words only.
- [ ] Words-first: if the voice model is still running when the words are scored,
      show the words-only result, then the fused one (same anti-flicker exception
      as `_show_words_first`).
- [ ] Pause/resume closes the mic and clears pending speech; device change
      reopens the mic and resets the segmenter.
- [ ] Calibration listener and long-form sentence observer hooks; `score_sentence`
      for recordings, serialised against live speech.
- [ ] Timings and debug messages identical to Python (`queue_ms`, `asr_ms`,
      `classify_ms`, `voice_ms`, `speech_end_to_state_ms`, `words_shown_ms`).
- [ ] Milestone: full live loop works end to end with the real overlay in OBS.

## Phase 7: Features (`eo-integrations`, server controllers)

- [ ] Display state and image picker (`server/display.py`): tiers, rotation,
      `new_image_each_utterance`, trigger and hotkey overrides, manual holds,
      `play` counter for restarting GIFs.
- [ ] Word triggers end to end.
- [ ] Quick calibration controller (`server/calibration.py`) and personalisation
      recommendations.
- [ ] Long-form calibration (`longform.py`, `server/longform.py`): record live,
      upload, link. Decode with `symphonia` (MP4, MKV, MP3, WAV, FLAC, OGG, M4A)
      and let the user pick the audio track. Symphonia has no Opus decoder, so
      WebM/Opus needs a fallback: ask the user whether to add an FFmpeg sidecar or
      the `opus` crate. Temp files deleted after analysis, cancel, or shutdown.
- [ ] URL fetch (`fetch.py`) with `reqwest`: a custom DNS resolver that refuses
      non-public addresses, the same check on every redirect (custom redirect
      policy), scheme/port/credential rules, byte caps on what's read, Tenor/Giphy
      page-to-image lookup.
- [ ] OBS control with `obws`: per-emotion scene and filter, reconnects on its own,
      never blocks the pipeline.
- [ ] Live Subtitles probe (`subtitles.py`): only 127.0.0.1 on the set port.

## Phase 8: Tauri shell (`src-tauri`)

- [ ] The axum server runs inside the Tauri process. The main window loads
      `http://127.0.0.1:<port>/setup` (an external URL, so the Origin check passes
      unchanged and no Tauri IPC is needed). OBS keeps using `/overlay` as now.
- [ ] Tray icon: open setup, pause/resume listening, quit. Closing the window
      hides it to the tray instead of quitting.
- [ ] `tauri-plugin-single-instance`: a second launch focuses the first.
- [ ] Hotkeys via `tauri-plugin-global-shortcut`: same bindings, same default
      Ctrl+Alt+Shift+1..7 and 0, F13 to F24 for Stream Deck, no key repeat. Now on
      all three OSes (Linux: X11 only, say so in the UI where the Python version
      said Windows only).
- [ ] CLI flags from `main.py` (`--host`, `--port`, `--config`, browser opening,
      `--log-level`, `--self-test`) parsed before the Tauri builder starts.
- [ ] Logging with `tracing` to the console and a rotating file in the user folder.

## Phase 9: Packaging and release

- [ ] GitHub Actions release workflow (`tauri-action`): Windows NSIS/MSI, macOS
      .dmg (Apple Silicon), Linux AppImage and .deb.
- [ ] Build matrix decision with the user: default Windows build = Vulkan
      whisper.cpp + DirectML (one build for every GPU vendor), optional CUDA build
      for NVIDIA if it measures meaningfully faster.
- [ ] Code signing, ask the user (it costs money): Windows (Microsoft's Azure
      signing service or an OV/EV certificate) so Smart App Control lets it run;
      Apple notarisation for macOS. Check that every bundled DLL is signed
      (Microsoft's ONNX Runtime and DirectML DLLs are).
- [ ] Update `install.ps1` / `install.sh` / uninstall scripts to fetch release
      builds; keep the same shortcut questions.
- [ ] README: update Requirements, Installation, How it works, Known limitations
      (remove the ones the port fixes), Project layout. Keep the Python section
      until the user retires it.

## Phase 10: Validation on the user's PC

- [ ] Latency: run both apps on the same recorded speech, compare
      `speech_end_to_state_ms` medians, CPU and GPU.
- [ ] Accuracy: same top emotion as Python on the reference clips (target 99%).
- [ ] Footprint: install size, RAM idle and talking, VRAM on GPU, startup time.
- [ ] Soak test: 2 hours of live use with OBS, no growth in memory, no dropped
      audio blocks.
- [ ] Write the results into the README's Accuracy and speed section.

## Definition of done

Every feature of the Python app works in the Rust app, the web UI is unchanged,
existing users' setups load, parity targets are met, latency is equal or better,
and a signed (or clearly documented unsigned) installer exists for each OS.
