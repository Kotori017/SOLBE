"""Export 2-tier (2048 / 2560) x 5-aspect Depth Pro 2 H+ Core ML model with Selective-FP32 + W8A16.

Derived from colab_export_h2048_w8.py (same export recipe, same rounding: sides are multiples of 32,
rounded up; 1:1 matches the 4:3 pixel count). 10 functions share one W8A16 weight store:
  2048 tier: res_1536x2048, res_2048x1536, res_1376x2048, res_2048x1376, res_1792x1792
  2560 tier: res_1920x2560, res_2560x1920, res_1728x2560, res_2560x1728, res_2240x2240
Each slot is exported in its own process to release memory, then passed through rewrite_h_fp16attn.py
(FP16 SDPA + conv_transpose -> conv+pixel_shuffle) before merging. Rewriting the merged package instead
stores one weight copy per function (~8.8 GB).
Output: /content/depthpro2-h_2048_2560_w8.mlpackage.tar (package depthpro2-h_t2_w8.mlpackage).

Uses:
  - Selective-FP32 on SDPA, softmax, layer_norm, reductions to avoid FP16 GPU collapse at 2048px.
  - W8A16 INT8 linear_symmetric per_channel weight quantization via coremltools.optimize.coreml
    to cut weight memory footprint & A19 Pro GPU bandwidth fetch (~1.7 GB -> ~870 MB).
Use --aar with make_lens_archive.py alongside this script and lzfse installed to skip tar.
"""
import argparse
import gc
import shutil
import subprocess
import sys
import tarfile
import time
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--aar", action="store_true", help="Write a SOLBE archive instead of tar")
parser.add_argument("--slot", help=argparse.SUPPRESS)  # child process: export one res_<W>x<H>
args = parser.parse_args()
if args.aar:
    from make_lens_archive import write_archive

repo = Path("/content/ml-depth-pro-2")
if not repo.exists():
    subprocess.check_call(
        ["git", "clone", "-q", "--depth", "1", "https://github.com/apple-aiml-research/ml-depth-pro-2.git", str(repo)]
    )
    subprocess.check_call(
        [sys.executable, "-m", "pip", "install", "-q", "--no-build-isolation", "-e", str(repo), "coremltools==9.0"]
    )
sys.path.insert(0, str(repo))
sys.path.insert(0, str(repo / "src"))

import coremltools as ct
import coremltools.optimize.coreml as cto
import numpy as np
from demo.export.__main__ import (
    FIRST_TARGET_WITH_STATE,
    annotate,
    exported_program,
    load_model,
    merge_functions,
    panning_frames,
    save,
)
from demo.export.fp16 import fit_fp16
from demo.export.stream import CausalStep

FP32_OPS = {
    "scaled_dot_product_attention",
    "softmax",
    "layer_norm",
    "reduce_mean",
    "reduce_sum",
    "reduce_max",
    "reduce_min",
}

# Order places 3:4 portrait (1536x2048) first as defaultFunctionName.
SIZES = [
    (2048, 1536),  # 3:4
    (1536, 2048),  # 4:3
    (2048, 1376),  # 2:3
    (1376, 2048),  # 3:2
    (1792, 1792),  # 1:1
    (2560, 1920),  # 3:4
    (1920, 2560),  # 4:3
    (2560, 1728),  # 2:3
    (1728, 2560),  # 3:2
    (2240, 2240),  # 1:1
]
assert all(h % 32 == 0 and w % 32 == 0 for h, w in SIZES)

SLOTS_DIR = Path("/content/h2048_2560_w8_slots")
SLOTS_DIR.mkdir(parents=True, exist_ok=True)
FINAL_PKG = Path("/content/merged/depthpro2-h_t2_w8.mlpackage")
FINAL_PKG.parent.mkdir(parents=True, exist_ok=True)
OUT_TAR = Path("/content/depthpro2-h_2048_2560_w8.mlpackage.tar")

q_cfg = cto.OptimizationConfig(
    global_config=cto.OpLinearQuantizerConfig(
        mode="linear_symmetric",
        dtype="int8",
        granularity="per_channel",
        weight_threshold=512,
    )
)


def export_slot(h, w, out):
    t0 = time.perf_counter()
    model = load_model("depthpro2-h")
    frames = panning_frames(2, h, w)
    rd = fit_fp16(model, frames)
    step = CausalStep(model, window=1, height=h, width=w, logit_divisors={})
    pkg = ct.convert(
        exported_program(step, frames[:1]),
        inputs=[ct.TensorType(name="frame", shape=frames[:1].shape, dtype=np.float16)],
        outputs=[ct.TensorType(name="inverse_depth", dtype=np.float16)],
        minimum_deployment_target=FIRST_TARGET_WITH_STATE,
        compute_precision=ct.transform.FP16ComputePrecision(op_selector=lambda op: op.op_type not in FP32_OPS),
        skip_model_load=True,
    )
    del model, step
    gc.collect()

    pkg_w8 = cto.linear_quantize_weights(pkg, config=q_cfg)
    del pkg
    gc.collect()

    annotate(
        pkg_w8,
        {
            "demo.preset": "depthpro2-h",
            "demo.height": h,
            "demo.width": w,
            "demo.window": 1,
            "depthpro2.fp16_residual_divisor": rd,
            "depthpro2.selective_fp32": ",".join(sorted(FP32_OPS)),
            "depthpro2.quantization": "w8a16_linear_symmetric",
        },
    )
    tmp = SLOTS_DIR / f".tmp_{w}x{h}.mlpackage"
    shutil.rmtree(tmp, ignore_errors=True)
    save(pkg_w8, tmp)
    tmp.rename(out)
    print(f"[slot] {out.stem} quantized W8A16 done in {time.perf_counter() - t0:.1f}s (rd={rd})", flush=True)


if args.slot:
    h, w = next((h, w) for h, w in SIZES if f"res_{w}x{h}" == args.slot)
    export_slot(h, w, SLOTS_DIR / f"{args.slot}.mlpackage")
    sys.exit()

t_all = time.perf_counter()
slot_names = [f"res_{w}x{h}" for h, w in SIZES]
slot_paths = []
# rewrite_h_fp16attn.py must sit next to this script.
rewrite = Path(__file__).with_name("rewrite_h_fp16attn.py")
for name in slot_names:
    exported = SLOTS_DIR / f"{name}.mlpackage"
    rewritten = SLOTS_DIR / f"{name}_fp16attn.mlpackage"
    slot_paths.append(rewritten)
    if rewritten.exists():
        print(f"[skip] {name} already exists", flush=True)
        continue
    if not exported.exists():
        subprocess.check_call([sys.executable, __file__, "--slot", name])
    tmp = SLOTS_DIR / f".tmp_{name}_fp16attn.mlpackage"
    shutil.rmtree(tmp, ignore_errors=True)
    subprocess.check_call([sys.executable, str(rewrite), str(exported), str(tmp), "both"])
    tmp.rename(rewritten)

t_merge = time.perf_counter()
shutil.rmtree(FINAL_PKG, ignore_errors=True)
merge_functions(
    slot_paths,
    slot_names,
    FINAL_PKG,
    "Depth Pro 2 H+ 2048/2560 tiers (selective-FP32 + W8A16, SDPA FP16, convT->conv+pixel_shuffle), functions: "
    + ", ".join(slot_names),
)
final_bytes = sum(p.stat().st_size for p in FINAL_PKG.rglob("*") if p.is_file())
print(f"[merge] {FINAL_PKG} -> {final_bytes / 1e6:.1f} MB in {time.perf_counter() - t_merge:.1f}s", flush=True)
description = ct.models.MLModel(str(FINAL_PKG), skip_model_load=True).get_spec().description
if final_bytes > 2e9 or {f.name for f in description.functions} != set(slot_names):
    raise RuntimeError("Merged package has duplicated weights or missing functions")

if args.aar:
    archive = Path("/content") / (FINAL_PKG.stem + ".aar")
    write_archive(archive, [FINAL_PKG])
else:
    archive = OUT_TAR
    with tarfile.open(archive, "w") as tf:
        tf.add(FINAL_PKG, arcname=FINAL_PKG.name)
print(f"[done] {archive} ({archive.stat().st_size / 1e6:.1f} MB) total={time.perf_counter() - t_all:.1f}s", flush=True)
