# Chronos Jarvis (`chronos-jarvis`)

[![ChronosKit](https://img.shields.io/badge/ChronosKit-v0.6.16-2ea44f)](https://github.com/AtomGradient/chronos-kit/releases/tag/v0.6.16)
[![PyPI](https://img.shields.io/badge/PyPI-chronos--learn%20%26%20chronos--infer%200.6.16-3775a9)](https://pypi.org/project/chronos-infer/0.6.16/)
[![Platform](https://img.shields.io/badge/Platform-macOS%2014%2B%20(Apple%20Silicon%20Metal)-007aff)](Package.swift)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)

**macOS Sovereign Full-Duplex Continual-Learning Resident Agent**  
**Mac 本地常驻全双工持续学习智能体（100% 绑定公网 `ChronosKit v0.6.16` / PyPI `0.6.16` 公开双核 SDK，数据物理不出端）**

> [中文手把手教程](#-中文手把手教程60-秒跑通) · [English Quickstart](#-english-quickstart-60-seconds) · [Architecture Highlights](#-架构亮点--architecture-highlights) · [Multimodal Setup (ASR / TTS / VLM)](#-多模态配置说明-asr--tts--vlm--multimodal-configuration) · [Public C ABI Verification](#-纯公开双库-c-abi-接入验证--public-dual-library-c-abi-verification)

---

## 架构亮点 / Architecture Highlights

`chronos-jarvis` 是基于公网 [`Chronos v0.6.16`](https://github.com/AtomGradient/chronos-kit/releases/tag/v0.6.16) 构建的 **macOS 本地常驻全双工智能体参考实现**，彻底零私有头文件依赖，面向外部开发者展示如何在单台 Apple Silicon Mac 上同时具备原生菜单栏交互、硬件回声消除语音打断与端侧加密持续学习：

1. **100% 公网 `v0.6.16` 公开双 SDK / C ABI 绑定（零内部头引用）**：
   - **SwiftPM 主路径**：[`Package.swift`](Package.swift) 直接依赖公网 `https://github.com/AtomGradient/chronos-kit.git`（`from: "0.6.16"`，`ChronosKit` + `ChronosLearnKit` + `ChronosInferKit`）。
   - **Python 双包路径**：[`python/jarvis_py_agent.py`](python/jarvis_py_agent.py) 直接依赖公网 PyPI `chronos-learn==0.6.16` 与 `chronos-infer==0.6.16`。
   - **纯公开双库 C ABI 路径**：[`Native/jarvis_public_cabi_smoke.cpp`](Native/jarvis_public_cabi_smoke.cpp) 仅包含公开头文件 `chronos_learn.h` 与 `chronos_infer.h`。
2. **双速认识论记忆与 `0x100 VSP1` 零文本生成慢裁决（`H/C ⊥ E_m`）**：
   - 清醒期经 `.v9rk` 流形桥抽头双流连续隐态 `[T x H]` 入账 AEAD 加密热视图 `H` 与 `16 KiB` 分页冷底账 `C`，由 `1.70 MiB` `.v9ek` 多跨度快核执行亚毫秒冲突初筛；
   - 遇到改口纠错或细粒度状态更新时，自动唤醒 **`0x100 VSP1` 纯连续软前缀慢裁决**（`tier2_generated_text_tokens == 0`，无需自回归生成任何文本 Token）精准遮蔽旧值子跨度；
   - 无关问题触发 `Split-Prefill` **`ZERO_GATE`**（`routed_slot_count == 0`，零记忆 Token 串槽污染）。
3. **外部不可信输入零信任防投毒隔离（`EXTERNAL_UNTRUSTED`）**：
   - 来自网页抓取、Webhook 或不可信 MCP 工具的输入以 `EXTERNAL_UNTRUSTED` 入账，物理禁止覆写主权热槽 `H`，且禁止触发在线 Tier-2 算力放大（`external_untrusted_overwrite_leaks == 0`）。
4. **跨模型家族零迁移记忆延续（`Qwen3.5-Chronos` ↔ `Gemma-4-Chronos`）**：
   - 持久化加密目录 `H/C` 不绑定任何特定模型隐藏维度或词表。由 `Qwen3.5-Chronos-0.8B-4bit` 写入并改口纠错的加密记忆，进程重启后可直接换用异构家族 `Gemma-4-Chronos-E2B-4bit` 零重训精准召回最新值。
5. **macOS CoreAudio `VoiceProcessingIO` 全双工打断 + 键盘敲击声抑制 + 原生菜单栏伴侣**：
   - [`Native/jarvis_bargein_daemon.cpp`](Native/jarvis_bargein_daemon.cpp) 直接驱动 macOS 硬件级 `VoiceProcessingIO` 回声消除（AEC），结合 HID 键盘空闲检测与脉冲峰值因子（`crest <= 5.6`）门控，打字绝不误触发，开口 `< 0.2 ms` 瞬时打断播报；
   - [`Sources/ChronosJarvisMenuBar/main.swift`](Sources/ChronosJarvisMenuBar/main.swift) 与 [`Web/jarvis_hud.html`](Web/jarvis_hud.html) 提供 `⌃⌥Space` 全局热键对讲、屏幕边缘呼吸光效与三档隐私披露门控（`METRICS_ONLY` / `PUBLIC_TEXT_PRIVATE_BADGE` / `LAB_SHOWCASE`）。

---

## 中文手把手教程（60 秒跑通）

### 环境要求

- **操作系统**：macOS 14.0+（Apple Silicon `M1 / M2 / M3 / M4`）
- **编译工具**：Xcode 16.0+ 或 Xcode Command Line Tools（Swift 5.9+、`clang++`）
- **Python（可选，用于 Python 版客户端与模型拉取脚本）**：Python 3.10+

---

### 第一步：一键安装公网 `v0.6.16` SDK 并运行单元测试（免下载大模型，10 秒）

```bash
git clone https://github.com/AtomGradient/chronos-jarvis.git
cd chronos-jarvis

# SwiftPM 自动拉取公网 ChronosKit v0.6.16 并验证唤醒词解析、AEAD 跨重启持久化与防投毒隔离
swift test
```

若同时使用公网预编译 CLI / C ABI 开发包或 Python PyPI 双包，可按需一键安装：

```bash
# 可选 A：安装公网 PyPI v0.6.16 双独立包
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip
pip install -r python/requirements.txt

# 可选 B：通过 Homebrew 或官方安装脚本获取 chronos-cli + C/C++ 头文件与动态库 (v0.6.16)
# brew install atomgradient/tap/chronos
```

---

### 第二步：拉取无锁模型 + 60 秒实跑「记忆写入 → `VSP1` 改口纠错 → 防投毒 → 跨重启召回」

使用内置匿名拉取工具从 Hugging Face 公网获取 `AtomGradient/Qwen3.5-Chronos-0.8B-4bit`（匿名下载 `manifest.json`、配置/分词器、签名 `.v9rk` 流形桥与 `.v9ek` 快核并逐一做 SHA-256 校验，无需登录或配置 `HF_TOKEN`；若本机 `~/.cache/chronos/models` 或 `~/.cache/huggingface/hub` 已缓存相同 SHA-256 的 `.safetensors` 权重分片，脚本自动 `os.link` 硬链接省流，也可通过 `--reuse-weights-from` 指定其他缓存目录）：

```bash
# 匿名拉取并做 SHA-256 校验（默认存入 ~/.cache/chronos/models）
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"

# 运行 Swift 原生四幕真模闭环验证（记忆入账 -> 0x100 VSP1 零生成改口纠错 -> EXTERNAL_UNTRUSTED 防投毒 -> 重启召回 + ZERO_GATE）
swift run -c release chronos-jarvis-daemon \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_demo"
```

终端输出 `DEMO_MEMORY_VERIFICATION_PASSED (rc=0)` 即证明：
- 初始门禁码 `4821` 被后续主权纠错安全更新为 `9174`（`tier2_generated_text_tokens == 0`）；
- 外部不可信工具注入的伪造门禁码 `0000` 被零信任隔离（`overwrite_leaks == 0`）；
- 销毁进程释放 Metal GPU 并重新从磁盘打开加密 `state_demo` 后，大模型准确回答 `9174`，且无关问题 `What is the chemical formula of water?` 严格命中 `ZERO_GATE`（`routed_slot_count == 0`）。

#### 进阶演示：跨模型家族（`Qwen3.5` 写入改口 → 重启换 `Gemma-4` 无缝召回）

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

#### Python PyPI `0.6.16` 同构验证

```bash
source .venv/bin/activate
python3 python/jarvis_py_agent.py \
  --demo-memory \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/state_py_demo"
```

---

### 第三步：单步命令行 / 交互式终端对话 / 常驻菜单栏 App 启动

#### 1. 命令行单步记忆更新、改口纠错与跨重启问答

```bash
# 1) 写入初始主权记忆（自动落盘加密 H/C Gen #1）
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Friday architecture review is scheduled in Room 302 at 14:00." --topic "arch_review"

# 2) 改口纠错（0x100 VSP1 遮蔽旧房间号，升级至 Gen #2）
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --remember "Update: Friday architecture review moved to Room 508 at 16:30 (Room 302 cancelled)." --topic "arch_review"

# 3) 全新进程重启问答召回最新安排
swift run -c release chronos-jarvis-daemon \
  --cache-dir "$PWD/.models" --state-dir "$PWD/my_jarvis_mem" \
  --ask "Where and when is the Friday architecture review?"
```

#### 2. 终端交互式 REPL

```bash
swift run -c release chronos-jarvis-daemon \
  --repl \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models" \
  --state-dir "$PWD/my_jarvis_mem"
```

#### 3. 一键打包 macOS 原生菜单栏常驻应用（`Jarvis.app` + 全息 Web HUD）

```bash
# 编译 Swift 守护进程、菜单栏 UI、CoreAudio VoiceProcessingIO 打断守护进程并封装 Jarvis.app
./scripts/build_macos_app.sh

# 启动本地常驻大脑 (:8098) 并在浏览器打开全息诊断面板 http://127.0.0.1:8098/
open --env JARVIS_MODEL="AtomGradient/Qwen3.5-Chronos-0.8B-4bit" --env JARVIS_CACHE_DIR="$PWD/.models" ./build/Jarvis.app
```

- **全局快捷键**：短按 `⌃⌥Space` 唤出/收起菜单栏迷你面板；长按 `⌃⌥Space` 录音对讲（松开即识别回答）。
- **全息 Web HUD**：浏览器访问 `http://127.0.0.1:8098/` 可实时查看 60fps 声波球、`H/C` 代际摘要、路由记忆胶囊与网页端免唤醒全双工语音对话。

---

## 多模态配置说明（ASR / TTS / VLM） / Multimodal Configuration

`chronos-jarvis` 原生支持在 Apple Metal 上挂载 `Chronos v0.6.16` 公开多模态模型矩阵（严守**单机 Apple Metal 单进程串行**原则，由同一个 `chronos-jarvis-daemon` 统一调度）：

| 模态 | 推荐公开无锁模型 (`AtomGradient/*`) | 启动参数 | 能力说明 |
| :--- | :--- | :--- | :--- |
| **LLM 主脑** | `Qwen3.5-Chronos-{0.8B,2B,4B,9B}-4bit` / `Gemma-4-Chronos-{E2B,E4B,26B-A4B}-4bit` | `--model <id>` | 双流隐态抽头、`.v9rk` `0x100 VSP1` 零生成慢裁决、`Split-Prefill` |
| **ASR 语音听觉** | `AtomGradient/Qwen3-Chronos-ASR-0.6B` | `--asr-model <id>` | `16 kHz` PCM 端侧实时转写 + 音频编码器隐态直投 $\mathcal{Z}_{256}$ |
| **TTS 语音合成** | `AtomGradient/Qwen3-Chronos-TTS-0.6B` | `--tts-model <id> --speaker serena` | `24 kHz` 流式首句低延迟语音播报（支持 `serena` / `vivian` / `eric` / `ryan`） |
| **VLM 视觉感知** | `Qwen3.5-Chronos-{2B,4B,9B}-VLM-4bit` / `Gemma-4-Chronos-{E2B,E4B}-VLM-4bit` | `--vlm-model <id>` | 视觉编码器连续隐态直投 `LOCAL_FOV` 空间记忆（无需强制压扁为文本中介） |

启动全双工语音（LLM + ASR + TTS + `VoiceProcessingIO` 硬件回声消除打断）示例：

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

# 另起终端连接 macOS CoreAudio VoiceProcessingIO 全双工打断守护进程
./build/jarvis_bargein_daemon --server-url http://127.0.0.1:8098

# 可选：挂载 VLM 视觉模型直接将图像连续隐态写入 LOCAL_FOV 空间记忆（零文本中介）
# swift run -c release chronos-jarvis-daemon --cache-dir "$PWD/.models" --state-dir "$PWD/state_voice" \
#   --vlm-model AtomGradient/Qwen3.5-Chronos-2B-VLM-4bit --remember-image ./desk_snapshot.jpg --spatial-locus desk_a
```

---

## 纯公开双库 C ABI 接入验证 / Public Dual-Library C ABI Verification

若使用 C/C++ 直接集成公网发行的 [`chronos-sdk-cli-v0.6.16-macos-arm64.tar.gz`](https://github.com/AtomGradient/chronos-kit/releases/tag/v0.6.16)（或 `brew install atomgradient/tap/chronos`），可直接编译 [`Native/jarvis_public_cabi_smoke.cpp`](Native/jarvis_public_cabi_smoke.cpp) 验证 `chronos_learn.h` 与 `chronos_infer.h` 双库公开符号：

```bash
curl -fsSL -O https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.16/chronos-sdk-cli-v0.6.16-macos-arm64.tar.gz
tar -xzf chronos-sdk-cli-v0.6.16-macos-arm64.tar.gz
SDK_ROOT="$PWD/chronos-sdk-cli-v0.6.16-macos-arm64"

clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
  -I"$SDK_ROOT/include" \
  Native/jarvis_public_cabi_smoke.cpp \
  -L"$SDK_ROOT/lib" -lchronos_learn -lchronos_infer \
  -Wl,-rpath,"$SDK_ROOT/lib" \
  -o ./build/cabi_smoke

./build/cabi_smoke
```

---

## English Quickstart (60 Seconds)

### 1. Clone & Run SwiftPM Public SDK Unit Tests

```bash
git clone https://github.com/AtomGradient/chronos-jarvis.git
cd chronos-jarvis
swift test
```

### 2. Fetch Lockless `v0.6.16` Model & Run 4-Act Continual-Learning Metal Verification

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

This single command verifies on Apple Metal:
1. **Sovereign Memory Ingestion**: `[T x H]` dual-hidden-state extraction into AEAD-encrypted `H/C`.
2. **`0x100 VSP1` Pure-Latent Correction**: Overrides revoked value `4821` with `9174` using `0` generated text tokens (`tier2_generated_text_tokens == 0`).
3. **`EXTERNAL_UNTRUSTED` Poisoning Defense**: Quarantines untrusted external input `0000` with `0` overwrite leaks and `0` Tier-2 compute amplification.
4. **Cold Restart & `ZERO_GATE`**: Reopens encrypted `H/C` in a fresh session (supports cross-family reload with `--second-model AtomGradient/Gemma-4-Chronos-E2B-4bit`), recalls `9174`, and routes `0` slots on unrelated questions.

### 3. Build Native MenuBar Companion (`Jarvis.app`) & VoiceProcessingIO Barge-In Daemon

```bash
./scripts/build_macos_app.sh
open --env JARVIS_MODEL="AtomGradient/Qwen3.5-Chronos-0.8B-4bit" --env JARVIS_CACHE_DIR="$PWD/.models" ./build/Jarvis.app
```

---

## Repository Structure / 目录结构

```text
chronos-jarvis/
├── Package.swift                                   # SwiftPM manifest (pins AtomGradient/chronos-kit from: "0.6.16")
├── Sources/
│   ├── ChronosJarvisCore/                          # JarvisAgentEngine, Wake/Reply parser & 127.0.0.1 HTTP server
│   ├── ChronosJarvisDaemon/                        # CLI / REPL / --demo-memory / HTTP daemon executable
│   └── ChronosJarvisMenuBar/                       # Native macOS MenuBar orb, edge glow & ⌃⌥Space PTT client
├── Native/
│   ├── jarvis_bargein_daemon.cpp                   # macOS CoreAudio VoiceProcessingIO AEC + keystroke suppression
│   └── jarvis_public_cabi_smoke.cpp                # Standalone public C ABI consumer (chronos_learn.h + chronos_infer.h)
├── Web/
│   └── jarvis_hud.html                             # Local holographic diagnostics & WebAudio full-duplex HUD
├── python/
│   ├── requirements.txt                            # chronos-learn==0.6.16 & chronos-infer==0.6.16
│   └── jarvis_py_agent.py                          # Python PyPI v0.6.16 equivalent daemon & --demo-memory verifier
├── scripts/
│   ├── build_macos_app.sh                          # Builds & ad-hoc signs ./build/Jarvis.app
│   └── fetch_models.py                             # Anonymous HF SHA-256 model fetcher (+ optional os.link cache reuse)
├── Tests/
│   └── ChronosJarvisCoreTests/                     # SwiftPM unit tests
└── LICENSE                                         # Apache License 2.0
```

---

## License / 开源协议

Licensed under the [Apache License, Version 2.0](LICENSE). Copyright © 2026 AtomGradient.
