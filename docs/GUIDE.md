# Chronos Jarvis — Extended Guide

English | [简体中文](GUIDE.zh-CN.md)

This guide covers CLI usage, cross-model memory persistence, speech and vision options, Python/C++ SDK equivalents, and repository structure for [`chronos-jarvis`](../README.md).

> Run only one Metal model process at a time on a single Mac so concurrent processes do not contend for GPU memory.
>
> **Mainland China mirror**: Set `export CHRONOS_MODEL_MIRROR=modelscope` before running `scripts/fetch_models.py` or `python/jarvis_py_agent.py` to pull models from [ModelScope](https://modelscope.cn/organization/AtomGradIent) (custom endpoints are also supported via `CHRONOS_MODEL_BASE_URL`).

## Command-Line Memory and Interactive REPL

Write facts, revise them, and query across separate process invocations:

```bash
# 1. Save an initial note
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Friday architecture review is scheduled in Room 302 at 14:00." --topic "arch_review"

# 2. Revise the note
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Update: Friday architecture review moved to Room 508 at 16:30 (Room 302 cancelled)." --topic "arch_review"

# 3. Query from a new process
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --ask "Where and when is the Friday architecture review?"
```

Start an interactive terminal REPL against the same state directory:

```bash
swift run -c release chronos-jarvis-daemon \
  --repl \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/my_jarvis_mem"
```

## Cross-Model Memory Continuation

Saved memory directories are not tied to one model family. You can write and update facts with `Qwen3.5` and reopen the same state directory with `Gemma 4`:

```bash
python3 scripts/fetch_models.py \
  --model AtomGradient/Gemma-4-Chronos-E2B-4bit \
  --cache-dir "$PWD/.models"

swift run -c release chronos-jarvis-daemon \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --second-model AtomGradient/Gemma-4-Chronos-E2B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_cross_family"
```

## Speech (ASR, TTS, Barge-In) and Vision Models

| Role | Recommended Models (`AtomGradient/*`) | Flag |
| --- | --- | --- |
| Language model | `Qwen3.5-Chronos-{0.8B,2B,4B,9B}-4bit`, `Gemma-4-Chronos-{E2B,E4B,26B-A4B}-4bit` | `--model <id>` |
| Speech recognition (ASR) | `AtomGradient/Qwen3-Chronos-ASR-0.6B` | `--asr-model <id>` |
| Speech synthesis (TTS) | `AtomGradient/Qwen3-Chronos-TTS-0.6B` | `--tts-model <id> --speaker serena` |
| Vision-language (VLM) | `Qwen3.5-Chronos-{2B,4B,9B}-VLM-4bit`, `Gemma-4-Chronos-{E2B,E4B}-VLM-4bit` | `--vlm-model <id>` |

### Voice Daemon with Echo-Cancelled Barge-In

Build the native CoreAudio daemon (`./scripts/build_macos_app.sh`), fetch the voice models, and connect `jarvis_bargein_daemon` (which uses macOS `VoiceProcessingIO` echo cancellation and suppresses keyboard typing clicks):

```bash
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-2B-4bit \
  --model AtomGradient/Qwen3-Chronos-ASR-0.6B \
  --model AtomGradient/Qwen3-Chronos-TTS-0.6B \
  --cache-dir "$PWD/.models"

swift run -c release chronos-jarvis-daemon \
  --daemon --port 8098 \
  --model AtomGradient/Qwen3.5-Chronos-2B-4bit \
  --asr-model AtomGradient/Qwen3-Chronos-ASR-0.6B \
  --tts-model AtomGradient/Qwen3-Chronos-TTS-0.6B \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_voice" &

./build/jarvis_bargein_daemon --server-url http://127.0.0.1:8098
```

### Storing Visual Observations

```bash
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_voice" \
  --vlm-model AtomGradient/Qwen3.5-Chronos-2B-VLM-4bit \
  --remember-image ./desk_snapshot.jpg \
  --spatial-locus desk_a
```

## Python and C/C++ SDK Examples

### Python (`chronos-learn` + `chronos-infer` 0.6.17)

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip
pip install -r python/requirements.txt

python3 python/jarvis_py_agent.py \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_py_demo"
```

### C/C++ (`chronos_learn.h` + `chronos_infer.h` 0.6.17)

```bash
curl -fsSL -O https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.17/chronos-sdk-cli-v0.6.17-macos-arm64.tar.gz
tar -xzf chronos-sdk-cli-v0.6.17-macos-arm64.tar.gz
SDK_ROOT="$PWD/chronos-sdk-cli-v0.6.17-macos-arm64"

mkdir -p ./build
clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
  -I"$SDK_ROOT/include" \
  Native/jarvis_public_cabi_smoke.cpp \
  -L"$SDK_ROOT/lib" -lchronos_learn -lchronos_infer \
  -Wl,-rpath,"$SDK_ROOT/lib" \
  -o ./build/cabi_smoke

./build/cabi_smoke
```

## Repository Layout

- `Package.swift` — SwiftPM manifest depending on `AtomGradient/chronos-kit` (`0.6.17`).
- `Sources/ChronosJarvisCore/` — core engine, wake/reply parser, and `127.0.0.1` HTTP server.
- `Sources/ChronosJarvisDaemon/` — CLI, REPL, `--demo-memory`, and local HTTP daemon executable.
- `Sources/ChronosJarvisMenuBar/` — macOS menu bar UI and `⌃⌥Space` hotkey client.
- `Native/jarvis_bargein_daemon.cpp` — macOS CoreAudio `VoiceProcessingIO` barge-in client with keystroke suppression.
- `Native/jarvis_public_cabi_smoke.cpp` — minimal C++ example linking `libchronos_learn` and `libchronos_infer`.
- `Web/jarvis_hud.html` — local browser UI served by the daemon.
- `python/` — Python equivalent using `chronos-learn==0.6.17` and `chronos-infer==0.6.17`.
- `scripts/` — `fetch_models.py` (SHA-256 verified model downloader) and `build_macos_app.sh` (`Jarvis.app` bundler).
- `Tests/ChronosJarvisCoreTests/` — SwiftPM unit tests.
