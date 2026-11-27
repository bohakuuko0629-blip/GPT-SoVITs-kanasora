"""GPT-SoVITS カナソラ — Local inference, asset, and character training backend.

Runs against the user's local GPT-SoVITS installation while keeping all
character data, training workspaces, and outputs cleanly isolated.
"""
from __future__ import annotations

import argparse
import gc
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

APP_ROOT = Path(os.environ.get("KANASORA_DATA_ROOT", Path(__file__).resolve().parents[1]))
GSV_ROOT = Path(os.environ.get("GSV_ROOT", Path.home() / "Documents/GPT-SoVITS"))
os.chdir(GSV_ROOT)
sys.path[:0] = [str(GSV_ROOT), str(GSV_ROOT / "GPT_SoVITS")]

os.environ.update(
    language="zh_CN",
    is_half="False",
    G2PW="1",
    GRADIO_ANALYTICS_ENABLED="False",
    TOKENIZERS_PARALLELISM="false",
    OMP_NUM_THREADS="4",
    MKL_NUM_THREADS="4",
)
# Only enforce offline mode if local pretrained models already exist
if (GSV_ROOT / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large").is_dir():
    os.environ.setdefault("HF_HUB_OFFLINE", "1")

DATA_ROOT = Path(os.environ.get("KANASORA_DATA_ROOT", str(APP_ROOT / "data")))
BACKEND_DIR = Path(__file__).resolve().parent
STATE_DIR = DATA_ROOT / "state"
OUTPUT_DIR = DATA_ROOT / "outputs"
CHARACTERS_DIR = DATA_ROOT / "characters"
TRAINING_DIR = DATA_ROOT / "training"
REF_EXPORTS_DIR = DATA_ROOT / "reference_exports"
LOGS_DIR = DATA_ROOT / "logs"

for _d in (STATE_DIR, OUTPUT_DIR, CHARACTERS_DIR, TRAINING_DIR, REF_EXPORTS_DIR, LOGS_DIR):
    _d.mkdir(parents=True, exist_ok=True)

def _find_tool(name: str) -> str:
    for candidate in (f"/opt/homebrew/bin/{name}", f"/usr/local/bin/{name}", shutil.which(name) or ""):
        if candidate and Path(candidate).is_file():
            return candidate
    return name

FFMPEG = _find_tool("ffmpeg")
FFPROBE = _find_tool("ffprobe")

LANGUAGES = {
    "中文": "all_zh",
    "日文": "all_ja",
    "英文": "en",
    "粤语": "all_yue",
    "韩文": "all_ko",
    "中英混合": "zh",
    "日英混合": "ja",
    "多语种混合": "auto",
}

CUT_METHODS = {
    "按标点切": "cut5",
    "凑四句一切": "cut1",
    "不切": "cut0",
    "凑50字一切": "cut2",
    "按中文句号切": "cut3",
    "按英文句号切": "cut4",
}

PRETRAINED = {
    "v5dev": {
        "gpt": GSV_ROOT / "GPT_SoVITS/pretrained_models/s1v3.ckpt",
        "sovits": GSV_ROOT / "GPT_SoVITS/pretrained_models/gsv-v5-pretrained/s2Gv5dev.pth",
        "vocoder": GSV_ROOT / "GPT_SoVITS/pretrained_models/gsv-v5-pretrained/vocoder.pth",
    },
    "v5turbo": {
        "gpt": GSV_ROOT / "GPT_SoVITS/pretrained_models/s1v3.ckpt",
        "sovits": GSV_ROOT / "GPT_SoVITS/pretrained_models/gsv-v5-pretrained/s2Gv5turbo.pth",
        "vocoder": GSV_ROOT / "GPT_SoVITS/pretrained_models/gsv-v5-pretrained/vocoder.pth",
    },
    "v2Pro": {
        "gpt": GSV_ROOT / "GPT_SoVITS/pretrained_models/s1v3.ckpt",
        "sovits": GSV_ROOT / "GPT_SoVITS/pretrained_models/v2Pro/s2Gv2Pro.pth",
        "sovits_d": GSV_ROOT / "GPT_SoVITS/pretrained_models/v2Pro/s2Dv2Pro.pth",
        "sv": GSV_ROOT / "GPT_SoVITS/pretrained_models/sv/pretrained_eres2netv2w24s4ep4.ckpt",
    },
}

jobs: dict[str, dict[str, Any]] = {}
lock = threading.Lock()
active_job_id: str | None = None
pipeline = None
loaded_key: tuple[str, str, str] | None = None
training_process: subprocess.Popen | None = None
subfix_process: subprocess.Popen | None = None
subfix_port: int | None = None
torch_mod = None


def update_job(identifier: str, **values: Any) -> None:
    with lock:
        if identifier in jobs:
            jobs[identifier].update(values)


def probe_duration(audio_path: Path) -> float:
    res = subprocess.run(
        [FFPROBE, "-v", "error", "-show_entries", "format=duration", "-of", "json", str(audio_path)],
        capture_output=True,
        text=True,
        timeout=30,
        check=True,
    )
    return float(json.loads(res.stdout)["format"]["duration"])


def scan_models() -> dict[str, Any]:
    """Verify pretrained models and scan locally available trained weights."""
    variants_info: dict[str, Any] = {}
    for variant, files in PRETRAINED.items():
        ready = all(p.is_file() for p in files.values())
        variants_info[variant] = {
            "ready": ready,
            "files": {k: {"path": str(v), "exists": v.is_file(), "sizeMB": round(v.stat().st_size / 1048576, 1) if v.is_file() else 0} for k, v in files.items()},
        }

    # Scan GPT & SoVITS weights in GSV_ROOT and Kuroneko training outputs
    weights: dict[str, dict[str, list[dict[str, Any]]]] = {
        "v5dev": {"gpt": [], "sovits": []},
        "v5turbo": {"gpt": [], "sovits": []},
        "v2Pro": {"gpt": [], "sovits": []},
    }

    dir_map = {
        "v5dev": (GSV_ROOT / "GPT_weights_v5dev", GSV_ROOT / "SoVITS_weights_v5dev"),
        "v5turbo": (GSV_ROOT / "GPT_weights_v5turbo", GSV_ROOT / "SoVITS_weights_v5turbo"),
        "v2Pro": (GSV_ROOT / "GPT_weights_v2Pro", GSV_ROOT / "SoVITS_weights_v2Pro"),
    }

    seen_paths: set[str] = set()
    for variant, (gpt_dir, sovits_dir) in dir_map.items():
        if gpt_dir.is_dir():
            for p in sorted(gpt_dir.glob("*.ckpt"), key=lambda x: x.stat().st_mtime, reverse=True):
                sp = str(p.resolve())
                if sp not in seen_paths:
                    seen_paths.add(sp)
                    weights[variant]["gpt"].append({"name": p.name, "path": sp, "source": "official_dir", "sizeMB": round(p.stat().st_size / 1048576, 1)})
        if sovits_dir.is_dir():
            for p in sorted(sovits_dir.glob("*.pth"), key=lambda x: x.stat().st_mtime, reverse=True):
                sp = str(p.resolve())
                if sp not in seen_paths:
                    seen_paths.add(sp)
                    weights[variant]["sovits"].append({"name": p.name, "path": sp, "source": "official_dir", "sizeMB": round(p.stat().st_size / 1048576, 1)})

    # Also scan Kuroneko training exports
    for p in sorted(TRAINING_DIR.glob("**/models/*.pth"), key=lambda x: x.stat().st_mtime, reverse=True):
        sp = str(p.resolve())
        if sp in seen_paths:
            continue
        meta_path = p.parents[1] / "request.json"
        var = "v5dev"
        if meta_path.is_file():
            try:
                var = json.loads(meta_path.read_text()).get("variant", "v5dev")
            except Exception:
                pass
        if var in weights:
            seen_paths.add(sp)
            weights[var]["sovits"].append({"name": p.name, "path": sp, "source": "kuroneko_trained", "sizeMB": round(p.stat().st_size / 1048576, 1)})

    for p in sorted(TRAINING_DIR.glob("**/models/*.ckpt"), key=lambda x: x.stat().st_mtime, reverse=True):
        sp = str(p.resolve())
        if sp in seen_paths:
            continue
        meta_path = p.parents[1] / "request.json"
        var = "v2Pro"
        if meta_path.is_file():
            try:
                var = json.loads(meta_path.read_text()).get("variant", "v2Pro")
            except Exception:
                pass
        if var in weights:
            seen_paths.add(sp)
            weights[var]["gpt"].append({"name": p.name, "path": sp, "source": "kuroneko_trained", "sizeMB": round(p.stat().st_size / 1048576, 1)})

    # Check ASR availability (mlx_whisper / faster_whisper / local FunASR)
    import importlib.util
    asr_dir = GSV_ROOT / "tools/asr/models/speech_paraformer-large_asr_nat-zh-cn-16k-common-vocab8404-pytorch"
    asr_ready = (
        (_find_local_mlx_whisper_model() is not None)
        or (importlib.util.find_spec("mlx_whisper") is not None)
        or (importlib.util.find_spec("faster_whisper") is not None)
        or asr_dir.is_dir()
    )
    return {
        "gsvRoot": str(GSV_ROOT),
        "variants": variants_info,
        "weights": weights,
        "asrReady": asr_ready,
        "loadedModel": {"variant": loaded_key[0], "gpt": Path(loaded_key[1]).name, "sovits": Path(loaded_key[2]).name} if loaded_key else None,
    }


def load_model(variant: str, gpt_path: str | None = None, sovits_path: str | None = None) -> tuple[str, str]:
    global torch_mod, pipeline, loaded_key
    if variant not in PRETRAINED:
        raise ValueError(f"不支持的模型版本：{variant}")

    resolved_gpt = str(Path(gpt_path).resolve()) if gpt_path and Path(gpt_path).is_file() else str(PRETRAINED[variant]["gpt"])
    resolved_sovits = str(Path(sovits_path).resolve()) if sovits_path and Path(sovits_path).is_file() else str(PRETRAINED[variant]["sovits"])
    key = (variant, resolved_gpt, resolved_sovits)

    if loaded_key == key and pipeline is not None:
        return resolved_gpt, resolved_sovits

    if torch_mod is None:
        import torch as imported_torch
        torch_mod = imported_torch
        torch_mod.set_num_threads(4)
        torch_mod.set_num_interop_threads(2)
        from tools.portable_runtime import activate
        activate(change_cwd=True)

    if pipeline is not None:
        pipeline = None
        gc.collect()

    from TTS_infer_pack.TTS import TTS, TTS_Config

    config = TTS_Config(
        {
            "custom": {
                "device": "cpu",
                "is_half": False,
                "version": variant,
                "t2s_weights_path": resolved_gpt,
                "vits_weights_path": resolved_sovits,
                "bert_base_path": str(GSV_ROOT / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large"),
                "cnhuhbert_base_path": str(GSV_ROOT / "GPT_SoVITS/pretrained_models/chinese-hubert-base"),
            }
        }
    )
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    config.configs_path = str(STATE_DIR / "tts.yaml")
    pipeline = TTS(config)
    loaded_key = key
    return resolved_gpt, resolved_sovits


def _normalize_prompt(prompt: str, prompt_lang: str) -> str:
    """Clean stray newlines and fullwidth spaces in reference prompt text."""
    lines = [ln.strip() for ln in prompt.replace("\u3000", " ").splitlines() if ln.strip()]
    if not lines:
        return ""
    sep = " " if prompt_lang == "en" else "。"
    merged = ""
    for i, ln in enumerate(lines):
        if i > 0 and merged and merged[-1] not in "，。？！,.?!~～…—、:：":
            merged += sep
        merged += ln
    return merged


def _smart_lang(lang_code: str, text: str) -> str:
    """Upgrade pure-CJK/JA language mode to mixed mode when Latin words exist so they are not dropped."""
    has_latin = bool(re.search(r"[A-Za-z]{2,}", text))
    if has_latin:
        if lang_code == "all_ja":
            return "ja"
        if lang_code == "all_zh":
            return "zh"
    return lang_code


def _split_anti_omission_chunks(text: str, lang_code: str) -> list[str]:
    """Split text into natural, short-to-medium chunks to prevent GPT early-EOS text omission."""
    # Normalize fullwidth space & slash in band/brand names like Leo/need -> Leo need
    cleaned = text.replace("\u3000", " ").replace("\r\n", "\n").replace("\r", "\n")
    cleaned = re.sub(r"([A-Za-z])/([A-Za-z])", r"\1 \2", cleaned)

    raw_chunks: list[str] = []
    for para in cleaned.split("\n"):
        para = para.strip()
        if not para:
            continue
        # Split on strong sentence boundaries while keeping the punctuation attached
        parts = re.split(r"([。！？!?]+)", para)
        buf = ""
        for part in parts:
            if not part:
                continue
            if re.fullmatch(r"[。！？!?]+", part):
                buf += part
                if buf.strip():
                    raw_chunks.append(buf.strip())
                buf = ""
            else:
                buf += part
        if buf.strip():
            raw_chunks.append(buf.strip())

    # Sub-split overly long chunks (> 42 chars) on weak punctuation (commas / wave dashes)
    refined: list[str] = []
    for chunk in raw_chunks:
        if len(chunk) <= 42:
            refined.append(chunk)
            continue
        subparts = re.split(r"([，、,;；:：～~]+)", chunk)
        cur = ""
        for sp in subparts:
            if not sp:
                continue
            if len(cur) + len(sp) > 38 and cur.strip() and not re.fullmatch(r"[，、,;；:：～~]+", sp):
                refined.append(cur.strip())
                cur = sp
            else:
                cur += sp
        if cur.strip():
            refined.append(cur.strip())

    # Merge very short trailing/standalone fragments (< 5 spoken chars) with neighbor
    merged: list[str] = []
    for c in refined:
        spoken = re.sub(r"[\W_]+", "", c)
        if not spoken:
            continue
        if merged and len(spoken) < 5:
            merged[-1] = merged[-1] + c
        else:
            merged.append(c)

    if len(merged) >= 2 and len(re.sub(r"[\W_]+", "", merged[0])) < 5:
        merged[1] = merged[0] + merged[1]
        merged.pop(0)

    # Ensure each chunk ends with terminal punctuation so GPT doesn't drift
    end_punc = "." if lang_code == "en" else "。"
    final_chunks = []
    for c in merged:
        if c[-1] not in "，。？！,.?!~～…—、:：":
            c = c + end_punc
        final_chunks.append(c)
    return final_chunks or [cleaned.strip()]


def _min_expected_duration(chunk: str, speed_factor: float) -> float:
    """Estimate conservative minimum plausible spoken duration to detect early-EOS truncation."""
    cjk_chars = len(re.findall(r"[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]", chunk))
    en_words = len(re.findall(r"[A-Za-z0-9]+", chunk))
    # Conservative lower bound: ~0.09s per CJK/kana char, ~0.18s per English word
    est = (cjk_chars * 0.09 + en_words * 0.18) / max(0.5, speed_factor)
    return max(0.45, est)


def run_generate(identifier: str, req: dict[str, Any]) -> None:
    global active_job_id
    started = time.monotonic()
    try:
        variant = req.get("variant", "v5dev")
        if variant not in ("v5dev", "v5turbo", "v2Pro"):
            raise ValueError("请选择有效的声音模型（v5dev / v5turbo / v2Pro）。")

        reference = Path(req.get("reference", ""))
        if not reference.is_file():
            raise ValueError("参考音频不存在，请重新选择。")
        prompt_raw = req.get("prompt", "").strip()
        text_raw = req.get("text", "").strip()
        if not prompt_raw or not text_raw:
            raise ValueError("请填写参考音频对应的文字和需要合成的目标文字。")

        duration = probe_duration(reference)
        if not 3.0 <= duration <= 10.0:
            raise ValueError(f"参考音频时长为 {duration:.1f} 秒，请选择 3–10 秒的清晰单人声。")

        gpt_path = req.get("gptWeight") or None
        sovits_path = req.get("sovitsWeight") or None
        update_job(identifier, stage=f"正在加载 {variant} 模型权重")
        used_gpt, used_sovits = load_model(variant, gpt_path, sovits_path)

        if jobs[identifier].get("cancelled"):
            update_job(identifier, status="cancelled", stage="已停止")
            return

        base_seed = int(req.get("seed", -1))
        sample_steps = int(req.get("sampleSteps", 32 if variant == "v5dev" else 4))
        if variant == "v5dev":
            sample_steps = max(4, min(64, sample_steps))
        elif variant == "v5turbo":
            sample_steps = max(2, min(16, sample_steps))

        cut_label = req.get("textSplitMethod", "按标点切")
        cut_method = CUT_METHODS.get(cut_label, "cut5")
        anti_omission = bool(req.get("antiOmission", True))
        speed_factor = max(0.5, min(2.0, float(req.get("speed", 1.0))))
        base_temp = max(0.05, min(2.0, float(req.get("temperature", 0.85))))
        top_k = max(1, min(100, int(req.get("topK", 12))))
        top_p = max(0.05, min(1.0, float(req.get("topP", 0.92))))
        cfg_rate = float(req.get("cfgRate", 1.3 if variant == "v5dev" else 0.0))

        raw_prompt_lang = LANGUAGES.get(req.get("referenceLanguage", "中文"), "all_zh")
        raw_text_lang = LANGUAGES.get(req.get("textLanguage", "中文"), "all_zh")
        prompt = _normalize_prompt(prompt_raw, raw_prompt_lang)
        prompt_lang = _smart_lang(raw_prompt_lang, prompt)
        text_lang = _smart_lang(raw_text_lang, text_raw)

        aux_refs: list[str] = []
        if variant == "v2Pro":
            for raw_aux in req.get("auxReferences", [])[:6]:
                ap = Path(str(raw_aux))
                if ap.is_file() and ap.resolve() != reference.resolve():
                    try:
                        ad = probe_duration(ap)
                        if 3.0 <= ad <= 10.0:
                            aux_refs.append(str(ap))
                    except Exception:
                        pass

        import numpy as np
        import soundfile as sf

        def infer_once(chunk_text: str, split_mode: str, chunk_seed: int, temp: float):
            params = {
                "text": chunk_text,
                "text_lang": _smart_lang(text_lang, chunk_text),
                "ref_audio_path": str(reference),
                "aux_ref_audio_paths": aux_refs,
                "prompt_text": prompt,
                "prompt_lang": prompt_lang,
                "top_k": top_k,
                "top_p": top_p,
                "temperature": temp,
                "repetition_penalty": 1.35,
                "speed_factor": speed_factor,
                "text_split_method": split_mode,
                "batch_size": 1,
                "parallel_infer": False,  # Serial mode avoids batch alignment truncation
                "split_bucket": False,
                "return_fragment": False,
                "fragment_interval": 0.22,
                "seed": chunk_seed,
                "use_cuda_graph": False,
                "use_flash_attention": False,
                "sample_steps": sample_steps,
                "cfg_rate": cfg_rate,
            }
            res = None
            for res in pipeline.run(params):
                if jobs[identifier].get("cancelled"):
                    return None
            return res

        retries_used = 0
        chunks_total = 1

        if anti_omission:
            chunks = _split_anti_omission_chunks(text_raw, text_lang)
            chunks_total = len(chunks)
            audio_pieces = []
            sample_rate = None

            for idx, chunk in enumerate(chunks, start=1):
                if jobs[identifier].get("cancelled"):
                    update_job(identifier, status="cancelled", stage="已停止")
                    return
                min_dur = _min_expected_duration(chunk, speed_factor)
                best_piece = None
                best_dur = -1.0

                for attempt in range(3):
                    if jobs[identifier].get("cancelled"):
                        update_job(identifier, status="cancelled", stage="已停止")
                        return
                    if attempt == 0:
                        update_job(identifier, stage=f"正在合成第 {idx}/{chunks_total} 句")
                        c_seed = (base_seed + idx - 1) if base_seed >= 0 else -1
                        c_temp = base_temp
                    else:
                        retries_used += 1
                        update_job(identifier, stage=f"检测到第 {idx}/{chunks_total} 句可能漏字，自动重试 ({attempt}/2)")
                        c_seed = -1
                        c_temp = max(0.60, round(base_temp - 0.10 * attempt, 2))

                    res = infer_once(chunk, "cut0", c_seed, c_temp)
                    if res is None:
                        continue
                    sr, wav = res
                    sample_rate = sr
                    dur = len(wav) / float(sr)
                    print(
                        f"[AntiOmission] chunk {idx}/{chunks_total} attempt {attempt + 1}: "
                        f"dur={dur:.2f}s (min_expected={min_dur:.2f}s) text={chunk!r}",
                        flush=True,
                    )
                    if dur > best_dur:
                        best_dur = dur
                        best_piece = wav
                    if dur >= min_dur:
                        break

                if best_piece is not None:
                    # Apply gentle 5ms fade at ends to prevent clicks when stitching
                    fade = min(int((sample_rate or 32000) * 0.005), len(best_piece) // 4)
                    piece = best_piece.astype(np.float32) if best_piece.dtype != np.float32 else best_piece.copy()
                    if best_piece.dtype == np.int16:
                        piece = best_piece.astype(np.float32) / 32768.0
                    if fade > 1:
                        ramp = np.linspace(0.0, 1.0, fade, dtype=np.float32)
                        piece[:fade] *= ramp
                        piece[-fade:] *= ramp[::-1]
                    audio_pieces.append(piece)

            if jobs[identifier].get("cancelled"):
                update_job(identifier, status="cancelled", stage="已停止")
                return
            if not audio_pieces or sample_rate is None:
                raise ValueError("没有生成音频，请检查参考音频与文字内容。")

            gap = np.zeros(int(sample_rate * 0.22), dtype=np.float32)
            stitched = []
            for i, p in enumerate(audio_pieces):
                if i > 0:
                    stitched.append(gap)
                stitched.append(p)
            audio = np.concatenate(stitched)
            rate = int(sample_rate)
        else:
            update_job(identifier, stage="正在合成语音")
            result = infer_once(text_raw, cut_method, base_seed, base_temp)
            if jobs[identifier].get("cancelled"):
                update_job(identifier, status="cancelled", stage="已停止")
                return
            if result is None:
                raise ValueError("没有生成音频，请检查参考音频与文字内容。")
            rate, audio = result

        destination = OUTPUT_DIR / f'{time.strftime("%Y%m%d-%H%M%S")}-{variant}-{identifier[:6]}.wav'
        sf.write(destination, audio, rate, subtype="PCM_16")
        stage_msg = (
            f"合成完成 · 分段校验 {chunks_total}/{chunks_total}"
            + (f"（防漏字重试 {retries_used} 次）" if retries_used > 0 else "")
            if anti_omission
            else "合成完成"
        )
        update_job(
            identifier,
            status="complete",
            stage=stage_msg,
            path=str(destination),
            duration=round(len(audio) / rate, 2),
            sampleRate=int(rate),
            elapsed=round(time.monotonic() - started, 1),
            loadedGpt=Path(used_gpt).name,
            loadedSovits=Path(used_sovits).name,
            variant=variant,
            chunksTotal=chunks_total,
            retriesUsed=retries_used,
        )
        (STATE_DIR / "latest.json").write_text(json.dumps(jobs[identifier], ensure_ascii=False, indent=2))
    except Exception as error:
        traceback.print_exc()
        update_job(identifier, status="error", stage="合成未完成", error=str(error))
    finally:
        with lock:
            active_job_id = None


def run_slice_audio(req: dict[str, Any]) -> dict[str, Any]:
    """Slice raw audio files using official tools/slice_audio.py, preserving originals."""
    files = req.get("files", [])
    character_id = req.get("characterId", "shared")
    if not files:
        raise ValueError("请选择至少一个音频文件进行切分。")

    threshold = int(req.get("threshold", -34))
    min_length = int(req.get("minLength", 4000))
    min_interval = int(req.get("minInterval", 300))
    hop_size = int(req.get("hopSize", 10))
    max_sil_kept = int(req.get("maxSilKept", 500))

    batch_id = f'slice-{time.strftime("%Y%m%d-%H%M%S")}-{secrets.token_hex(3)}'
    work_dir = CHARACTERS_DIR / character_id / "sliced" / batch_id
    raw_dir = CHARACTERS_DIR / character_id / "raw" / batch_id
    work_dir.mkdir(parents=True, exist_ok=True)
    raw_dir.mkdir(parents=True, exist_ok=True)

    # Copy originals into raw_dir so source material is preserved immutably
    for f in files:
        src = Path(f)
        if src.is_file():
            shutil.copy2(src, raw_dir / src.name)

    env = dict(os.environ, PYTHONPATH=str(GSV_ROOT) + os.pathsep + str(GSV_ROOT / "tools"))
    cmd = [
        sys.executable,
        str(GSV_ROOT / "tools/slice_audio.py"),
        str(raw_dir),
        str(work_dir),
        str(threshold),
        str(min_length),
        str(min_interval),
        str(hop_size),
        str(max_sil_kept),
        "0.9",
        "0.25",
        "0",
        "1",
    ]
    res = subprocess.run(cmd, cwd=GSV_ROOT, env=env, capture_output=True, text=True, timeout=600)
    if res.returncode != 0:
        raise RuntimeError(f"音频切分失败：{res.stderr[-400:] or res.stdout[-400:]}")

    sliced_items = []
    for wav in sorted(work_dir.glob("*.wav")):
        try:
            dur = probe_duration(wav)
        except Exception:
            dur = 0.0
        sliced_items.append({"path": str(wav), "name": wav.name, "duration": round(dur, 2)})

    return {"batchId": batch_id, "outputDir": str(work_dir), "rawDir": str(raw_dir), "items": sliced_items}


def _find_local_mlx_whisper_model() -> Path | None:
    """Locate locally cached MLX Whisper Large v3 (best multilingual zh/ja/en/ko accuracy on Apple Silicon)."""
    hub = Path.home() / ".cache/huggingface/hub"
    for repo in ("models--mlx-community--whisper-large-v3-mlx", "models--mlx-community--whisper-large-v3-turbo-asr-fp16"):
        snap_dir = hub / repo / "snapshots"
        if snap_dir.is_dir():
            snaps = sorted([p for p in snap_dir.iterdir() if p.is_dir()], key=lambda p: p.stat().st_mtime, reverse=True)
            for s in snaps:
                if (s / "weights.npz").is_file() or (s / "model.safetensors").is_file():
                    return s
    return None


def _normalize_whisper_lang(code: str | None) -> str:
    if not code:
        return "zh"
    c = code.lower().strip()
    if c in ("zh", "cn", "chinese"):
        return "zh"
    if c in ("ja", "jp", "japanese"):
        return "ja"
    if c in ("en", "english"):
        return "en"
    if c in ("ko", "kr", "korean"):
        return "ko"
    if c in ("yue", "cantonese"):
        return "yue"
    return "zh"


def run_asr_draft(req: dict[str, Any]) -> dict[str, Any]:
    """Run local multilingual (zh/ja/en/ko) ASR via MLX Whisper (Apple Silicon) or faster-whisper."""
    import importlib.util
    samples = req.get("samples", [])
    if not samples:
        raise ValueError("没有可供识别的音频样本。")

    # Priority 1: Apple Silicon MLX Whisper (uses local cache if present, else auto-downloads once)
    if importlib.util.find_spec("mlx_whisper") is not None:
        mlx_model = _find_local_mlx_whisper_model()
        repo_or_path = str(mlx_model) if mlx_model is not None else "mlx-community/whisper-large-v3-turbo"
        prev_offline = os.environ.get("HF_HUB_OFFLINE")
        try:
            if mlx_model is None and prev_offline:
                os.environ.pop("HF_HUB_OFFLINE", None)
            import mlx_whisper
            transcripts: dict[str, str] = {}
            languages: dict[str, str] = {}
            for s in samples:
                p = Path(s["path"])
                if not p.is_file():
                    continue
                res = mlx_whisper.transcribe(
                    str(p),
                    path_or_hf_repo=repo_or_path,
                    condition_on_previous_text=False,
                    temperature=0.0,
                )
                txt = " ".join(str(res.get("text", "")).split()).replace("|", " ").strip()
                lang = _normalize_whisper_lang(res.get("language"))
                if txt:
                    transcripts[s["id"]] = txt
                languages[s["id"]] = lang
                print(f"[MLX-Whisper] {p.name} -> ({lang}) {txt}", flush=True)
            return {
                "transcripts": transcripts,
                "languages": languages,
                "count": len(transcripts),
                "engine": "Whisper Large v3 (Apple Silicon MLX)",
            }
        except Exception as exc:
            print(f"[MLX-Whisper] fallback due to error: {exc}", flush=True)
            traceback.print_exc()
        finally:
            if prev_offline is not None:
                os.environ["HF_HUB_OFFLINE"] = prev_offline

    # Priority 2: faster-whisper (works on Intel Mac / CPU)
    if importlib.util.find_spec("faster_whisper") is not None:
        prev_offline = os.environ.get("HF_HUB_OFFLINE")
        try:
            if prev_offline:
                os.environ.pop("HF_HUB_OFFLINE", None)
            from faster_whisper import WhisperModel
            model = WhisperModel("large-v3-turbo", device="cpu", compute_type="int8")
            transcripts = {}
            languages = {}
            for s in samples:
                p = Path(s["path"])
                if not p.is_file():
                    continue
                segs, info = model.transcribe(str(p), beam_size=5, condition_on_previous_text=False)
                txt = " ".join(seg.text.strip() for seg in segs).replace("|", " ").strip()
                lang = _normalize_whisper_lang(getattr(info, "language", None))
                if txt:
                    transcripts[s["id"]] = txt
                languages[s["id"]] = lang
            return {
                "transcripts": transcripts,
                "languages": languages,
                "count": len(transcripts),
                "engine": "Whisper Large v3 Turbo (faster-whisper)",
            }
        except Exception as exc:
            print(f"[faster-whisper] fallback due to error: {exc}", flush=True)
            traceback.print_exc()
        finally:
            if prev_offline is not None:
                os.environ["HF_HUB_OFFLINE"] = prev_offline

    # Fallback to local FunASR (Chinese) if MLX Whisper is unavailable
    asr_dir = GSV_ROOT / "tools/asr/models/speech_paraformer-large_asr_nat-zh-cn-16k-common-vocab8404-pytorch"
    if not asr_dir.is_dir():
        raise ValueError("本地语音识别模型未就绪，请检查模型缓存。")

    batch_dir = STATE_DIR / f"asr-{secrets.token_hex(4)}"
    inp_dir = batch_dir / "in"
    out_dir = batch_dir / "out"
    inp_dir.mkdir(parents=True, exist_ok=True)
    out_dir.mkdir(parents=True, exist_ok=True)

    id_by_name: dict[str, str] = {}
    for s in samples:
        p = Path(s["path"])
        if p.is_file():
            link_name = f"{s['id']}{p.suffix}"
            shutil.copy2(p, inp_dir / link_name)
            id_by_name[link_name] = s["id"]

    env = dict(os.environ, PYTHONPATH=str(GSV_ROOT) + os.pathsep + str(GSV_ROOT / "tools"))
    cmd = [
        sys.executable,
        str(GSV_ROOT / "tools/asr/funasr_asr.py"),
        "-i", str(inp_dir),
        "-o", str(out_dir),
        "-s", "large",
        "-l", "zh",
        "-p", "float32",
    ]
    res = subprocess.run(cmd, cwd=GSV_ROOT, env=env, capture_output=True, text=True, timeout=600)
    transcripts = {}
    languages = {}
    list_files = list(out_dir.glob("*.list"))
    if list_files:
        for line in list_files[0].read_text(encoding="utf-8", errors="ignore").splitlines():
            parts = line.split("|")
            if len(parts) >= 4:
                fname = Path(parts[0]).name
                if fname in id_by_name:
                    sid = id_by_name[fname]
                    transcripts[sid] = parts[3].strip()
                    languages[sid] = "zh"
    shutil.rmtree(batch_dir, ignore_errors=True)
    if res.returncode != 0 and not transcripts:
        raise RuntimeError(f"ASR 识别失败：{res.stderr[-400:]}")
    return {"transcripts": transcripts, "languages": languages, "count": len(transcripts), "engine": "FunASR"}


def export_reference_folder(req: dict[str, Any]) -> dict[str, Any]:
    """Export adopted 3-10s samples to an independent reference folder per skill spec."""
    char_name = re.sub(r'[\\/:*?"<>|]+', "_", req.get("characterName", "character")).strip() or "character"
    samples = req.get("samples", [])
    dest = REF_EXPORTS_DIR / f"{char_name}-references"
    dest.mkdir(parents=True, exist_ok=True)

    manifest = []
    exported = 0
    for s in samples:
        src = Path(s.get("path", ""))
        if not src.is_file():
            continue
        dur = float(s.get("duration", 0))
        if not 3.0 <= dur <= 10.0:
            continue
        text = " ".join(str(s.get("text", "")).split())
        uid = str(s.get("uid", s.get("id", "uid")))
        safe_text = re.sub(r'[\\/:*?"<>|\r\n]+', "_", text)[:40].strip("_ ") or "clip"
        base_name = f"{safe_text}__{uid}"
        wav_dst = dest / f"{base_name}{src.suffix or '.wav'}"
        txt_dst = dest / f"{base_name}.txt"
        shutil.copy2(src, wav_dst)
        txt_dst.write_text(text + "\n", encoding="utf-8")
        manifest.append({"uid": uid, "file": wav_dst.name, "prompt": text, "language": s.get("language", "zh"), "duration": dur})
        exported += 1

    (dest / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"folder": str(dest), "exported": exported}


def open_subfix_review(req: dict[str, Any]) -> dict[str, Any]:
    """Launch official tools/subfix_webui.py for material proofreading."""
    global subfix_process, subfix_port
    character_id = req.get("characterId", "character")
    samples = req.get("samples", [])
    if not samples:
        raise ValueError("请先导入素材再打开官方审核页。")

    review_dir = TRAINING_DIR / character_id / "review"
    review_dir.mkdir(parents=True, exist_ok=True)
    list_path = review_dir / "review.list"
    lines = []
    for s in samples:
        text = " ".join(str(s.get("text", "")).split()).replace("|", " ")
        lines.append(f"{s['path']}|{character_id}|{s.get('language', 'zh')}|{text}")
    list_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    if subfix_process is not None and subfix_process.poll() is None:
        subfix_process.terminate()
        try:
            subfix_process.wait(timeout=3)
        except Exception:
            subfix_process.kill()

    subfix_port = 9876
    env = dict(os.environ, PYTHONPATH=str(GSV_ROOT))
    log_file = (LOGS_DIR / "subfix_webui.log").open("w")
    subfix_process = subprocess.Popen(
        [
            sys.executable,
            str(GSV_ROOT / "tools/subfix_webui.py"),
            "--load_list", str(list_path),
            "--webui_port", str(subfix_port),
            "--is_share", "False",
        ],
        cwd=GSV_ROOT,
        env=env,
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    return {"url": f"http://127.0.0.1:{subfix_port}", "listPath": str(list_path), "pid": subfix_process.pid}


def validate_training(req: dict[str, Any]) -> dict[str, Any]:
    character = str(req.get("character", "")).strip()
    character_name = re.sub(r'[\\/:*?"<>|\s]+', "_", str(req.get("characterName", "character"))).strip("_") or "character"
    if not character or character == "draft":
        raise ValueError("请先保存一个角色，再进行训练。")

    variant = req.get("variant", "v5dev")
    if variant not in ("v5dev", "v5turbo", "v2Pro"):
        raise ValueError("请选择有效的训练模型（v5dev / v5turbo / v2Pro）。")

    if not req.get("materialApproved", False):
        raise ValueError("根据训练规范，启动训练前请先在素材校对阶段点击「确认采用当前素材版本」或勾选「明确免检」。")

    sovits_epochs = int(req.get("sovitsEpochs", 4 if variant == "v2Pro" else 2))
    gpt_epochs = int(req.get("gptEpochs", 8 if variant == "v2Pro" else 0))
    batch_size = int(req.get("batchSize", 1 if variant != "v2Pro" else 2))
    lora_rank = int(req.get("loraRank", 8))
    save_every = int(req.get("saveEveryEpoch", 1 if variant != "v2Pro" else 4))
    train_gpt = bool(req.get("trainGpt", variant == "v2Pro"))
    train_sovits = bool(req.get("trainSovits", True))
    mode = req.get("mode", "train")  # "features_only" or "train"

    if not 1 <= sovits_epochs <= 50:
        raise ValueError("SoVITS 训练轮数应在 1–50 之间。")
    if variant == "v2Pro" and train_gpt and not 1 <= gpt_epochs <= 50:
        raise ValueError("GPT 训练轮数应在 1–50 之间。")

    samples = req.get("samples", [])
    adopted = [s for s in samples if s.get("status", "adopted") != "excluded"]
    if not 2 <= len(adopted) <= 500:
        raise ValueError("请至少保留 2 条（最多 500 条）已采用的同角色音频并标注台词。")

    cleaned = []
    uids = set()
    for idx, s in enumerate(adopted, start=1):
        uid = str(s.get("uid") or f"u{idx:04d}")
        if uid in uids:
            raise ValueError(f"素材 UID 重复：{uid}")
        uids.add(uid)
        p = Path(s.get("path", "")).resolve()
        if not p.is_file():
            raise ValueError(f"训练音频不存在：{p.name}")
        text = " ".join(str(s.get("text", "")).split())
        if not text or len(text) > 2000 or "|" in text:
            raise ValueError(f"素材 {uid} 缺少有效台词或包含非法字符 |。")
        lang = s.get("language", "zh")
        if lang not in ("zh", "en", "ja", "yue", "ko"):
            raise ValueError(f"素材 {uid} 语言无效：{lang}")
        dur = probe_duration(p)
        if not 1.5 <= dur <= 30.0:
            raise ValueError(f"{p.name} 时长为 {dur:.1f} 秒，请切分为 3–30 秒片段。")
        cleaned.append({"id": s.get("id", uid), "uid": uid, "path": str(p), "text": text, "language": lang, "duration": round(dur, 2)})

    return {
        "character": character,
        "characterName": character_name,
        "variant": variant,
        "sovitsEpochs": sovits_epochs,
        "gptEpochs": gpt_epochs,
        "batchSize": batch_size,
        "loraRank": lora_rank,
        "saveEveryEpoch": save_every,
        "trainGpt": train_gpt,
        "trainSovits": train_sovits,
        "mode": mode,
        "samples": cleaned,
        "materialVersion": req.get("materialVersion", ""),
    }


def run_training_job(identifier: str, spec: dict[str, Any]) -> None:
    global active_job_id, pipeline, loaded_key, training_process
    folder = Path(spec["folder"])
    try:
        pipeline = None
        loaded_key = None
        gc.collect()
        (folder / "request.json").write_text(json.dumps(spec, ensure_ascii=False, indent=2), encoding="utf-8")
        log_path = folder / "training.log"
        worker_path = BACKEND_DIR / "training_worker.py"
        with log_path.open("w", encoding="utf-8") as log_file:
            training_process = subprocess.Popen(
                [sys.executable, "-u", str(worker_path), str(folder / "request.json")],
                cwd=GSV_ROOT,
                stdout=log_file,
                stderr=subprocess.STDOUT,
            )
            while training_process.poll() is None:
                if jobs[identifier].get("cancelled"):
                    training_process.terminate()
                try:
                    data = json.loads((folder / "status.json").read_text(encoding="utf-8"))
                    update_job(identifier, **{k: v for k, v in data.items() if k != "id"})
                except (OSError, ValueError):
                    pass
                time.sleep(1)

            if jobs[identifier].get("cancelled"):
                update_job(identifier, status="cancelled", stage="训练已停止")
            else:
                try:
                    data = json.loads((folder / "status.json").read_text(encoding="utf-8"))
                    if data.get("status") == "running":
                        raise RuntimeError("训练进程意外退出，请查看训练日志。")
                    update_job(identifier, **{k: v for k, v in data.items() if k != "id"})
                except OSError:
                    raise RuntimeError("训练进程未写入状态文件，请查看训练日志。")
    except Exception as error:
        update_job(identifier, status="error", stage="训练未完成", error=str(error))
    finally:
        training_process = None
        with lock:
            active_job_id = None


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args: Any) -> None:
        pass

    def reply(self, data: Any, status: int = 200) -> None:
        payload = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def authorized(self) -> bool:
        if self.headers.get("Authorization") != "Bearer " + args.token:
            self.reply({"error": "Unauthorized"}, 401)
            return False
        return True

    def do_GET(self) -> None:
        if not self.authorized():
            return
        if self.path == "/health":
            return self.reply({"status": "ready", "loaded": loaded_key[0] if loaded_key else None})
        if self.path == "/models":
            return self.reply(scan_models())
        if self.path.startswith("/jobs/"):
            job_id = self.path.split("/")[-1]
            with lock:
                job = dict(jobs.get(job_id, {}))
            if not job:
                return self.reply({"error": "Not found"}, 404)
            # Attach last 25 lines of training log if available
            lp = job.get("logPath")
            if lp and Path(lp).is_file():
                try:
                    lines = Path(lp).read_text(encoding="utf-8", errors="ignore").splitlines()
                    job["logTail"] = "\n".join(lines[-25:])
                except Exception:
                    pass
            return self.reply(job)
        self.reply({"error": "Not found"}, 404)

    def do_POST(self) -> None:
        global active_job_id
        if not self.authorized():
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if size > 5_000_000:
                raise ValueError("请求体过大。")
            req = json.loads(self.rfile.read(size) or "{}")

            if self.path == "/generate":
                with lock:
                    if active_job_id:
                        return self.reply({"error": "已有合成或训练任务正在运行。"}, 409)
                    identifier = secrets.token_hex(12)
                    jobs[identifier] = {"id": identifier, "status": "running", "stage": "正在准备合成"}
                    active_job_id = identifier
                threading.Thread(target=run_generate, args=(identifier, req), daemon=True).start()
                return self.reply({"id": identifier})

            if self.path == "/train":
                spec = validate_training(req)
                with lock:
                    if active_job_id:
                        return self.reply({"error": "已有合成或训练任务正在运行。"}, 409)
                    identifier = secrets.token_hex(12)
                    run_tag = f'{time.strftime("%Y%m%d-%H%M%S")}-{spec["variant"]}-{identifier[:4]}'
                    folder = TRAINING_DIR / spec["character"] / run_tag
                    folder.mkdir(parents=True, exist_ok=True)
                    spec["id"] = identifier
                    spec["runTag"] = run_tag
                    spec["folder"] = str(folder)
                    spec["featureCacheDir"] = str(TRAINING_DIR / spec["character"] / "feature_cache")
                    jobs[identifier] = {
                        "id": identifier,
                        "status": "running",
                        "stage": "正在初始化训练工作区",
                        "logPath": str(folder / "training.log"),
                        "runTag": run_tag,
                        "variant": spec["variant"],
                    }
                    active_job_id = identifier
                threading.Thread(target=run_training_job, args=(identifier, spec), daemon=True).start()
                return self.reply(jobs[identifier])

            if self.path == "/slice":
                return self.reply(run_slice_audio(req))

            if self.path == "/asr":
                return self.reply(run_asr_draft(req))

            if self.path == "/export-references":
                return self.reply(export_reference_folder(req))

            if self.path == "/open-subfix":
                return self.reply(open_subfix_review(req))

            if self.path == "/cancel":
                with lock:
                    if active_job_id and active_job_id in jobs:
                        jobs[active_job_id]["cancelled"] = True
                        jobs[active_job_id]["stage"] = "正在停止，请稍候"
                        if pipeline is not None:
                            pipeline.stop()
                return self.reply({"ok": True})

            self.reply({"error": "Not found"}, 404)
        except Exception as error:
            traceback.print_exc()
            self.reply({"error": str(error)}, 400)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--token", required=True)
    args = parser.parse_args()

    parent_pid = os.getppid()

    def watch_parent() -> None:
        while True:
            time.sleep(2)
            if os.getppid() != parent_pid:
                if subfix_process is not None and subfix_process.poll() is None:
                    subfix_process.terminate()
                os._exit(0)

    threading.Thread(target=watch_parent, daemon=True).start()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    (STATE_DIR / "connection.json").write_text(json.dumps({"port": server.server_port, "pid": os.getpid()}))
    print(f"GPT-SoVITS カナソラ backend ready on 127.0.0.1:{server.server_port}", flush=True)
    server.serve_forever()
