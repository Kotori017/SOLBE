"""Export 2-tier (2048 / 2560) x 5-aspect Depth Pro 2 H+ Core ML model with Selective-FP32 + W8A16.

Derived from colab_export_h2048_w8.py (same export recipe, same rounding: sides are multiples of 32,
rounded up; 1:1 matches the 4:3 pixel count). 10 functions share one W8A16 weight store:
  2048 tier: res_1536x2048, res_2048x1536, res_1376x2048, res_2048x1376, res_1792x1792
  2560 tier: res_1920x2560, res_2560x1920, res_1728x2560, res_2560x1728, res_2240x2240
Then rewrite_h_fp16attn.py (FP16 SDPA + conv_transpose -> conv+pixel_shuffle), as for depthpro2-h_w1.
Output: /content/depthpro2-h_2048_2560_w8.mlpackage.tar (package depthpro2-h_t2_w8.mlpackage).

Uses:
  - Selective-FP32 on SDPA, softmax, layer_norm, reductions to avoid FP16 GPU collapse at 2048px.
  - W8A16 INT8 linear_symmetric per_channel weight quantization via coremltools.optimize.coreml
    to cut weight memory footprint & A19 Pro GPU bandwidth fetch (~1.7 GB -> ~870 MB).
"""
import gc
import os
import subprocess
import sys
import tarfile
import time
from pathlib import Path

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
MERGED_PKG = Path("/content/merged/depthpro2-h_t2_w8_fp32attn.mlpackage")
FINAL_PKG = Path("/content/merged/depthpro2-h_t2_w8.mlpackage")
MERGED_PKG.parent.mkdir(parents=True, exist_ok=True)
OUT_TAR = Path("/content/depthpro2-h_2048_2560_w8.mlpackage.tar")

q_cfg = cto.OptimizationConfig(
    global_config=cto.OpLinearQuantizerConfig(
        mode="linear_symmetric",
        dtype="int8",
        granularity="per_channel",
        weight_threshold=512,
    )
)

t_all = time.perf_counter()
slot_paths = []
slot_names = []

for h, w in SIZES:
    name = f"res_{w}x{h}"
    out = SLOTS_DIR / f"{name}.mlpackage"
    slot_names.append(name)
    slot_paths.append(out)
    if out.exists():
        print(f"[skip] {name} already exists", flush=True)
        continue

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
    save(pkg_w8, tmp)
    tmp.rename(out)
    del pkg_w8
    gc.collect()
    print(f"[slot] {name} quantized W8A16 done in {time.perf_counter() - t0:.1f}s (rd={rd})", flush=True)

t_merge = time.perf_counter()
merge_functions(
    slot_paths,
    slot_names,
    MERGED_PKG,
    "Depth Pro 2 H+ 2048/2560 tiers (selective-FP32 + W8A16 weight-quantized), functions: " + ", ".join(slot_names),
)

merged_bytes = sum(p.stat().st_size for p in MERGED_PKG.rglob("*") if p.is_file())
print(f"[merge] {MERGED_PKG} -> {merged_bytes / 1e6:.1f} MB in {time.perf_counter() - t_merge:.1f}s", flush=True)

# Same post-process as the current app model depthpro2-h_w1: SDPA runs in FP16,
# conv_transpose -> 1x1 conv + pixel_shuffle. rewrite_h_fp16attn.py must sit next to this script.
t_rw = time.perf_counter()
subprocess.check_call([sys.executable, str(Path(__file__).with_name("rewrite_h_fp16attn.py")), str(MERGED_PKG), str(FINAL_PKG), "both"])
final_bytes = sum(p.stat().st_size for p in FINAL_PKG.rglob("*") if p.is_file())
print(f"[fp16attn] {FINAL_PKG} -> {final_bytes / 1e6:.1f} MB in {time.perf_counter() - t_rw:.1f}s", flush=True)

with tarfile.open(OUT_TAR, "w") as tf:
    tf.add(FINAL_PKG, arcname=FINAL_PKG.name)

print(f"[done] {OUT_TAR} ({OUT_TAR.stat().st_size / 1e6:.1f} MB) total={time.perf_counter() - t_all:.1f}s", flush=True)
