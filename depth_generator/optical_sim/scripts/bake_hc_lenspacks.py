"""CLI entry point to bake Hasselblad HC 3-lens `.lenspack` v3 bundles (CPU or CuPy GPU).

Examples
--------
Bake a single row on CPU:
    python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py \\
        --out tmp/hc_bake --row hc50ii 0 0 9 --grid-res 624

Bake all 3 lenses on CPU (8 workers, below-normal priority) and write `.lenspack` bundles:
    python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py \\
        --out tmp/hc_bake --grid-res 624 --workers 8 --low-priority --write-packs

Bake all 3 lenses on GPU with CuPy (e.g. Colab L4):
    python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py \\
        --out tmp/hc_bake --backend cupy --grid-res 624 --workers 6 --write-packs
"""

from __future__ import annotations

import argparse
from pathlib import Path
import sys
import time

SRC_DIR = Path(__file__).resolve().parents[1] / "src"
if str(SRC_DIR) not in sys.path:
    sys.path.insert(0, str(SRC_DIR))

from optical_sim.hc_baker import (  # noqa: E402
    DEFAULT_GRID_RES,
    SOURCE_FINGERPRINT,
    bake_hc_rows,
    list_all_hc_rows,
    write_hc_lenspack,
)
from optical_sim.hc_prescriptions import HC_LENS_KEYS  # noqa: E402


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Bake Hasselblad HC 3-lens (50 II, 80, 150) PSF rows and .lenspack v3 bundles."
    )
    parser.add_argument("--out", required=True, help="Output directory (stores parts/*.npz and *.lenspack/).")
    parser.add_argument(
        "--backend",
        choices=("cpu", "cupy"),
        default="cpu",
        help="Ray-tracing backend: 'cpu' (default) or 'cupy' (GPU).",
    )
    parser.add_argument(
        "--grid-res",
        type=int,
        default=DEFAULT_GRID_RES,
        help=f"Pupil sampling grid resolution per axis (default: {DEFAULT_GRID_RES}).",
    )
    parser.add_argument(
        "--lenses",
        default=",".join(HC_LENS_KEYS),
        help="Comma-separated lens keys from {hc50ii,hc80,hc150} (ignored when --row is given).",
    )
    parser.add_argument(
        "--row",
        action="append",
        nargs=4,
        metavar=("LENS", "FOCUS_IDX", "F_IDX", "DEFOCUS_IDX"),
        help="Bake specific row(s) instead of all rows. May be specified multiple times.",
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=None,
        help="Worker process count (default: 8 for cpu, 6 for cupy).",
    )
    parser.add_argument(
        "--low-priority",
        action="store_true",
        help="Lower worker process priority on Windows (BELOW_NORMAL_PRIORITY_CLASS).",
    )
    parser.add_argument(
        "--open-only",
        action="store_true",
        help="Bake only wide-open aperture rows (f_idx == 0).",
    )
    parser.add_argument(
        "--overwrite",
        action="store_true",
        help="Re-bake rows even if a valid cached .npz exists.",
    )
    parser.add_argument(
        "--write-packs",
        action="store_true",
        help="Assemble baked rows into <lens_id>.lenspack/{psf_atlas.bin,manifest.json}.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    out_dir = Path(args.out)
    workers = args.workers if args.workers is not None else (6 if args.backend == "cupy" else 8)

    if args.row:
        jobs: list[tuple[str, int, int, int]] = []
        for lens_key, i_s, j_s, d_s in args.row:
            if lens_key not in HC_LENS_KEYS:
                raise SystemExit(f"Unknown lens key: {lens_key!r} (expected one of {HC_LENS_KEYS})")
            jobs.append((lens_key, int(i_s), int(j_s), int(d_s)))
        lens_keys = tuple(dict.fromkeys(k for k, _, _, _ in jobs))
    else:
        lens_keys = tuple(k.strip() for k in args.lenses.split(",") if k.strip())
        for k in lens_keys:
            if k not in HC_LENS_KEYS:
                raise SystemExit(f"Unknown lens key: {k!r} (expected one of {HC_LENS_KEYS})")
        jobs = list_all_hc_rows(lens_keys, open_only=args.open_only)

    t0 = time.time()
    print(
        f"HC bake start: backend={args.backend} source_fingerprint={SOURCE_FINGERPRINT} "
        f"grid_res={args.grid_res} rows={len(jobs)} workers={workers}",
        flush=True,
    )
    bake_hc_rows(
        jobs,
        out_dir=out_dir,
        grid_res=args.grid_res,
        backend=args.backend,
        workers=workers,
        low_priority=args.low_priority,
        overwrite=args.overwrite,
        progress_every=1 if len(jobs) <= 16 else 20,
    )

    if args.write_packs:
        for k in lens_keys:
            summary = write_hc_lenspack(k, out_dir=out_dir, grid_res=args.grid_res, backend=args.backend)
            print(summary, flush=True)

    print(f"HC bake finished in {time.time() - t0:.1f}s", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
