"""CPU and CuPy GPU PSF baker for built-in and JSON prescriptions.

Traces in real mm and writes `.lenspack` v3 bundles in full-frame
equivalent mm (scaled by 21.633 / image circle radius).
"""

from __future__ import annotations

from concurrent.futures import ProcessPoolExecutor
import ctypes
import functools
import hashlib
import json
import multiprocessing as mp
import os
from pathlib import Path
import time
from typing import Callable

import numpy as np
from scipy.spatial import ConvexHull

from .hc_prescriptions import (
    FF_EQUIV_SCALE,
    HC_LENS_KEYS,
    HC_PRESCRIPTIONS,
    FF_IMAGE_CIRCLE_RADIUS_MM,
    build_hc_lens,
    hc_defocus_coc_axis_mm,
    hc_equiv_f_numbers,
    hc_equiv_infinity_efl_mm,
    hc_focus_distances_m,
)
from .lens import LensSystem
from .psf_baker import _compute_optical_character
from .raytracer import (
    RayTraceResult,
    _launch_pupil_rays,
    compute_distortion_and_vignetting,
    find_best_focus_sensor_z,
    trace_psf,
    trace_rays_3d,
)


def _source_fingerprint() -> str:
    """Identify the loaded HC calculation sources independently of checkout line endings."""
    digest = hashlib.sha256()
    for name in (
        "hc_prescriptions.py", "hc_baker.py", "raytracer.py", "lens.py",
        "dispersion.py", "surfaces.py", "psf_baker.py", "prescription.py",
    ):
        # Text mode normalizes CRLF and CR to LF before hashing.
        source = Path(__file__).with_name(name).read_text(encoding="utf-8")
        digest.update(name.encode("ascii") + b"\0")
        digest.update(source.encode("utf-8") + b"\0")
    return digest.hexdigest()


SOURCE_FINGERPRINT = _source_fingerprint()
KERNEL_SIZE = 96
DEFAULT_GRID_RES = 624
FIELD_HEIGHTS_NORM: tuple[float, ...] = (0.0, 0.15, 0.3, 0.45, 0.6, 0.75, 0.88, 1.0)
P3_LUMINANCE_WEIGHTS = np.array([0.2289746, 0.6917385, 0.0792869], dtype=np.float32)


def sampling_f_number(real_f_number: float, scale: float = FF_EQUIV_SCALE) -> float:
    """Stopped down past equiv F5, the HC 50 II corner pupil walks past 1.45x; widen to 1.65x."""
    return real_f_number * 1.45 / 1.65 if real_f_number * scale > 5.0 else real_f_number


def chunked_trace_rays_3d(
    lens: LensSystem,
    origins: np.ndarray,
    dirs: np.ndarray,
    wavelength_nm: float,
    sensor_z: float,
    f_number: float | None = None,
    record_paths: bool = False,
    chunk_size: int = 12000,
) -> tuple[RayTraceResult, np.ndarray | None]:
    """Cache-sized chunked wrapper around `trace_rays_3d` (identical rays and ordering)."""
    if record_paths or len(origins) <= chunk_size:
        return trace_rays_3d(
            lens, origins, dirs, wavelength_nm, sensor_z, f_number, record_paths
        )
    results = [
        trace_rays_3d(
            lens,
            origins[i : i + chunk_size],
            dirs[i : i + chunk_size],
            wavelength_nm,
            sensor_z,
            f_number,
        )[0]
        for i in range(0, len(origins), chunk_size)
    ]
    xy = np.concatenate([r.sensor_xy for r in results])
    valid = np.concatenate([r.valid_mask for r in results])
    return (
        RayTraceResult(
            sensor_xy=xy,
            sensor_dirs=np.concatenate([r.sensor_dirs for r in results]),
            valid_mask=valid,
            transmission=float(np.mean(valid)),
            chief_xy=xy.mean(0) if len(xy) else None,
        ),
        None,
    )


def gpu_trace_rays_3d(
    lens: LensSystem,
    origins: np.ndarray,
    dirs: np.ndarray,
    wavelength_nm: float,
    sensor_z: float,
    f_number: float | None = None,
    record_paths: bool = False,
) -> tuple[RayTraceResult, np.ndarray | None]:
    """CuPy float64 ray trace for all-sphere lenses (same rays and order as `trace_rays_3d`)."""
    if record_paths or len(origins) < 50000:
        return trace_rays_3d(
            lens, origins, dirs, wavelength_nm, sensor_z, f_number, record_paths
        )
    import cupy as cp

    f_num = lens.max_f_number if f_number is None else float(f_number)
    r_stop = lens.stop_radius_for_f_number(f_num)
    wide = f_num <= lens.max_f_number * 1.01
    nn = [float(x) for x in lens.refractive_indices(wavelength_nm)]
    x, y, z = cp.asarray(origins.T)
    dx, dy, dz = cp.asarray(dirs.T)
    inv_norm = 1.0 / cp.sqrt(dx * dx + dy * dy + dz * dz)
    dx, dy, dz = dx * inv_norm, dy * inv_norm, dz * inv_norm
    ok = cp.ones(len(x), dtype=bool)

    for i, s in enumerate(lens.surfaces):
        zv = s.z_vertex
        if s.is_planar:
            t = (zv - z) / dz
            x, y, z = x + t * dx, y + t * dy, cp.full_like(z, zv)
            nx, ny, nz = 0.0 * x, 0.0 * x, 0.0 * x - 1.0
        else:
            if s.type not in ("sphere", "stop") or s.micro_ripple_nm != 0.0:
                raise ValueError(f"gpu_trace_rays_3d only supports spherical surfaces, got {s.type!r}")
            rad = s.radius
            oz = z - zv
            b = x * dx + y * dy + (oz - rad) * dz
            disc = b * b - (x * x + y * y + oz * oz - 2.0 * rad * oz)
            ok &= disc >= 0.0
            disc = cp.sqrt(cp.maximum(disc, 0.0))
            t = -b - disc if rad > 0.0 else -b + disc
            x, y, oz = x + t * dx, y + t * dy, oz + t * dz
            g = 1.0 / cp.sqrt(x * x + y * y + (oz - rad) ** 2 + 1e-30)
            nx, ny, nz = x * g, y * g, (oz - rad) * g
            flip = cp.where(nx * dx + ny * dy + nz * dz > 0.0, -1.0, 1.0)
            nx, ny, nz = nx * flip, ny * flip, nz * flip
            z = oz + zv
        r2 = x * x + y * y
        ok &= r2 <= s.semi_diameter ** 2
        if s.is_stop:
            if wide or lens.aperture_blades < 3:
                ok &= r2 <= r_stop * r_stop
            else:
                n_blades = lens.aperture_blades
                sec = 2.0 * np.pi / n_blades
                ph = ((cp.arctan2(y, x) + 0.5 * sec) % sec) - 0.5 * sec
                curv = float(np.clip(lens.aperture_blade_curvature, 0.0, 1.0))
                re = (
                    (1.0 - curv) * r_stop * np.sqrt(np.pi / (n_blades * np.tan(np.pi / n_blades))) / cp.cos(ph)
                    + curv * r_stop
                )
                ok &= r2 <= re * re
        n1, n2 = nn[i], nn[i + 1]
        if abs(n1 - n2) >= 1e-12:
            eta = n1 / n2
            ci = -(nx * dx + ny * dy + nz * dz)
            s2 = eta * eta * cp.maximum(0.0, 1.0 - ci * ci)
            ok &= s2 < 1.0
            k_refract = eta * ci - cp.sqrt(cp.maximum(0.0, 1.0 - s2))
            dx, dy, dz = eta * dx + k_refract * nx, eta * dy + k_refract * ny, eta * dz + k_refract * nz
            inv_norm = 1.0 / cp.sqrt(dx * dx + dy * dy + dz * dz)
            dx, dy, dz = dx * inv_norm, dy * inv_norm, dz * inv_norm

    ok &= dz > 1e-9
    t = (sensor_z - z) / dz
    xy = cp.stack([x + t * dx, y + t * dy], axis=-1)[ok]
    return (
        RayTraceResult(
            sensor_xy=xy,
            sensor_dirs=cp.stack([dx, dy, dz], axis=-1)[ok],
            valid_mask=ok,
            transmission=float(ok.mean()),
            chief_xy=None,
        ),
        None,
    )


def gpu_splat_add(mono: np.ndarray, idx: tuple, weights) -> None:
    """CuPy `bincount` equivalent of `np.add.at(mono, (y0, x0), weights)`."""
    if isinstance(weights, np.ndarray):  # Small ray bundles use the CPU tracer.
        np.add.at(mono, idx, weights)
        return

    import cupy as cp

    mono += cp.asnumpy(
        cp.bincount(idx[0] * mono.shape[1] + idx[1], weights, minlength=mono.size)
    ).reshape(mono.shape)


@functools.lru_cache(maxsize=64)
def _cached_best_focus_sensor_z(lens_key: str, focus_distance_mm: float, real_f_number: float) -> float:
    lens = build_hc_lens(lens_key, focus_distance_mm)
    return find_best_focus_sensor_z(lens, focus_distance_mm, real_f_number)


def split_defocus_coc(
    lens_key: str,
    focus_distance_mm: float,
    equiv_f_number: float,
    equiv_coc_radius_mm: float,
) -> tuple[float, float, float]:
    """Convert equivalent CoC radius to `(real_object_distance_mm, extra_sensor_shift_mm, real_focus_mm)`."""
    rx = HC_PRESCRIPTIONS[lens_key]
    scale = rx.scale
    f_eq = hc_equiv_infinity_efl_mm(lens_key)
    ci = f_eq * f_eq / (2.0 * equiv_f_number * (focus_distance_mm - f_eq))
    om = 6.0 * f_eq / scale
    if equiv_coc_radius_mm >= ci:
        # Farther than infinity: pick the focus distance that gives `c` at infinity.
        d_new = max(
            f_eq + f_eq * f_eq / (2.0 * equiv_f_number * equiv_coc_radius_mm),
            rx.near_vertex_limit_m * 1e3,
        )
        extra_dz = (
            2.0
            * (equiv_f_number / scale)
            * (equiv_coc_radius_mm - f_eq * f_eq / (2.0 * equiv_f_number * (d_new - f_eq)))
            / scale
        )
        return 1e7, extra_dz, d_new
    obj_dist = focus_distance_mm / (1.0 - equiv_coc_radius_mm / ci)
    if obj_dist >= om or equiv_coc_radius_mm >= 0.0:
        return obj_dist, 0.0, focus_distance_mm
    cm = ci * (1.0 - focus_distance_mm / om)
    extra_dz = 2.0 * (equiv_f_number / scale) * (equiv_coc_radius_mm - cm) / scale
    return om, extra_dz, focus_distance_mm


def solve_field_height_for_chief_ray(
    lens: LensSystem,
    sensor_z: float,
    object_distance_mm: float,
    real_f_number: float,
    target_h_norm: float,
    trace_rays_fn: Callable = chunked_trace_rays_3d,
) -> float:
    """Solve normalized field height so the ray through the entrance pupil center lands at `h * R`."""
    if target_h_norm == 0.0:
        return 0.0
    radius_ic = lens.image_circle_radius_mm
    z_ep = lens.paraxial.entrance_pupil_z_mm
    efl = lens.paraxial.efl_mm

    def chief_y(q: float) -> float:
        tan_t = q * radius_ic / efl
        dirs = np.array([[0.0, tan_t, 1.0]], dtype=np.float64)
        back = object_distance_mm + z_ep if object_distance_mm < 1e6 else 60.0 + z_ep
        origins = np.array([[0.0, -back * tan_t, z_ep - back]], dtype=np.float64)
        res, _ = trace_rays_fn(lens, origins, dirs, 587.56, sensor_z, real_f_number)
        return float(res.sensor_xy[0, 1]) if len(res.sensor_xy) else float("nan")

    a = target_h_norm
    for _ in range(6):
        y_hit = chief_y(a)
        if not np.isfinite(y_hit):
            return a
        a *= target_h_norm * radius_ic / y_hit
    return a


def trace_hc_slice(
    lens_key: str,
    focus_distance_mm: float,
    equiv_f_number: float,
    equiv_coc_radius_mm: float,
    field_height_norm: float,
    grid_res: int = DEFAULT_GRID_RES,
    backend: str = "cpu",
) -> tuple[np.ndarray, float, float]:
    """Trace one `(focus, F, defocus, field_height)` slice and return `(rgba_psf, half_extent_eq_mm, rms_eq_mm)`."""
    scale = HC_PRESCRIPTIONS[lens_key].scale
    real_f = equiv_f_number / scale
    obj_dist, extra_dz, focus_mm = split_defocus_coc(
        lens_key, focus_distance_mm, equiv_f_number, equiv_coc_radius_mm
    )
    lens = build_hc_lens(lens_key, focus_mm)
    sensor_z = _cached_best_focus_sensor_z(lens_key, focus_mm, real_f)

    if backend == "cupy" and any(s.type not in ("sphere", "stop") or s.micro_ripple_nm for s in lens.surfaces):
        backend = "cpu"
    if backend == "cupy":
        ray_fn = gpu_trace_rays_3d
        splat_fn = gpu_splat_add
    elif backend == "cpu":
        ray_fn = chunked_trace_rays_3d
        splat_fn = None
    else:
        raise ValueError(f"Unsupported backend: {backend!r} (expected 'cpu' or 'cupy')")

    solved_h = solve_field_height_for_chief_ray(
        lens, sensor_z, obj_dist, real_f, field_height_norm, trace_rays_fn=chunked_trace_rays_3d
    )
    res = trace_psf(
        lens,
        solved_h,
        focus_mm,
        obj_dist,
        real_f,
        kernel_size=KERNEL_SIZE,
        grid_res=grid_res,
        sensor_z_override=sensor_z + extra_dz,
        sampling_f_number=sampling_f_number(real_f, scale),
        trace_rays_fn=ray_fn,
        splat_add_fn=splat_fn,
    )
    psf = res["psf"]
    rgba = np.concatenate([psf, (psf @ P3_LUMINANCE_WEIGHTS)[..., None]], axis=-1)
    return (
        rgba,
        float(res["half_extent_mm"]) * scale,
        float(res["rms_radius_mm"]) * scale,
    )


def row_npz_path(
    out_dir: str | Path,
    lens_key: str,
    grid_res: int,
    focus_idx: int,
    f_idx: int,
    defocus_idx: int,
) -> Path:
    return Path(out_dir) / "parts" / f"{lens_key}_{grid_res}_{focus_idx}_{f_idx}_{defocus_idx}.npz"


def row_fingerprint(lens_key: str) -> str:
    if lens_key in HC_LENS_KEYS:
        return SOURCE_FINGERPRINT
    return hashlib.sha256((SOURCE_FINGERPRINT + repr(HC_PRESCRIPTIONS[lens_key])).encode()).hexdigest()


def is_valid_cached_row(
    path: str | Path,
    lens_key: str,
    grid_res: int,
    focus_idx: int,
    f_idx: int,
    defocus_idx: int,
    backend: str = "cpu",
) -> bool:
    """Return True only if `path` matches the exact source_fingerprint, lens, grid, and row indices."""
    p = Path(path)
    if not p.exists():
        return False
    try:
        with np.load(p, allow_pickle=False) as d:
            if "source_fingerprint" not in d.files:
                return False
            if d["source_fingerprint"].item() != row_fingerprint(lens_key) or d["backend"].item() != backend:
                return False
            if str(d["lens_key"].item()) != lens_key:
                return False
            if int(d["grid_res"].item()) != grid_res:
                return False
            if int(d["kernel_size"].item()) != KERNEL_SIZE:
                return False
            if (
                int(d["focus_idx"].item()) != focus_idx
                or int(d["f_idx"].item()) != f_idx
                or int(d["defocus_idx"].item()) != defocus_idx
            ):
                return False
            a, e, s = d["a"], d["e"], d["s"]
            if a.shape != (len(FIELD_HEIGHTS_NORM), KERNEL_SIZE, KERNEL_SIZE, 4):
                return False
            if e.shape != (len(FIELD_HEIGHTS_NORM),) or s.shape != (len(FIELD_HEIGHTS_NORM),):
                return False
            return bool(np.isfinite(a).all() and np.isfinite(e).all() and np.isfinite(s).all())
    except Exception:
        return False


def bake_hc_row(
    lens_key: str,
    focus_idx: int,
    f_idx: int,
    defocus_idx: int,
    out_dir: str | Path,
    grid_res: int = DEFAULT_GRID_RES,
    backend: str = "cpu",
    overwrite: bool = False,
) -> Path:
    """Bake one `(focus_idx, f_idx, defocus_idx)` row of 8 field heights and save atomically."""
    out_path = row_npz_path(out_dir, lens_key, grid_res, focus_idx, f_idx, defocus_idx)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if not overwrite and is_valid_cached_row(
        out_path, lens_key, grid_res, focus_idx, f_idx, defocus_idx, backend
    ):
        return out_path

    focus_mm = hc_focus_distances_m(lens_key)[focus_idx] * 1e3
    equiv_f = hc_equiv_f_numbers(lens_key)[f_idx]
    equiv_coc = hc_defocus_coc_axis_mm(lens_key)[defocus_idx]
    slices = [
        trace_hc_slice(
            lens_key, focus_mm, equiv_f, equiv_coc, h, grid_res=grid_res, backend=backend
        )
        for h in FIELD_HEIGHTS_NORM
    ]
    tmp_path = out_path.with_name(f"{out_path.stem}.{os.getpid()}.tmp.npz")
    np.savez(
        tmp_path,
        a=np.stack([x[0] for x in slices]).astype(np.float16),
        e=np.array([x[1] for x in slices], dtype=np.float64),
        s=np.array([x[2] for x in slices], dtype=np.float64),
        source_fingerprint=row_fingerprint(lens_key),
        backend=backend,
        lens_key=np.array(lens_key),
        grid_res=np.array(grid_res, dtype=np.int32),
        kernel_size=np.array(KERNEL_SIZE, dtype=np.int32),
        focus_idx=np.array(focus_idx, dtype=np.int32),
        f_idx=np.array(f_idx, dtype=np.int32),
        defocus_idx=np.array(defocus_idx, dtype=np.int32),
    )
    os.replace(tmp_path, out_path)
    return out_path


def _relative_irradiance_at_h(
    lens: LensSystem,
    focus_distance_mm: float,
    real_f_number: float,
    sensor_z: float,
    field_height_norm: float,
) -> float:
    """Irradiance on sensor at `h`: projected solid angle area in direction cosines (555 nm)."""
    q = solve_field_height_for_chief_ray(
        lens, sensor_z, focus_distance_mm, real_f_number, field_height_norm
    )
    field_angle = float(np.arctan(q * lens.image_circle_radius_mm / lens.paraxial.efl_mm))
    origins, dirs, _ = _launch_pupil_rays(
        lens,
        field_angle,
        focus_distance_mm,
        sampling_f_number(real_f_number, FF_IMAGE_CIRCLE_RADIUS_MM / lens.image_circle_radius_mm),
        grid_res=201,
        jitter=False,
    )
    res, _ = chunked_trace_rays_3d(lens, origins, dirs, 555.0, sensor_z, real_f_number)
    return float(ConvexHull(res.sensor_dirs[:, :2]).volume)


def compute_relative_flux_curve(
    lens_key: str,
    focus_distance_mm: float,
    equiv_f_number: float,
) -> list[float]:
    """Normalized relative illumination across `FIELD_HEIGHTS_NORM` for `(focus, F)`."""
    lens = build_hc_lens(lens_key, focus_distance_mm)
    scale = HC_PRESCRIPTIONS[lens_key].scale
    real_f = equiv_f_number / scale
    sensor_z = _cached_best_focus_sensor_z(lens_key, focus_distance_mm, real_f)
    values = [
        _relative_irradiance_at_h(lens, focus_distance_mm, real_f, sensor_z, h)
        for h in FIELD_HEIGHTS_NORM
    ]
    return [v / values[0] for v in values]


def build_hc_manifest_metadata(
    lens_key: str,
) -> tuple[dict, np.ndarray]:
    """Compute all manifest fields that do not depend on per-row PSF baking.

    Returns `(manifest_dict_without_slice_extents, relative_flux_array)`.
    """
    rx = HC_PRESCRIPTIONS[lens_key]
    scale = rx.scale
    focus_m = hc_focus_distances_m(lens_key)
    f_nums = hc_equiv_f_numbers(lens_key)
    coc_axis = hc_defocus_coc_axis_mm(lens_key)
    n_shape = (len(focus_m), len(f_nums), len(coc_axis), len(FIELD_HEIGHTS_NORM))
    rel_flux = np.zeros(n_shape, dtype=np.float64)
    for i, fm in enumerate(focus_m):
        for j, fn in enumerate(f_nums):
            rel_flux[i, j] = np.array(compute_relative_flux_curve(lens_key, fm * 1e3, fn))[None]

    lens = build_hc_lens(lens_key, 1e7)
    p = lens.paraxial
    dv = {}
    for j, fn in enumerate(f_nums):
        real_f = fn / scale
        samples = compute_distortion_and_vignetting(
            lens,
            f_number=real_f,
            image_heights_mm=[h * rx.image_circle_radius_mm for h in FIELD_HEIGHTS_NORM],
            grid_res=65,
            sampling_f_number=sampling_f_number(real_f, scale),
            trace_rays_fn=chunked_trace_rays_3d,
        )["samples"]
        dv[f"{fn:.2f}"] = [
            {
                **s,
                **{k: s[k] * scale for k in s if k.startswith("y_")},
                "rel_illum_pct": 100.0 * float(rel_flux[-1, j, 0, m]),
            }
            for m, s in enumerate(samples)
        ]

    atlas_bytes = int(np.prod(n_shape) * KERNEL_SIZE * KERNEL_SIZE * 4 * 2)
    manifest = {
        "format": "lenspack",
        "version": 3,
        "units": f"full-frame equivalent mm (real mm x {scale if scale != FF_EQUIV_SCALE else 0.62074:.5f})",
        "lens": {
            "id": rx.lens_id,
            "name": rx.name,
            "patent": rx.patent,
            "focal_length_mm": round(p.efl_mm * scale, 4),
            "nominal_focal_length_mm": round(p.efl_mm * scale, 1),
            "max_f_number": round(f_nums[0], 3),
            "nominal_f_number": round(f_nums[0], 1),
            "image_circle_radius_mm": 21.633,
            "min_focus_distance_m": rx.min_focus_distance_m,
            "aperture_blades": lens.aperture_blades,
            "bfl_mm": round(p.bfl_mm * scale, 4),
            "entrance_pupil_z_mm": round(p.entrance_pupil_z_mm * scale, 4),
            "exit_pupil_z_rel_last_mm": round(p.exit_pupil_z_mm * scale, 4),
        },
        "real_lens": {
            "focal_length_mm": round(p.efl_mm, 3),
            "max_f_number": rx.real_max_f_number,
            "image_circle_radius_mm": rx.image_circle_radius_mm,
        },
        "optical_character": _compute_optical_character(lens),
        "atlas": {
            "file": "psf_atlas.bin",
            "dtype": "float16",
            "metal_pixel_format": "rgba16Float",
            "color_space": "display_p3",
            "layout": "[focus_index][f_index][defocus_index][field_index][y][x][4]",
            "shape": [*n_shape, KERNEL_SIZE, KERNEL_SIZE, 4],
            "bytes": atlas_bytes,
            "focus_distances_m": focus_m,
            "f_numbers": [round(x, 3) for x in f_nums],
            "defocus_coc_radius_mm": coc_axis,
            "field_heights_norm": list(FIELD_HEIGHTS_NORM),
            "orientation": "+y points radially outward from optical axis; rotate by pixel azimuth atan2(y, x) - pi/2",
        },
        "slice_half_extent_mm": None,
        "slice_relative_flux": np.round(rel_flux, 4).tolist(),
        "slice_rms_radius_mm": None,
        "distortion_and_vignetting": dv,
    }
    if rx.brand is not None:
        manifest["lens"]["brand"] = rx.brand
    if rx.accent_color is not None:
        manifest["lens"]["accent_color"] = rx.accent_color
    if rx.format is not None:
        manifest["real_lens"]["format"] = rx.format
    return manifest, rel_flux


def write_hc_lenspack(
    lens_key: str,
    out_dir: str | Path,
    grid_res: int = DEFAULT_GRID_RES,
    backend: str = "cpu",
) -> str:
    """Assemble baked row `.npz` files into `<lens_id>.lenspack/{psf_atlas.bin,manifest.json}`."""
    rx = HC_PRESCRIPTIONS[lens_key]
    focus_m = hc_focus_distances_m(lens_key)
    f_nums = hc_equiv_f_numbers(lens_key)
    coc_axis = hc_defocus_coc_axis_mm(lens_key)
    n_shape = (len(focus_m), len(f_nums), len(coc_axis), len(FIELD_HEIGHTS_NORM))

    atlas = np.zeros((*n_shape, KERNEL_SIZE, KERNEL_SIZE, 4), dtype=np.float16)
    extents = np.zeros(n_shape, dtype=np.float64)
    rms = np.zeros(n_shape, dtype=np.float64)

    for i in range(n_shape[0]):
        for j in range(n_shape[1]):
            for d in range(n_shape[2]):
                p = row_npz_path(out_dir, lens_key, grid_res, i, j, d)
                if not is_valid_cached_row(p, lens_key, grid_res, i, j, d, backend):
                    raise FileNotFoundError(
                        f"Missing or incompatible cached row (source_fingerprint={row_fingerprint(lens_key)}): {p}"
                    )
                with np.load(p, allow_pickle=False) as q:
                    atlas[i, j, d] = q["a"]
                    extents[i, j, d] = q["e"]
                    rms[i, j, d] = q["s"]

    manifest, rel_flux = build_hc_manifest_metadata(lens_key)
    manifest["slice_half_extent_mm"] = np.round(extents, 5).tolist()
    manifest["slice_rms_radius_mm"] = np.round(rms, 5).tolist()

    bundle_dir = Path(out_dir) / f"{rx.lens_id}.lenspack"
    bundle_dir.mkdir(parents=True, exist_ok=True)
    atlas.tofile(bundle_dir / "psf_atlas.bin")
    with open(bundle_dir / "manifest.json", "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=1, default=float)

    sums = atlas.astype(np.float32).sum(axis=(4, 5))
    return (
        f"{rx.lens_id} {n_shape} {atlas.nbytes / 2**20:.0f} MiB "
        f"finite {bool(np.isfinite(atlas).all())} "
        f"sum {sums.min():.4f}..{sums.max():.4f} "
        f"extent/|coc| {extents[..., 0, :].min() / coc_axis[-1]:.2f}.."
        f"{extents[..., -1, :].max() / coc_axis[-1]:.2f} "
        f"corner flux open {rel_flux[:, 0, 0, -1].round(2)}"
    )


def _set_below_normal_priority() -> None:
    if os.name == "nt":
        ctypes.windll.kernel32.SetPriorityClass(ctypes.c_void_p(-1), 0x4000)


def _init_worker(custom: dict, low_priority: bool) -> None:
    HC_PRESCRIPTIONS.update(custom)
    if low_priority:
        _set_below_normal_priority()


def _run_row_job(args: tuple[str, int, int, int, str, int, str, bool]) -> tuple[str, int, int, int, float]:
    lens_key, i, j, d, out_dir, grid_res, backend, overwrite = args
    t0 = time.time()
    bake_hc_row(lens_key, i, j, d, out_dir, grid_res=grid_res, backend=backend, overwrite=overwrite)
    return lens_key, i, j, d, time.time() - t0


def bake_hc_rows(
    jobs: list[tuple[str, int, int, int]],
    out_dir: str | Path,
    grid_res: int = DEFAULT_GRID_RES,
    backend: str = "cpu",
    workers: int = 8,
    low_priority: bool = False,
    overwrite: bool = False,
    progress_every: int = 20,
) -> list[tuple[str, int, int, int, float]]:
    """Bake a list of `(lens_key, focus_idx, f_idx, defocus_idx)` rows in parallel."""
    out_str = str(out_dir)
    (Path(out_dir) / "parts").mkdir(parents=True, exist_ok=True)
    payloads = [
        (k, i, j, d, out_str, grid_res, backend, overwrite)
        for k, i, j, d in jobs
    ]
    t0 = time.time()
    completed: list[tuple[str, int, int, int, float]] = []
    if workers <= 1 or len(payloads) <= 1:
        if low_priority:
            _set_below_normal_priority()
        for n, item in enumerate(payloads, 1):
            res = _run_row_job(item)
            completed.append(res)
            if progress_every > 0 and (n % progress_every == 0 or n == len(payloads)):
                print(
                    time.strftime("%H:%M:%S"),
                    f"{n}/{len(payloads)} rows {time.time() - t0:.1f}s",
                    flush=True,
                )
        return completed

    ctx = mp.get_context("spawn")
    custom = {k: HC_PRESCRIPTIONS[k] for k, *_ in jobs if k not in HC_LENS_KEYS}
    with ProcessPoolExecutor(max_workers=workers, mp_context=ctx, initializer=_init_worker,
                             initargs=(custom, low_priority)) as ex:
        for n, res in enumerate(ex.map(_run_row_job, payloads), 1):
            completed.append(res)
            if progress_every > 0 and (n % progress_every == 0 or n == len(payloads)):
                print(
                    time.strftime("%H:%M:%S"),
                    f"{n}/{len(payloads)} rows {time.time() - t0:.1f}s",
                    flush=True,
                )
    return completed


def list_all_hc_rows(
    lens_keys: tuple[str, ...] = HC_LENS_KEYS,
    open_only: bool = False,
) -> list[tuple[str, int, int, int]]:
    """Enumerate all `(lens_key, focus_idx, f_idx, defocus_idx)` rows for `lens_keys`."""
    rows: list[tuple[str, int, int, int]] = []
    for k in lens_keys:
        n_focus = len(hc_focus_distances_m(k))
        n_f = len(hc_equiv_f_numbers(k))
        n_coc = len(hc_defocus_coc_axis_mm(k))
        for i in range(n_focus):
            for j in range(n_f):
                if open_only and j != 0:
                    continue
                for d in range(n_coc):
                    rows.append((k, i, j, d))
    return rows
