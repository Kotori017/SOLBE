"""Exports:
1. Production 5-slot 512px Pure-FP16 `depthpro2-s_w1.mlpackage.tar` (ANE-native live preview, ~52 MB).
   Sizes (HxW): 512x384 (3:4), 384x512 (4:3), 512x352 (2:3), 352x512 (3:2), 448x448 (1:1).
Use --aar with make_lens_archive.py alongside this script and lzfse installed to skip tar.
"""
import argparse
import sys, subprocess, tarfile, time
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--aar", action="store_true", help="Write a SOLBE archive instead of tar")
args = parser.parse_args()
if args.aar:
    from make_lens_archive import write_archive

repo = Path("/content/ml-depth-pro-2")
if not repo.exists():
    subprocess.check_call(["git", "clone", "-q", "--depth", "1", "https://github.com/apple-aiml-research/ml-depth-pro-2.git", str(repo)])
    subprocess.check_call([sys.executable, "-m", "pip", "install", "-q", "--no-build-isolation", "-e", str(repo), "coremltools==9.0"])
sys.path.insert(0, str(repo)); sys.path.insert(0, str(repo / "src"))

import numpy as np
import coremltools as ct
from demo.export.__main__ import FIRST_TARGET_WITH_STATE, annotate, exported_program, load_model, panning_frames, save, merge_functions
from demo.export.fp16 import fit_fp16
from demo.export.stream import CausalStep

# --- Part 1: 5-slot 512px Pure-FP16 depthpro2-s_w1 (ANE-native) ---
S_SIZES = [(512, 384), (384, 512), (512, 352), (352, 512), (448, 448)]
s_slots_dir = Path("/content/s512_slots"); s_slots_dir.mkdir(exist_ok=True)

print("[colab] === Part 1: Exporting 5-slot 512px Pure-FP16 depthpro2-s_w1 ===", flush=True)
s_model_ref = load_model("depthpro2-s")
s_rd = fit_fp16(s_model_ref, panning_frames(2, 512, 384))
del s_model_ref
print(f"[colab] depthpro2-s shared residual_divisor={s_rd}", flush=True)

s_paths, s_names = [], []
for h, w in S_SIZES:
    t0 = time.perf_counter()
    model = load_model("depthpro2-s")
    frames = panning_frames(2, h, w)
    s_rd = fit_fp16(model, frames)
    step = CausalStep(model, window=1, height=h, width=w, logit_divisors={})
    pkg = ct.convert(
        exported_program(step, frames[:1]),
        inputs=[ct.TensorType(name="frame", shape=frames[:1].shape, dtype=np.float16)],
        outputs=[ct.TensorType(name="inverse_depth", dtype=np.float16)],
        minimum_deployment_target=FIRST_TARGET_WITH_STATE,
        compute_precision=ct.precision.FLOAT16,
        skip_model_load=True,
    )
    name = f"res_{w}x{h}"
    annotate(pkg, {"demo.preset": "depthpro2-s", "demo.height": h, "demo.width": w, "demo.window": 1,
                   "depthpro2.fp16_residual_divisor": s_rd, "depthpro2.pure_fp16_ane": "1"})
    out = s_slots_dir / f"{name}.mlpackage"
    save(pkg, out)
    s_paths.append(out); s_names.append(name)
    print(f"[colab] S slot {name} done in {time.perf_counter()-t0:.1f}s", flush=True)
    del model, pkg, step

s_merged = Path("/content/merged/depthpro2-s_w1.mlpackage")
s_merged.parent.mkdir(parents=True, exist_ok=True)
merge_functions(s_paths, s_names, s_merged,
                "Depth Pro 2 S 512px (Pure-FP16 ANE preview), functions: " + ", ".join(s_names))
s_tar = Path("/content/depthpro2-s_w1.mlpackage.tar")
if args.aar:
    archive = Path("/content") / (s_merged.stem + ".aar")
    write_archive(archive, [s_merged])
else:
    archive = s_tar
    with tarfile.open(archive, "w") as tf:
        tf.add(s_merged, arcname=s_merged.name)
print(f"[done] {archive} ({archive.stat().st_size / 1e6:.1f} MB)", flush=True)
