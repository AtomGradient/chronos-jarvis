# Chronos Jarvis

English | [简体中文](README.zh-CN.md)

A local macOS assistant built on [Chronos SDK 0.6.17](https://github.com/AtomGradient/chronos-kit). It runs a language model locally on Apple M-series Metal with encrypted persistent memory across restarts, a native macOS menu bar app (`⌃⌥Space` push-to-talk), CoreAudio echo-cancelled voice barge-in, and optional speech and vision models.

## Screenshots

Real macOS runtime captures (`0.6.17` running locally on Apple M-series Metal):

| Native Menu-Bar Mini-Window (`⌃⌥Space`) | Duplex Voice & Spatial Q&A HUD | Persistent Memory Revision Across Turns |
| :---: | :---: | :---: |
| ![Native macOS menu-bar mini-window](assets/screenshots/03-macos-menubar-mini-window.png) | ![Duplex voice and spatial Q&A HUD](assets/screenshots/01-macos-duplex-voice-hud.png) | ![Persistent memory revision across turns](assets/screenshots/02-persistent-memory-revision.png) |
| Compact floating menu-bar companion (`⌃⌥Space` push-to-talk) with live voice orb, instant local Q&A, and privacy controls. | Local Metal language, speech, and echo-cancelled voice console answering grounded spatial questions at 49.9 tok/s. | Storing a room and code, revising both in a later turn, blocking untrusted edits, and recalling the updated values. |

## Requirements

- macOS 14.0 or later on Apple M-series chips
- Xcode 16.0+ or Xcode Command Line Tools (`swift` 5.9+, `clang++`)
- Python 3.10+ (used by `scripts/fetch_models.py` and the optional Python client)

## Quickstart

### 1. Run Unit Tests

```bash
git clone https://github.com/AtomGradient/chronos-jarvis.git
cd chronos-jarvis
swift test
```

### 2. Download a Model and Verify Persistent Memory

Download a small Chronos model from Hugging Face (no `HF_TOKEN` needed; Mainland China users can set `export CHRONOS_MODEL_MIRROR=modelscope` to pull from [ModelScope](https://modelscope.cn/organization/AtomGradIent)) and run the built-in memory check. It verifies storing a fact, updating it when corrected, blocking untrusted external text from overwriting user memory, and recalling the latest value after a fresh restart:

```bash
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"

swift run -c release chronos-jarvis-daemon \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_demo"
```

### 3. Build and Launch `Jarvis.app`

```bash
./scripts/build_macos_app.sh
open --env JARVIS_MODEL="AtomGradient/Qwen3.5-Chronos-0.8B-4bit" \
     --env JARVIS_CACHE_DIR="$PWD/.models" \
     ./build/Jarvis.app
```

Press `⌃⌥Space` briefly to toggle the menu bar panel, hold `⌃⌥Space` for push-to-talk, or open `http://127.0.0.1:8098/` in a browser for the local web UI.

## Documentation

- [Extended Guide & Integration Reference](docs/GUIDE.md) — CLI commands (`--remember`, `--ask`, `--repl`), cross-model memory reload (`Qwen3.5` and `Gemma 4`), speech (ASR/TTS + CoreAudio barge-in) and vision setup, Python and C++ SDK examples, and directory layout. You or your coding agent can inspect [`docs/GUIDE.md`](docs/GUIDE.md) and [`Package.swift`](Package.swift) directly for full option details.

## License

Apache License 2.0. See [LICENSE](LICENSE).
