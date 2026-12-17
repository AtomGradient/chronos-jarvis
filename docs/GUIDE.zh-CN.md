# Chronos Jarvis — 完整使用与接入指南

[English](GUIDE.md) | 简体中文

本文档介绍 [`chronos-jarvis`](../README.zh-CN.md) 的命令行读写、跨模型家族记忆读取、语音与视觉多模态配置、Python / C++ 接入示例以及目录结构。

> 单台 Mac 上请保持单进程串行运行 Metal 大模型，避免多个模型进程同时争抢 GPU 显存。
>
> **中国大陆模型镜像（魔搭 ModelScope）**：运行 `scripts/fetch_models.py` 或 `python/jarvis_py_agent.py` 前执行 `export CHRONOS_MODEL_MIRROR=modelscope`，即可从[魔搭 ModelScope 组织空间](https://modelscope.cn/organization/AtomGradIent)下载模型（亦支持通过 `CHRONOS_MODEL_BASE_URL` 指定自定义源）。

## 命令行单步记忆读写与交互式 REPL

在独立进程中依次写入记忆、改口更新并在新进程中问答召回：

```bash
# 1. 写入初始记录
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Friday architecture review is scheduled in Room 302 at 14:00." --topic "arch_review"

# 2. 更新变更
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Update: Friday architecture review moved to Room 508 at 16:30 (Room 302 cancelled)." --topic "arch_review"

# 3. 新起进程提问
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --ask "Where and when is the Friday architecture review?"
```

启动终端交互式对话（REPL）：

```bash
swift run -c release chronos-jarvis-daemon \
  --repl \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/my_jarvis_mem"
```

## 跨模型家族记忆延续

持久化状态目录不绑定单一模型结构。由 `Qwen3.5` 写入并更新的加密状态目录，重启后可直接换用 `Gemma 4` 模型加载并回答：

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

## 语音（ASR / TTS / 打断）与视觉模型配置

| 用途 | 推荐公开模型 (`AtomGradient/*`) | 启动参数 |
| --- | --- | --- |
| 语言模型 | `Qwen3.5-Chronos-{0.8B,2B,4B,9B}-4bit`、`Gemma-4-Chronos-{E2B,E4B,26B-A4B}-4bit` | `--model <id>` |
| 语音识别 (ASR) | `AtomGradient/Qwen3-Chronos-ASR-0.6B` | `--asr-model <id>` |
| 语音合成 (TTS) | `AtomGradient/Qwen3-Chronos-TTS-0.6B` | `--tts-model <id> --speaker serena` |
| 视觉语言 (VLM) | `Qwen3.5-Chronos-{2B,4B,9B}-VLM-4bit`、`Gemma-4-Chronos-{E2B,E4B}-VLM-4bit` | `--vlm-model <id>` |

### 启动全双工语音服务与回声消除打断

先通过 `./scripts/build_macos_app.sh` 编译原生 CoreAudio 打断客户端，拉取语音模型后启动后台服务并连接 `jarvis_bargein_daemon`（基于 macOS `VoiceProcessingIO` 回声消除，并自动过滤键盘敲击声）：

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

### 写入图像空间记忆

```bash
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_voice" \
  --vlm-model AtomGradient/Qwen3.5-Chronos-2B-VLM-4bit \
  --remember-image ./desk_snapshot.jpg \
  --spatial-locus desk_a
```

## Python 与 C/C++ SDK 示例

### Python（`chronos-learn` + `chronos-infer` 0.6.16）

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

### C/C++（`chronos_learn.h` + `chronos_infer.h` 0.6.16）

```bash
curl -fsSL -O https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.16/chronos-sdk-cli-v0.6.16-macos-arm64.tar.gz
tar -xzf chronos-sdk-cli-v0.6.16-macos-arm64.tar.gz
SDK_ROOT="$PWD/chronos-sdk-cli-v0.6.16-macos-arm64"

mkdir -p ./build
clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
  -I"$SDK_ROOT/include" \
  Native/jarvis_public_cabi_smoke.cpp \
  -L"$SDK_ROOT/lib" -lchronos_learn -lchronos_infer \
  -Wl,-rpath,"$SDK_ROOT/lib" \
  -o ./build/cabi_smoke

./build/cabi_smoke
```

## 目录结构

- `Package.swift` — SwiftPM 包配置，依赖 `AtomGradient/chronos-kit`（`0.6.16`）。
- `Sources/ChronosJarvisCore/` — 核心引擎、唤醒词/回复解析器与 `127.0.0.1` HTTP 服务。
- `Sources/ChronosJarvisDaemon/` — 命令行单步操作、REPL、`--demo-memory` 与常驻服务入口。
- `Sources/ChronosJarvisMenuBar/` — macOS 菜单栏界面与 `⌃⌥Space` 全局热键客户端。
- `Native/jarvis_bargein_daemon.cpp` — macOS CoreAudio `VoiceProcessingIO` 回声消除打断与键盘声抑制守护进程。
- `Native/jarvis_public_cabi_smoke.cpp` — `libchronos_learn` 与 `libchronos_infer` C/C++ 最小调用示例。
- `Web/jarvis_hud.html` — 本地浏览器控制台页面。
- `python/` — 基于 PyPI `chronos-learn==0.6.16` 与 `chronos-infer==0.6.16` 的 Python 版客户端。
- `scripts/` — `fetch_models.py`（带 SHA-256 校验的模型下载工具）与 `build_macos_app.sh`（`Jarvis.app` 打包脚本）。
- `Tests/ChronosJarvisCoreTests/` — SwiftPM 单元测试。
