#!/bin/bash
# One-click macOS environment & model setup script for GPT-SoVITS カナソラ
set -euo pipefail

GSV_DIR="${GSV_ROOT:-$HOME/Documents/GPT-SoVITS}"
HF_ENDPOINT_CHOICE="${HF_ENDPOINT:-https://huggingface.co}"

echo "=================================================="
echo "  GPT-SoVITS カナソラ — macOS 一键环境配置脚本"
echo "=================================================="
echo "目标 GPT-SoVITS 目录: $GSV_DIR"
echo ""

# 1. Check / install ffmpeg
if ! command -v ffmpeg >/dev/null 2>&1; then
    if command -v brew >/dev/null 2>&1; then
        echo "[1/5] 安装 ffmpeg..."
        brew install ffmpeg
    else
        echo "错误：未检测到 ffmpeg 或 Homebrew。请先安装 Homebrew (https://brew.sh) 后再运行本脚本。"
        exit 1
    fi
else
    echo "[1/5] 已检测到 ffmpeg: $(command -v ffmpeg)"
fi

# 2. Check / install uv
if ! command -v uv >/dev/null 2>&1; then
    echo "[2/5] 安装 uv (高速 Python 环境管理器)..."
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
else
    echo "[2/5] 已检测到 uv: $(command -v uv)"
fi

# 3. Clone GPT-SoVITS if needed
if [ ! -d "$GSV_DIR/.git" ] && [ ! -f "$GSV_DIR/webui.py" ]; then
    echo "[3/5] 克隆官方 GPT-SoVITS 仓库到 $GSV_DIR..."
    git clone https://github.com/RVC-Boss/GPT-SoVITS.git "$GSV_DIR"
else
    echo "[3/5] 已检测到现有 GPT-SoVITS 目录，跳过克隆。"
fi

# 4. Create Python 3.11 venv & install dependencies
cd "$GSV_DIR"
if [ ! -x "$GSV_DIR/.venv/bin/python" ]; then
    echo "[4/5] 创建 Python 3.11 虚拟环境并安装核心依赖..."
    uv venv --python 3.11 "$GSV_DIR/.venv"
fi

uv pip install --python "$GSV_DIR/.venv/bin/python" -r requirements.txt
if [ "$(uname -m)" = "arm64" ]; then
    echo "    检测到 Apple Silicon，安装 mlx-whisper（本地中/日/英/韩高速语音识别）..."
    uv pip install --python "$GSV_DIR/.venv/bin/python" mlx-whisper pillow
else
    uv pip install --python "$GSV_DIR/.venv/bin/python" faster-whisper pillow
fi

# 5. Guide model downloads (supports HF-Mirror for Mainland China)
echo ""
echo "[5/5] 预训练模型准备"
echo "如需使用国内镜像加速，可在运行前执行：export HF_ENDPOINT=https://hf-mirror.com"
echo "当前下载源: $HF_ENDPOINT_CHOICE"
echo ""
echo "请确保以下预训练权重已放入 $GSV_DIR/GPT_SoVITS/pretrained_models/ ："
echo "  - s1v3.ckpt"
echo "  - v2Pro/s2Gv2Pro.pth & s2Dv2Pro.pth"
echo "  - gsv-v5-pretrained/s2Gv5dev.pth, s2Gv5turbo.pth, vocoder.pth"
echo "  - sv/pretrained_eres2netv2w24s4ep4.ckpt"
echo "  - chinese-hubert-base/ & chinese-roberta-wwm-ext-large/"
echo ""
echo "配置完成！现在可以打开「GPT-SoVITS カナソラ.app」开始使用。"
