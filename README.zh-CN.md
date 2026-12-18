# Chronos Jarvis

[English](README.md) | 简体中文

基于 [Chronos SDK 0.6.17](https://github.com/AtomGradient/chronos-kit) 构建的 macOS 本地常驻助手。在 Apple M 系列芯片 Metal 上本地运行语言模型，支持跨进程重启的加密持久记忆、macOS 原生菜单栏应用（`⌃⌥Space` 快捷键对讲）、CoreAudio 硬件回声消除语音打断，以及可选的语音与图像模型挂载。

## 实机运行截图

以下为 Apple M 系列芯片本地 Metal 运行 `Jarvis`（`0.6.17`）的高清实拍界面：

| 菜单栏原生悬浮小窗口（`⌃⌥Space`） | 全双工语音交互与空间问答面板 | 跨轮次持久记忆更正与准确召回 |
| :---: | :---: | :---: |
| ![菜单栏原生悬浮小窗口](assets/screenshots/03-macos-menubar-mini-window.png) | ![全双工语音与空间问答面板](assets/screenshots/01-macos-duplex-voice-hud.png) | ![跨轮次持久记忆更正与召回](assets/screenshots/02-persistent-memory-revision.png) |
| 轻量菜单栏常驻小窗口（`⌃⌥Space` 随呼随用），集成语音光球、即时本地问答、唤醒词与私密会话开关。 | 本地 Metal 语言、语音识别与语音合成一体化运行，配合硬件回声消除打断，以 49.9 tok/s 回答空间记忆问题。 | 先写入会议室与投屏码，随后在对话中改口更新并拦截外部不可信输入，下一轮准确召回最新状态。 |

## 环境要求

- macOS 14.0 及以上（Apple M 系列芯片）
- Xcode 16.0+ 或 Xcode Command Line Tools（`swift` 5.9+、`clang++`）
- Python 3.10+（用于模型下载脚本与可选 Python 客户端）

## 快速开始

### 1. 运行单元测试

```bash
git clone https://github.com/AtomGradient/chronos-jarvis.git
cd chronos-jarvis
swift test
```

### 2. 下载模型并运行持久记忆自检

从 Hugging Face 下载模型（无需配置 `HF_TOKEN`；中国大陆网络环境可先执行 `export CHRONOS_MODEL_MIRROR=modelscope` 切换至[魔搭 ModelScope 镜像](https://modelscope.cn/organization/AtomGradIent)），运行内置记忆自检（验证记忆写入、改口更新、外部不可信输入隔离以及重启后召回最新值）：

```bash
# 中国大陆可选：export CHRONOS_MODEL_MIRROR=modelscope
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"

swift run -c release chronos-jarvis-daemon \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_demo"
```

### 3. 构建并启动 `Jarvis.app`

```bash
./scripts/build_macos_app.sh
open --env JARVIS_MODEL="AtomGradient/Qwen3.5-Chronos-0.8B-4bit" \
     --env JARVIS_CACHE_DIR="$PWD/.models" \
     ./build/Jarvis.app
```

短按 `⌃⌥Space` 唤出或收起菜单栏面板，按住 `⌃⌥Space` 进行录音对讲，也可在浏览器打开 `http://127.0.0.1:8098/` 使用本地网页控制台。

## 扩展文档

- [完整使用与接入指南](docs/GUIDE.zh-CN.md) — 命令行单步读写与交互式 REPL、跨模型家族切换（`Qwen3.5` 与 `Gemma 4`）、语音（ASR/TTS + CoreAudio 回声消除打断）与视觉模型挂载、Python / C++ SDK 示例及目录结构。你或你的编程 Agent 可直接阅读 [`docs/GUIDE.zh-CN.md`](docs/GUIDE.zh-CN.md) 与 [`Package.swift`](Package.swift) 获取全部参数细节。

## 开源协议

Apache License 2.0，详见 [LICENSE](LICENSE)。
