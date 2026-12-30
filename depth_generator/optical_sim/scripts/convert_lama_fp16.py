"""Convert LaMa.mlpackage (Float32 ML Program) to FP16 and W8A16, then verify
accuracy and latency against the FP32 baseline on Apple Silicon Core ML.

Usage:
    uv run --python 3.12 --with coremltools --with pillow --with numpy \\
        python convert_lama_fp16.py <src_LaMa.mlpackage> <out_dir> [sample_image]
"""

import os
import sys
import time
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto
import numpy as np
from coremltools.converters.mil.frontend.milproto.load import load as milproto_load
from PIL import Image, ImageDraw


def make_test_inputs(sample_path: str | None) -> tuple[Image.Image, Image.Image]:
    size = 800
    if sample_path and Path(sample_path).exists():
        img = Image.open(sample_path).convert("RGB").resize((size, size), Image.Resampling.LANCZOS)
    else:
        # Smooth sky gradient + diagonal architectural lines + warm foreground patch
        yy, xx = np.mgrid[0:size, 0:size].astype(np.float32) / float(size)
        r = np.clip(0.35 + 0.45 * yy + 0.15 * np.sin(xx * 24.0), 0.0, 1.0)
        g = np.clip(0.50 + 0.30 * (1.0 - yy) + 0.10 * np.cos((xx + yy) * 18.0), 0.0, 1.0)
        b = np.clip(0.78 - 0.35 * yy, 0.0, 1.0)
        arr = (np.stack([r, g, b], axis=-1) * 255.0).astype(np.uint8)
        img = Image.fromarray(arr, mode="RGB")

    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    # Diagonal bar + blob simulating foreground occluders
    draw.line([(80, 120), (720, 620)], fill=255, width=48)
    draw.ellipse([(280, 260), (500, 480)], fill=255)
    return img, mask


def convert_to_fp16(src: Path, dst: Path) -> None:
    print(f"[fp16] Loading {src} ...", flush=True)
    m = ct.models.MLModel(str(src), skip_model_load=True)
    spec = m.get_spec()
    # Load directly with iOS17 opset so iOS15-era `gather` ops receive required `validate_indices`.
    prog = milproto_load(
        model_spec=spec,
        specification_version=ct.target.iOS17,
        file_weights_dir=m.weights_dir,
    )
    out = ct.convert(
        prog,
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
        skip_model_load=True,
    )
    ospec = out.get_spec()
    del ospec.description.input[:]
    ospec.description.input.extend(spec.description.input)
    del ospec.description.output[:]
    ospec.description.output.extend(spec.description.output)
    ospec.description.metadata.shortDescription = (
        (spec.description.metadata.shortDescription or "LaMa") + " [FP16]"
    )
    ct.models.MLModel(ospec, weights_dir=out.weights_dir, skip_model_load=True).save(str(dst))
    print(f"[fp16] Saved -> {dst}", flush=True)


def convert_to_w8a16(src_fp16: Path, dst_w8: Path) -> None:
    print(f"[w8a16] Quantizing {src_fp16} ...", flush=True)
    m = ct.models.MLModel(str(src_fp16), skip_model_load=True)
    op_cfg = cto.OpLinearQuantizerConfig(
        mode="linear_symmetric",
        dtype="int8",
        granularity="per_channel",
        weight_threshold=512,
    )
    m_w8 = cto.linear_quantize_weights(m, config=cto.OptimizationConfig(global_config=op_cfg))
    m_w8.save(str(dst_w8))
    print(f"[w8a16] Saved -> {dst_w8}", flush=True)


def dir_size_mb(p: Path) -> float:
    total = sum(f.stat().st_size for f in p.rglob("*") if f.is_file())
    return total / (1024.0 * 1024.0)


def bench_model(
    label: str,
    model_path: Path,
    img: Image.Image,
    mask: Image.Image,
    ref_arr: np.ndarray | None,
    runs: int = 3,
    cu: ct.ComputeUnit = ct.ComputeUnit.CPU_AND_GPU,
) -> np.ndarray:
    t0 = time.perf_counter()
    m = ct.models.MLModel(str(model_path), compute_units=cu)
    load_ms = (time.perf_counter() - t0) * 1000.0

    # Warmup
    out = m.predict({"image": img, "mask": mask})["output"]
    arr = np.asarray(out.convert("RGB"), dtype=np.float32)

    times = []
    for _ in range(runs):
        t1 = time.perf_counter()
        _ = m.predict({"image": img, "mask": mask})
        times.append((time.perf_counter() - t1) * 1000.0)
    med_ms = float(np.median(times))

    mask_bool = np.asarray(mask, dtype=np.uint8) > 127
    finite = bool(np.all(np.isfinite(arr)))
    size_mb = dir_size_mb(model_path)

    if ref_arr is None:
        print(
            f"[{label}] size={size_mb:.1f} MB | load={load_ms:.0f} ms | "
            f"warm={med_ms:.1f} ms | finite={finite}",
            flush=True,
        )
    else:
        diff = np.abs(arr - ref_arr)
        mae_all = float(diff.mean())
        mae_hole = float(diff[mask_bool].mean())
        max_hole = float(diff[mask_bool].max())
        print(
            f"[{label}] size={size_mb:.1f} MB | load={load_ms:.0f} ms | "
            f"warm={med_ms:.1f} ms | finite={finite} | "
            f"MAE(all)={mae_all:.2f}/255 | MAE(hole)={mae_hole:.2f}/255 | max(hole)={max_hole:.1f}/255",
            flush=True,
        )
    return arr


def main() -> None:
    args = [a for a in sys.argv[1:] if a != "--bench-only"]
    bench_only = "--bench-only" in sys.argv[1:]
    if len(args) < 2:
        print("Usage: convert_lama_fp16.py [--bench-only] <src_LaMa.mlpackage> <out_dir> [sample_image]")
        sys.exit(1)

    src = Path(args[0]).resolve()
    out_dir = Path(args[1]).resolve()
    sample_path = args[2] if len(args) > 2 else None
    out_dir.mkdir(parents=True, exist_ok=True)

    dst_fp16 = out_dir / "lama_fp16.mlpackage"
    dst_w8 = out_dir / "lama_w8a16.mlpackage"

    if not bench_only:
        convert_to_fp16(src, dst_fp16)
        convert_to_w8a16(dst_fp16, dst_w8)

    img, mask = make_test_inputs(sample_path)
    print("\n=== Core ML Benchmark & Parity (800x800, ComputeUnit.CPU_AND_GPU) ===", flush=True)
    ref = bench_model("FP32 ", src, img, mask, ref_arr=None)
    bench_model("FP16 ", dst_fp16, img, mask, ref_arr=ref)
    bench_model("W8A16", dst_w8, img, mask, ref_arr=ref)


if __name__ == "__main__":
    main()
