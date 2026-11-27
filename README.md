# GPT-SoVITS カナソラ

一款为 macOS（Apple Silicon 深度优化）打造的原生 **GPT-SoVITS** 桌面端语音合成与本地角色训练应用，采用清爽简洁的现代界面，开箱支持 **v2 Pro / v5 Dev / v5 Turbo** 三模型切换、防漏字保护、多参考声音与本地多语种自动语音识别。

---

## 核心特性

- **原生 macOS SwiftUI 应用**：轻量化体积、高分屏锐利渲染、顺滑交互动效，无需浏览器标签页。
- **三模型一键切换**：完整支持 **v2 Pro**、**v5 Dev**、**v5 Turbo**，可自由选择官方预训练模型或本地角色微调权重。
- **防漏字保护引擎**：自动按自然句界切分、逐句时长完整性校验、检测到提前截断自动降温度重试，并支持混语种智能识别。
- **多参考音频管理（最多 7 条）**：每条参考音频的语种与参考台词完全独立、互不干扰；v2 Pro 自动启用多参考音色融合。
- **本地多语种自动语音识别（中 / 日 / 英 / 韩 / 粤）**：在 Apple Silicon 上自动调用 `mlx-whisper`（Whisper Large v3）硬件加速，一键识别并填写台词与语种。
- **角色库与历史听评**：独立保存每个角色的头像、参考音频、默认模型、合成记录及听感标记（满意 / 待听 / 重来），支持一键复用历史参数。
- **4 步本地角色训练向导**：遵循 [`zacnami/gpt-sovits-character-voice`](https://github.com/zacnami/gpt-sovits-character-voice) 规范，内置长音频切分、稳定 UID 核对、差异化特征同步、v2Pro / v5dev / v5turbo 全三模型本地微调及独立参考文件夹导出，每完成一步自动打勾并平滑进入下一步。

---

## 系统要求

- **操作系统**：macOS 14.0（Sonoma）及以上
- **芯片**：推荐 Apple Silicon（M1 / M2 / M3 / M4 / M5），建议 16 GB 及以上统一内存
- **依赖工具**：Xcode Command Line Tools（编译源码时需要）、Homebrew（`ffmpeg`）、Python 3.11（由 `setup.sh` 自动通过 `uv` 配置）

---

## 快速开始

### 方式一：从 GitHub Releases 下载安装包（推荐）

1. 前往本仓库的 **Releases** 页面下载 `GPT-SoVITS-Kanasora-macOS.dmg`。
2. 双击 `.dmg`，将 **`GPT-SoVITS カナソラ.app`** 拖入「应用程序」文件夹。
3. 首次打开若 macOS 提示「无法验证开发者」，请在终端运行：
   ```bash
   xattr -cr "/Applications/GPT-SoVITS カナソラ.app"
   ```
   然后双击打开即可（或在「系统设置 → 隐私与安全性」中点击「仍要打开」）。
4. 若本机尚未安装 GPT-SoVITS 核心环境与模型，请下载本仓库的 `setup.sh` 并在终端执行：
   ```bash
   chmod +x setup.sh
   ./setup.sh
   ```
   脚本会自动安装 `ffmpeg`、`uv`、克隆官方 GPT-SoVITS、配置 Python 虚拟环境与 `mlx-whisper`，并引导下载预训练模型（支持国内 `hf-mirror.com` 镜像）。
5. 如果你本机已经有现成的 GPT-SoVITS 目录，直接在 App 顶部的提示栏或「设置」页点击 **「选择 GPT-SoVITS 目录」** 指向它即可。

### 方式二：从源码本地编译打包

```bash
git clone https://github.com/<你的用户名>/GPT-SoVITS-Kanasora.git
cd GPT-SoVITS-Kanasora

# 1. 如尚未部署 GPT-SoVITS 环境，先运行一键配置
./setup.sh

# 2. 编译并安装到 ~/Applications，同时在桌面创建快捷方式
./build_app.sh

# 3. （可选）生成可供分发的 .dmg 安装包（输出在 dist/ 目录）
./build_app.sh --dmg
```

---

## 目录结构

```text
├── app/                   # 原生 macOS SwiftUI 前端源码
│   ├── KuronekoApp.swift      # 应用入口、顶栏导航、模型与角色页、设置页
│   ├── SynthesisView.swift    # 三栏式合成工作台（参考音频 / 文本 / 合成记录）
│   ├── TrainingStudioView.swift # 4 步本地角色训练向导
│   ├── StudioEngine.swift     # 状态管理、持久化与本地后端通信
│   ├── Models.swift           # 数据模型定义
│   └── Theme.swift            # 样式与按钮交互组件
├── backend/               # 本地 Python 推理与训练服务（打包时自动内置进 .app）
│   ├── server.py              # HTTP 推理、切分、MLX Whisper ASR 与权重扫描服务
│   └── training_worker.py     # 差异化特征提取与 v2Pro / v5 LoRA 训练脚本
├── scripts/
│   └── make_icon.py           # 生成 macOS .icns 应用图标
├── build_app.sh           # 一键编译 .app、桌面快捷方式与 Release .dmg
├── setup.sh               # 新用户一键配置 GPT-SoVITS 与模型脚本
└── LICENSE                # MIT 开源协议
```

---

## 数据与隐私

- 本应用 **100% 本地离线运行**，不会向任何外部服务器上传你的音频、台词或角色权重。
- 用户角色库、参考音频、生成的 WAV 及训练日志默认保存在：
  `~/Library/Application Support/GPT-SoVITS-Kanasora/`

---

## 致谢

- [RVC-Boss/GPT-SoVITS](https://github.com/RVC-Boss/GPT-SoVITS) — 核心语音合成与训练框架（MIT License）
- [zacnami/gpt-sovits-character-voice](https://github.com/zacnami/gpt-sovits-character-voice) — 角色语音素材校对、特征同步与微调工作流规范
- [ml-explore/mlx-examples (mlx-whisper)](https://github.com/ml-explore/mlx-examples) — Apple Silicon 本地多语种语音识别加速
