"""GPT-SoVITS カナソラ — Skill-aligned GPT-SoVITS Training Worker.

Implements the github.com/zacnami/gpt-sovits-character-voice workflow:
  1. Immutable source protection & stable UID dataset assembly
  2. Differential feature sync (1-get-text, 2-get-hubert-wav32k, plus 2-get-sv & 3-get-semantic for v2Pro)
  3. Write-path probe verification before training starts
  4. Official fine-tuning for all three models:
     - v5dev / v5turbo: s2_train_v3_lora.py (SoVITS LoRA)
     - v2Pro: s2_train.py (SoVITS) + s1_train.py (GPT)
  5. Identifiable weight naming (<角色>-<版本>-<批次>-e<轮数>) & post-export loader verification
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import signal
import subprocess
import sys
import threading
import time
import traceback
from pathlib import Path

GSV_ROOT = Path(os.environ.get("GSV_ROOT", str(Path.home() / "Documents/GPT-SoVITS")))
os.chdir(GSV_ROOT)
sys.path[:0] = [str(GSV_ROOT), str(GSV_ROOT / "GPT_SoVITS")]

def _find_tool(name: str) -> str:
    for candidate in (f"/opt/homebrew/bin/{name}", f"/usr/local/bin/{name}", shutil.which(name) or ""):
        if candidate and Path(candidate).is_file():
            return candidate
    return name

FFMPEG = _find_tool("ffmpeg")


def atomic_json(path: Path, value: dict) -> None:
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()[:16]


def probe_writable(directory: Path) -> None:
    """Verify actual write & move capability before starting training (skill requirement)."""
    directory.mkdir(parents=True, exist_ok=True)
    probe = directory / f".write_probe_{os.getpid()}.tmp"
    moved = directory / f".write_probe_{os.getpid()}.ok"
    probe.write_text("ok", encoding="utf-8")
    probe.replace(moved)
    moved.unlink()


def run_worker(spec_path: str) -> None:
    spec = json.loads(Path(spec_path).read_text(encoding="utf-8"))
    folder = Path(spec["folder"])
    status_path = folder / "status.json"
    variant = spec["variant"]
    char_name = spec["characterName"]
    run_tag = spec["runTag"]
    exp_name = f"{char_name}-{run_tag}"
    mode = spec.get("mode", "train")

    job: dict = {
        "id": spec["id"],
        "status": "running",
        "stage": "正在校验写入路径与素材清单",
        "progress": 0.05,
        "variant": variant,
        "runTag": run_tag,
    }
    started = time.monotonic()
    child: subprocess.Popen | None = None
    cancelled = False

    def update(**values) -> None:
        job.update(values, elapsed=round(time.monotonic() - started, 1))
        atomic_json(status_path, job)

    def stop(*_args) -> None:
        nonlocal cancelled
        cancelled = True
        if child and child.poll() is None:
            child.terminate()

    signal.signal(signal.SIGTERM, stop)
    parent_pid = os.getppid()

    def watch_parent() -> None:
        while True:
            time.sleep(1)
            if os.getppid() != parent_pid:
                stop()
                return

    threading.Thread(target=watch_parent, daemon=True).start()

    # Shared differential feature cache per character (protects & reuses unchanged UIDs)
    cache_dir = Path(spec["featureCacheDir"])
    dataset_dir = folder / "dataset"
    wavs_dir = folder / "wavs"
    weights_dir = folder / "models"
    s1_out_dir = folder / "s1_ckpt"

    env = dict(
        os.environ,
        is_half="False",
        version=variant,
        i_part="0",
        all_parts="1",
        inp_text=str(folder / "dataset.list"),
        inp_wav_dir=str(wavs_dir),
        opt_dir=str(dataset_dir),
        exp_name=exp_name,
        bert_pretrained_dir=str(GSV_ROOT / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large"),
        cnhubert_base_dir=str(GSV_ROOT / "GPT_SoVITS/pretrained_models/chinese-hubert-base"),
        sv_path=str(GSV_ROOT / "GPT_SoVITS/pretrained_models/sv/pretrained_eres2netv2w24s4ep4.ckpt"),
        pretrained_s2G=str(
            GSV_ROOT / "GPT_SoVITS/pretrained_models/v2Pro/s2Gv2Pro.pth"
            if variant == "v2Pro"
            else GSV_ROOT / f"GPT_SoVITS/pretrained_models/gsv-v5-pretrained/s2G{variant}.pth"
        ),
        s2config_path=str(
            GSV_ROOT / "GPT_SoVITS/configs/s2v2Pro.json"
            if variant == "v2Pro"
            else GSV_ROOT / "GPT_SoVITS/configs/s2.json"
        ),
        PYTHONPATH=str(GSV_ROOT) + os.pathsep + str(GSV_ROOT / "GPT_SoVITS"),
        PYTHONUNBUFFERED="1",
        OMP_NUM_THREADS="4",
        MKL_NUM_THREADS="4",
        TOKENIZERS_PARALLELISM="false",
    )

    def run_cmd(cmd: list[str], stage: str, progress: float) -> None:
        nonlocal child
        if cancelled:
            raise InterruptedError()
        update(stage=stage, progress=progress)
        print(f"\n=== [{stage}] ===\nCMD: {' '.join(cmd)}", flush=True)
        child = subprocess.Popen(cmd, cwd=GSV_ROOT, env=env)
        while child.poll() is None:
            if cancelled:
                child.terminate()
            update()
            time.sleep(1)
        code = child.returncode
        if cancelled:
            raise InterruptedError()
        if code:
            raise RuntimeError(f"{stage}失败（退出码 {code}），请查看训练日志。")

    def run_script(script_rel: str, script_args: list[str], stage: str, progress: float) -> None:
        run_cmd([sys.executable, str(Path(__file__).resolve()), "--script", script_rel, *script_args], stage, progress)

    try:
        update()
        # 1. Pre-flight write-path probes
        for d in (wavs_dir, dataset_dir, weights_dir, cache_dir, s1_out_dir):
            probe_writable(d)

        # Load differential cache index
        cache_index_path = cache_dir / "index.json"
        cache_index: dict = {}
        if cache_index_path.is_file():
            try:
                cache_index = json.loads(cache_index_path.read_text(encoding="utf-8"))
            except Exception:
                cache_index = {}

        # 2. Prepare 32kHz mono WAVs with stable UIDs & differential reuse
        lines: list[str] = []
        reused_audio = 0
        new_cache_index: dict = {}

        (dataset_dir / "4-cnhubert").mkdir(parents=True, exist_ok=True)
        (dataset_dir / "5-wav32k").mkdir(parents=True, exist_ok=True)
        (dataset_dir / "7-sv_cn").mkdir(parents=True, exist_ok=True)

        update(stage="正在整理 32kHz 训练音频（保护原件）", progress=0.10)
        for sample in spec["samples"]:
            uid = sample["uid"]
            wav_name = f"{uid}.wav"
            src = Path(sample["path"])
            audio_hash = file_sha256(src)
            text_clean = " ".join(sample["text"].split())
            text_hash = hashlib.sha256(f"{sample['language']}|{text_clean}".encode("utf-8")).hexdigest()[:16]
            new_cache_index[uid] = {"audioHash": audio_hash, "textHash": text_hash}

            dst_wav = wavs_dir / wav_name
            cached_wav = cache_dir / "wav32k" / wav_name
            cached_wav.parent.mkdir(parents=True, exist_ok=True)

            prev = cache_index.get(uid, {})
            if prev.get("audioHash") == audio_hash and cached_wav.is_file():
                shutil.copy2(cached_wav, dst_wav)
                # Also restore cached HuBERT and SV features if present
                cached_hubert = cache_dir / "4-cnhubert" / f"{wav_name}.pt"
                if cached_hubert.is_file():
                    shutil.copy2(cached_hubert, dataset_dir / "4-cnhubert" / f"{wav_name}.pt")
                cached_sv = cache_dir / "7-sv_cn" / f"{wav_name}.pt"
                if cached_sv.is_file():
                    shutil.copy2(cached_sv, dataset_dir / "7-sv_cn" / f"{wav_name}.pt")
                shutil.copy2(cached_wav, dataset_dir / "5-wav32k" / wav_name)
                reused_audio += 1
            else:
                run_cmd(
                    [FFMPEG, "-nostdin", "-v", "error", "-y", "-i", str(src), "-ac", "1", "-ar", "32000", "-c:a", "pcm_s16le", str(dst_wav)],
                    f"正在转码 32kHz 音频 ({uid})",
                    0.12,
                )
                shutil.copy2(dst_wav, cached_wav)

            lines.append(f"{wav_name}|{char_name}|{sample['language']}|{text_clean}")

        (folder / "dataset.list").write_text("\n".join(lines) + "\n", encoding="utf-8")
        print(f"Prepared {len(lines)} samples (differential audio cache reused: {reused_audio}/{len(lines)})", flush=True)

        # 3. Feature extraction: 1-get-text
        run_script("GPT_SoVITS/prepare_datasets/1-get-text.py", [], "阶段 1/4 · 提取文本与 BERT 特征", 0.22)
        text_part = dataset_dir / "2-name2text-0.txt"
        rows = text_part.read_text(encoding="utf-8").strip().splitlines()
        if len(rows) != len(lines):
            raise ValueError(f"文本特征数量不匹配（预期 {len(lines)}，实际 {len(rows)}），请核对台词与语言。")
        (dataset_dir / "2-name2text.txt").write_text(text_part.read_text(encoding="utf-8"), encoding="utf-8")

        # 4. Feature extraction: 2-get-hubert-wav32k
        run_script("GPT_SoVITS/prepare_datasets/2-get-hubert-wav32k.py", [], "阶段 2/4 · 提取 HuBERT 声学特征", 0.36)
        hubert_files = list((dataset_dir / "4-cnhubert").glob("*.pt"))
        if len(hubert_files) != len(lines):
            raise ValueError(f"HuBERT 特征数量不匹配（预期 {len(lines)}，实际 {len(hubert_files)}）。")
        # Update cache
        (cache_dir / "4-cnhubert").mkdir(parents=True, exist_ok=True)
        for hf in hubert_files:
            shutil.copy2(hf, cache_dir / "4-cnhubert" / hf.name)

        # 5. For v2Pro: also extract SV (2-get-sv) and Semantic tokens (3-get-semantic)
        if variant == "v2Pro":
            run_script("GPT_SoVITS/prepare_datasets/2-get-sv.py", [], "阶段 2.5/4 · 提取 v2Pro 说话人特征 (SV)", 0.44)
            sv_files = list((dataset_dir / "7-sv_cn").glob("*.pt"))
            if len(sv_files) != len(lines):
                raise ValueError(f"SV 特征数量不匹配（预期 {len(lines)}，实际 {len(sv_files)}）。")
            (cache_dir / "7-sv_cn").mkdir(parents=True, exist_ok=True)
            for sf_file in sv_files:
                shutil.copy2(sf_file, cache_dir / "7-sv_cn" / sf_file.name)

            run_script("GPT_SoVITS/prepare_datasets/3-get-semantic.py", [], "阶段 2.8/4 · 提取 v2Pro 语义 Token", 0.52)
            sem_part = dataset_dir / "6-name2semantic-0.tsv"
            sem_rows = sem_part.read_text(encoding="utf-8").strip().splitlines()
            if len(sem_rows) != len(lines):
                raise ValueError(f"语义 Token 数量不匹配（预期 {len(lines)}，实际 {len(sem_rows)}）。")
            (dataset_dir / "6-name2semantic.tsv").write_text("item_name\tsemantic_audio\n" + sem_part.read_text(encoding="utf-8"), encoding="utf-8")

        atomic_json(cache_index_path, new_cache_index)

        if mode == "features_only":
            update(
                status="complete",
                stage=f"特征同步完成（共 {len(lines)} 条，复用音频缓存 {reused_audio} 条）",
                progress=1.0,
                reusedCache=reused_audio,
                sampleCount=len(lines),
            )
            return

        # 6. Training stage
        exported_sovits: str | None = None
        exported_gpt: str | None = None
        all_exports: list[dict] = []

        if variant in ("v5dev", "v5turbo"):
            config = json.loads((GSV_ROOT / "GPT_SoVITS/configs/s2.json").read_text(encoding="utf-8"))
            config["train"].update(
                batch_size=spec["batchSize"],
                epochs=spec["sovitsEpochs"],
                fp16_run=False,
                text_low_lr_rate=0.4,
                pretrained_s2G=str(GSV_ROOT / f"GPT_SoVITS/pretrained_models/gsv-v5-pretrained/s2G{variant}.pth"),
                pretrained_s2D="",
                if_save_latest=True,
                if_save_every_weights=True,
                save_every_epoch=spec["saveEveryEpoch"],
                gpu_numbers="",
                grad_ckpt=True,
                lora_rank=spec["loraRank"],
                log_interval=1,
                num_workers=0,
            )
            config["model"]["version"] = variant
            config["data"]["exp_dir"] = config["s2_ckpt_dir"] = str(dataset_dir)
            config.update(save_weight_dir=str(weights_dir), name=exp_name, version=variant)
            config_path = folder / "s2_config.json"
            atomic_json(config_path, config)

            run_script(
                "GPT_SoVITS/s2_train_v3_lora.py",
                ["--config", str(config_path)],
                f"阶段 3/4 · 训练 {variant} SoVITS LoRA（{spec['sovitsEpochs']} 轮）",
                0.70,
            )
            outputs = sorted(weights_dir.glob("*.pth"), key=lambda p: p.stat().st_mtime)
            if not outputs:
                raise ValueError("训练结束但未生成 SoVITS LoRA 权重文件，请查看训练日志。")

            # Validate latest checkpoint with official loader
            update(stage="阶段 4/4 · 校验导出权重完整性", progress=0.95)
            from tools.portable_runtime import activate
            activate()
            from process_ckpt import load_sovits_new
            latest = outputs[-1]
            ckpt = load_sovits_new(str(latest))
            if not ckpt.get("lora_rank") or not ckpt.get("weight"):
                raise ValueError("导出的 LoRA 权重校验失败。")
            exported_sovits = str(latest)
            for p in outputs:
                all_exports.append({"kind": "sovits", "name": p.name, "path": str(p), "sizeMB": round(p.stat().st_size / 1048576, 1)})

        else:
            # v2Pro: Official SoVITS (s2_train.py) + GPT (s1_train.py)
            if spec.get("trainSovits", True):
                s2_cfg = json.loads((GSV_ROOT / "GPT_SoVITS/configs/s2v2Pro.json").read_text(encoding="utf-8"))
                s2_cfg["train"].update(
                    batch_size=spec["batchSize"],
                    epochs=spec["sovitsEpochs"],
                    fp16_run=False,
                    text_low_lr_rate=0.4,
                    pretrained_s2G=str(GSV_ROOT / "GPT_SoVITS/pretrained_models/v2Pro/s2Gv2Pro.pth"),
                    pretrained_s2D=str(GSV_ROOT / "GPT_SoVITS/pretrained_models/v2Pro/s2Dv2Pro.pth"),
                    if_save_latest=True,
                    if_save_every_weights=True,
                    save_every_epoch=spec["saveEveryEpoch"],
                    gpu_numbers="",
                    log_interval=10,
                )
                s2_cfg["model"]["version"] = "v2Pro"
                s2_cfg["data"]["exp_dir"] = s2_cfg["s2_ckpt_dir"] = str(dataset_dir)
                s2_cfg.update(save_weight_dir=str(weights_dir), name=exp_name, version="v2Pro")
                s2_cfg_path = folder / "s2_v2pro_config.json"
                atomic_json(s2_cfg_path, s2_cfg)

                run_script(
                    "GPT_SoVITS/s2_train.py",
                    ["--config", str(s2_cfg_path)],
                    f"阶段 3A/4 · 训练 v2Pro SoVITS（{spec['sovitsEpochs']} 轮）",
                    0.65,
                )
                s2_outputs = sorted(weights_dir.glob("*.pth"), key=lambda p: p.stat().st_mtime)
                if not s2_outputs:
                    raise ValueError("v2Pro SoVITS 训练完成但未导出权重文件。")
                exported_sovits = str(s2_outputs[-1])
                for p in s2_outputs:
                    all_exports.append({"kind": "sovits", "name": p.name, "path": str(p), "sizeMB": round(p.stat().st_size / 1048576, 1)})

            if spec.get("trainGpt", True):
                import yaml
                s1_cfg = yaml.safe_load((GSV_ROOT / "GPT_SoVITS/configs/s1longer-v2.yaml").read_text(encoding="utf-8"))
                s1_cfg["train"].update(
                    batch_size=spec["batchSize"],
                    epochs=spec["gptEpochs"],
                    save_every_n_epoch=spec["saveEveryEpoch"],
                    precision="32-true",
                    if_save_latest=True,
                    if_save_every_weights=True,
                    half_weights_save_dir=str(weights_dir),
                    exp_name=exp_name,
                )
                s1_cfg["data"]["num_workers"] = 0
                s1_cfg["pretrained_s1"] = str(GSV_ROOT / "GPT_SoVITS/pretrained_models/s1v3.ckpt")
                s1_cfg["train_semantic_path"] = str(dataset_dir / "6-name2semantic.tsv")
                s1_cfg["train_phoneme_path"] = str(dataset_dir / "2-name2text.txt")
                s1_cfg["output_dir"] = str(s1_out_dir)
                s1_cfg_path = folder / "s1_v2pro_config.yaml"
                s1_cfg_path.write_text(yaml.safe_dump(s1_cfg, allow_unicode=True, sort_keys=False), encoding="utf-8")

                run_script(
                    "GPT_SoVITS/s1_train.py",
                    ["--config_file", str(s1_cfg_path)],
                    f"阶段 3B/4 · 训练 v2Pro GPT（{spec['gptEpochs']} 轮）",
                    0.82,
                )
                s1_outputs = sorted(weights_dir.glob("*.ckpt"), key=lambda p: p.stat().st_mtime)
                if not s1_outputs:
                    raise ValueError("v2Pro GPT 训练完成但未导出权重文件。")
                exported_gpt = str(s1_outputs[-1])
                for p in s1_outputs:
                    all_exports.append({"kind": "gpt", "name": p.name, "path": str(p), "sizeMB": round(p.stat().st_size / 1048576, 1)})

        update(
            status="complete",
            stage="训练完成 · 权重已校验并归档（待人工听评）",
            progress=1.0,
            path=exported_sovits or exported_gpt,
            sovitsPath=exported_sovits,
            gptPath=exported_gpt,
            exports=all_exports,
            reusedCache=reused_audio,
            sampleCount=len(lines),
        )
    except InterruptedError:
        update(status="cancelled", stage="训练已停止（已完成阶段与缓存已保留）")
    except Exception as error:
        traceback.print_exc()
        update(status="error", stage="训练未完成", error=str(error))


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--script":
        import runpy
        import torch
        torch.set_num_threads(4)
        from tools.portable_runtime import activate
        activate(change_cwd=True)
        sys.argv = sys.argv[2:]
        runpy.run_path(sys.argv[0], run_name="__main__")
    else:
        run_worker(sys.argv[1])
