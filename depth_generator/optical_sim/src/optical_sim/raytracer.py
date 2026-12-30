"""Vectorized 3D polychromatic ray tracer and spatially varying PSF generator."""

from __future__ import annotations

from dataclasses import dataclass
import functools
from typing import Callable

import numpy as np
from scipy.ndimage import map_coordinates

from .dispersion import (
    SPECTRAL_WAVELENGTHS_NM,
    reference_wavelength_nm,
    spectral_weights_rgb,
)
from .lens import LensSystem
from .surfaces import aperture_pass_mask


@dataclass
class RayTraceResult:
    """Output of 3D ray tracing to the sensor plane."""

    sensor_xy: np.ndarray  # (M, 2) hit positions in mm on sensor plane (valid rays only)
    sensor_dirs: np.ndarray  # (M, 3) unit ray directions arriving at sensor (valid rays only)
    valid_mask: np.ndarray  # (N,) bool mask of launched rays that survived all apertures & TIR
    transmission: float  # Fraction of launched entrance-pupil rays that survived
    chief_xy: np.ndarray | None = None  # (2,) centroid/chief ray position in mm


def _refract_snell(
    dirs: np.ndarray, normals: np.ndarray, n1: float, n2: float
) -> tuple[np.ndarray, np.ndarray]:
    """Vectorized 3D Snell refraction. Normals oppose incident rays (dot(n, d) < 0)."""
    if abs(n1 - n2) < 1e-12:
        return dirs, np.ones(dirs.shape[0], dtype=bool)
    eta = n1 / n2
    cos_i = -np.sum(normals * dirs, axis=-1)
    sin2_t = (eta * eta) * np.maximum(0.0, 1.0 - cos_i * cos_i)
    valid = sin2_t < 1.0
    cos_t = np.sqrt(np.maximum(0.0, 1.0 - sin2_t))
    out = eta * dirs + (eta * cos_i - cos_t)[:, None] * normals
    norm = np.linalg.norm(out, axis=-1, keepdims=True)
    out = out / np.maximum(norm, 1e-30)
    return out, valid


def trace_rays_3d(
    lens: LensSystem,
    origins: np.ndarray,
    dirs: np.ndarray,
    wavelength_nm: float,
    sensor_z: float,
    f_number: float | None = None,
    record_paths: bool = False,
) -> tuple[RayTraceResult, np.ndarray | None]:
    """Trace a batch of 3D rays through `lens` onto the plane z = `sensor_z`."""
    n_rays = origins.shape[0]
    f_num = lens.max_f_number if f_number is None else float(f_number)
    stop_radius = lens.stop_radius_for_f_number(f_num)
    is_wide_open = f_num <= lens.max_f_number * 1.01

    n_arr = lens.refractive_indices(wavelength_nm)
    pos = origins.astype(np.float64, copy=True)
    d = dirs.astype(np.float64, copy=True)
    d /= np.linalg.norm(d, axis=-1, keepdims=True)
    alive = np.ones(n_rays, dtype=bool)

    paths = None
    if record_paths:
        paths = np.full((len(lens.surfaces) + 2, n_rays, 3), np.nan, dtype=np.float64)
        paths[0] = pos

    for i, surf in enumerate(lens.surfaces):
        if not np.any(alive):
            break
        pts, normals, hit_ok = surf.intersect_and_normal(pos[alive], d[alive])

        # Aperture / semi-diameter vignetting test
        if surf.is_stop:
            ap_ok = aperture_pass_mask(
                pts[:, 0],
                pts[:, 1],
                radius=stop_radius,
                is_wide_open=is_wide_open,
                blades=lens.aperture_blades,
                blade_curvature=lens.aperture_blade_curvature,
            )
            # Also clip by mechanical stop housing semi_diameter
            ap_ok &= (pts[:, 0] ** 2 + pts[:, 1] ** 2) <= (surf.semi_diameter ** 2)
        else:
            ap_ok = (pts[:, 0] ** 2 + pts[:, 1] ** 2) <= (surf.semi_diameter ** 2)

        n1, n2 = float(n_arr[i]), float(n_arr[i + 1])
        new_d, tir_ok = _refract_snell(d[alive], normals, n1, n2)
        step_ok = hit_ok & ap_ok & tir_ok

        alive_idx = np.flatnonzero(alive)
        pos[alive_idx] = pts
        d[alive_idx] = new_d
        alive[alive_idx[~step_ok]] = False

        if record_paths:
            paths[i + 1, alive_idx[step_ok]] = pts[step_ok]

    # Propagate surviving rays to sensor plane z = sensor_z
    if np.any(alive):
        dz = d[alive, 2]
        ok_z = dz > 1e-9
        alive_idx = np.flatnonzero(alive)
        t_s = np.where(ok_z, (sensor_z - pos[alive, 2]) / np.where(ok_z, dz, 1.0), 0.0)
        sensor_pts = pos[alive] + t_s[:, None] * d[alive]
        alive[alive_idx[~ok_z]] = False
        if record_paths:
            paths[-1, alive_idx[ok_z]] = sensor_pts[ok_z]

    sensor_xy = (
        pos[alive, :2] + ((sensor_z - pos[alive, 2]) / d[alive, 2])[:, None] * d[alive, :2]
        if np.any(alive)
        else np.zeros((0, 2), dtype=np.float64)
    )
    sensor_dirs = d[alive] if np.any(alive) else np.zeros((0, 3), dtype=np.float64)
    chief_xy = sensor_xy.mean(axis=0) if len(sensor_xy) > 0 else None

    res = RayTraceResult(
        sensor_xy=sensor_xy,
        sensor_dirs=sensor_dirs,
        valid_mask=alive,
        transmission=float(np.mean(alive)),
        chief_xy=chief_xy,
    )
    return res, paths


def find_best_focus_sensor_z(
    lens: LensSystem,
    focus_distance_mm: float = np.inf,
    f_number: float | None = None,
    n_grid: int = 33,
) -> float:
    """Find the sensor plane z (mm) minimizing on-axis RMS spot radius at reference wavelength.

    Accounts for spherical aberration focus shift (unlike pure paraxial focus), matching
    how a photographer focuses through a viewfinder / live view at the working aperture.
    """
    lam = reference_wavelength_nm(lens.reference_line)
    z_parax = lens.paraxial_sensor_z_for_object(focus_distance_mm, lam)
    f_num = lens.max_f_number if f_number is None else float(f_number)
    r_ep = (lens.paraxial.efl_mm / (2.0 * f_num)) * 1.05
    z_ep = lens.paraxial.entrance_pupil_z_mm

    u = np.linspace(-r_ep, r_ep, n_grid)
    gx, gy = np.meshgrid(u, u)
    mask = (gx * gx + gy * gy) <= (r_ep * r_ep)
    px, py = gx[mask], gy[mask]

    if not np.isfinite(focus_distance_mm):
        origins = np.stack([px, py, np.full_like(px, -1.0)], axis=-1)
        dirs = np.tile(np.array([0.0, 0.0, 1.0]), (len(px), 1))
    else:
        z_obj = -float(focus_distance_mm)
        origins = np.tile(np.array([0.0, 0.0, z_obj]), (len(px), 1))
        targets = np.stack([px, py, np.full_like(px, z_ep)], axis=-1)
        dirs = targets - origins
        dirs /= np.linalg.norm(dirs, axis=-1, keepdims=True)

    res, _ = trace_rays_3d(lens, origins, dirs, lam, sensor_z=z_parax, f_number=f_num)
    if len(res.sensor_xy) < 4:
        return z_parax

    # Linearized exact minimum of sum |x0 + dz * (dx/dz)|^2 over dz
    x0 = res.sensor_xy[:, 0]
    y0 = res.sensor_xy[:, 1]
    sx = res.sensor_dirs[:, 0] / res.sensor_dirs[:, 2]
    sy = res.sensor_dirs[:, 1] / res.sensor_dirs[:, 2]
    denom = np.sum(sx * sx + sy * sy)
    if denom < 1e-18:
        return z_parax
    dz_opt = -np.sum(x0 * sx + y0 * sy) / denom
    # Guard against wild outliers
    dz_opt = float(np.clip(dz_opt, -2.0, 2.0))
    return z_parax + dz_opt


def _launch_pupil_rays(
    lens: LensSystem,
    field_angle_rad: float,
    object_distance_mm: float,
    f_number: float,
    grid_res: int,
    jitter: bool = True,
    rng: np.random.Generator | None = None,
) -> tuple[np.ndarray, np.ndarray, float]:
    """Generate stratified pupil rays from an object point at angle `field_angle_rad`
    (in the y-z meridional plane) and distance `object_distance_mm` (or inf).

    Returns (origins, dirs, pupil_oversample_area_ratio).
    """
    r_ep = lens.paraxial.efl_mm / (2.0 * f_number)
    # Oversample pupil plane generously so off-axis pupil shift / spherical aberration
    # never artificially clips rays before physical lens element semi-diameters do.
    r_sample = r_ep * 1.45
    z_ep = lens.paraxial.entrance_pupil_z_mm

    lin = np.linspace(-1.0, 1.0, grid_res)
    step = 2.0 / max(grid_res - 1, 1)
    gx, gy = np.meshgrid(lin, lin)
    if jitter:
        if rng is None:
            rng = np.random.default_rng(42)
        gx = gx + rng.uniform(-0.5 * step, 0.5 * step, size=gx.shape)
        gy = gy + rng.uniform(-0.5 * step, 0.5 * step, size=gy.shape)

    in_disk = (gx * gx + gy * gy) <= 1.0
    px = gx[in_disk] * r_sample
    py = gy[in_disk] * r_sample
    n_rays = len(px)

    if not np.isfinite(object_distance_mm):
        # Parallel bundle at field angle theta in y-z plane, shifted so rays pass through (px, py, z_ep)
        # Direction: (0, sin(theta), cos(theta)) -> positive theta hits positive y on sensor?
        # Wait: object at y_obj < 0 sends rays with dy > 0 -> hits y_img > 0 on sensor!
        # Let field_angle_rad >= 0 correspond to positive image height y_img >= 0:
        # ray direction has dy = +sin(theta), dz = +cos(theta)
        dy = np.sin(field_angle_rad)
        dz = np.cos(field_angle_rad)
        z_start = -5.0
        t_back = (z_start - z_ep) / dz
        ox = px
        oy = py + t_back * dy
        oz = np.full(n_rays, z_start, dtype=np.float64)
        origins = np.stack([ox, oy, oz], axis=-1)
        dirs = np.tile(np.array([0.0, dy, dz]), (n_rays, 1))
    else:
        # Object point in front of entrance pupil at distance D = object_distance_mm
        # Placed along the chief ray line through entrance pupil center (0, 0, z_ep)
        z_obj = -float(object_distance_mm)
        dist_to_ep = z_ep - z_obj
        y_obj = -dist_to_ep * np.tan(field_angle_rad)
        origins = np.tile(np.array([0.0, y_obj, z_obj]), (n_rays, 1))
        targets = np.stack([px, py, np.full(n_rays, z_ep)], axis=-1)
        dirs = targets - origins
        dirs /= np.linalg.norm(dirs, axis=-1, keepdims=True)

    return origins, dirs, (r_sample / r_ep) ** 2


_IRIS_ACORR_GRID = 1024
_IRIS_ACORR_RADIUS = 200


@functools.lru_cache(maxsize=None)
def _iris_autocorr(is_wide_open: bool, blades: int, blade_curvature: float) -> np.ndarray:
    """Normalized 2D autocorrelation of the iris mask (incoherent OTF base)."""
    m = _IRIS_ACORR_GRID
    r = _IRIS_ACORR_RADIUS
    s = 4
    c = (np.arange(m * s) - (m * s) // 2 + 0.5) / s
    x, y = np.meshgrid(c, c)
    pupil = (
        aperture_pass_mask(
            x,
            y,
            radius=r,
            is_wide_open=is_wide_open,
            blades=blades,
            blade_curvature=blade_curvature,
        )
        .reshape(m, s, m, s)
        .mean((1, 3), dtype=np.float64)
    )
    acorr = np.fft.fftshift(np.fft.irfft2(np.abs(np.fft.rfft2(pupil)) ** 2, (m, m)))
    return acorr / acorr[m // 2, m // 2]


@functools.lru_cache(maxsize=256)
def _diffraction_otf(
    n: int,
    lf: float,
    is_wide_open: bool,
    blades: int,
    blade_curvature: float,
) -> np.ndarray:
    """Sample incoherent aperture OTF on an (n, n//2 + 1) rfft frequency grid.

    lf = lambda_mm * f_number / pixel_pitch_mm; cutoff frequency 1/(lambda*F)
    corresponds to a pupil shift of 2 * _IRIS_ACORR_RADIUS.
    """
    fy = np.fft.fftfreq(n)[:, None]
    fx = np.fft.rfftfreq(n)[None]
    scale = 2 * _IRIS_ACORR_RADIUS * lf
    y, x = np.broadcast_arrays(
        _IRIS_ACORR_GRID // 2 + fy * scale,
        _IRIS_ACORR_GRID // 2 + fx * scale,
    )
    return map_coordinates(
        _iris_autocorr(is_wide_open, blades, blade_curvature),
        [y, x],
        order=1,
        cval=0.0,
    )


@functools.lru_cache(maxsize=8)
def _radial_taper(k: int) -> np.ndarray:
    """Round cosine taper near the PSF window edge to avoid square truncation."""
    c = np.linspace(-1.0, 1.0, k)
    r = np.hypot(*np.meshgrid(c, c))
    return 0.5 + 0.5 * np.cos(np.pi * np.clip((r - 0.88) / 0.12, 0.0, 1.0))


def apply_aperture_diffraction(
    mono: np.ndarray,
    lam_mm: float,
    f_number: float,
    pixel_pitch_mm: float,
    is_wide_open: bool,
    blades: int,
    blade_curvature: float,
) -> np.ndarray:
    """Convolve a monochromatic geometric PSF with the incoherent aperture OTF."""
    k = len(mono)
    lf = float(lam_mm * f_number / pixel_pitch_mm)
    n = k + 2 * min(k, max(16, int(np.ceil(6.0 * lf)))) + (k & 1)
    n += n & 1
    a = (n - k) // 2
    padded = np.zeros((n, n), dtype=np.float64)
    padded[a : a + k, a : a + k] = mono
    otf = _diffraction_otf(
        n,
        round(lf, 6),
        bool(is_wide_open),
        int(blades),
        float(blade_curvature),
    )
    blurred = np.fft.irfft2(np.fft.rfft2(padded) * otf, (n, n))[a : a + k, a : a + k]
    return np.maximum(blurred, 0.0) * _radial_taper(k)


def trace_psf(
    lens: LensSystem,
    field_height_norm: float,
    focus_distance_mm: float,
    object_distance_mm: float,
    f_number: float,
    kernel_size: int = 64,
    grid_res: int = 128,
    color_space: str = "display_p3",
    fixed_half_extent_mm: float | None = None,
    sensor_z_override: float | None = None,
    sampling_f_number: float | None = None,
    trace_rays_fn: Callable | None = None,
    splat_add_fn: Callable | None = None,
) -> dict:
    """Compute a polychromatic 2D RGB PSF (H, W, 3) at the specified field height and defocus.

    Parameters
    ----------
    field_height_norm : float
        Normalized image height in [0.0, 1.0], where 1.0 = image_circle_radius_mm (21.633 mm).
    focus_distance_mm : float
        Distance from first surface vertex to the focused subject plane (mm), or np.inf.
    object_distance_mm : float
        Distance from first surface vertex to the point light source (mm), or np.inf.
        < focus_distance_mm => foreground bokeh (前ボケ), > focus_distance_mm => background bokeh (後ボケ).
    f_number : float
        Working aperture f-number (>= lens.max_f_number).
    kernel_size : int
        Output PSF width/height in pixels.
    grid_res : int
        Pupil sampling grid resolution per axis (~0.785 * grid_res^2 rays per wavelength).
    color_space : str
        'display_p3' or 'srgb'.
    fixed_half_extent_mm : float | None
        If provided, histogram spans [-fixed_half_extent_mm, +fixed_half_extent_mm].
        If None, automatically fits tightly around the 99.5% spot extent with margin.
    """
    sensor_z = (
        float(sensor_z_override)
        if sensor_z_override is not None
        else find_best_focus_sensor_z(lens, focus_distance_mm, f_number)
    )

    y_ideal = float(field_height_norm) * lens.image_circle_radius_mm
    field_angle_rad = float(np.arctan(y_ideal / lens.paraxial.efl_mm))

    rng = np.random.default_rng(12345)
    origins, dirs, oversample_area = _launch_pupil_rays(
        lens,
        field_angle_rad=field_angle_rad,
        object_distance_mm=object_distance_mm,
        f_number=f_number if sampling_f_number is None else sampling_f_number,
        grid_res=grid_res,
        jitter=True,
        rng=rng,
    )

    rgb_weights = spectral_weights_rgb(color_space)
    hits_per_wave = []
    weights_per_wave = []
    total_trans = 0.0
    tracer = trace_rays_3d if trace_rays_fn is None else trace_rays_fn
    splat_add = np.add.at if splat_add_fn is None else splat_add_fn

    for w_idx, lam in enumerate(SPECTRAL_WAVELENGTHS_NM):
        res, _ = tracer(
            lens, origins, dirs, float(lam), sensor_z=sensor_z, f_number=f_number
        )
        hits_per_wave.append(res.sensor_xy)
        weights_per_wave.append(rgb_weights[w_idx])
        total_trans += res.transmission * float(np.sum(rgb_weights[w_idx])) / 3.0

    all_hits = np.concatenate([h for h in hits_per_wave if len(h) > 0], axis=0)
    if len(all_hits) == 0:
        return {
            "psf": np.zeros((kernel_size, kernel_size, 3), dtype=np.float32),
            "half_extent_mm": 0.05 if fixed_half_extent_mm is None else fixed_half_extent_mm,
            "centroid_mm": np.array([0.0, y_ideal], dtype=np.float64),
            "relative_flux": 0.0,
            "rms_radius_mm": 0.0,
        }

    # Center PSF at green/reference centroid so longitudinal + lateral chromatic aberration
    # relative to green stays intact in the RGB kernel!
    ref_hits = hits_per_wave[3]  # 555 nm green
    centroid = ref_hits.mean(axis=0) if len(ref_hits) > 0 else all_hits.mean(axis=0)
    # Enforce x=0 symmetry along meridional plane (y-z)
    centroid[0] = 0.0

    rel_all = all_hits - centroid[None, :]
    radii = np.sqrt(rel_all[:, 0] ** 2 + rel_all[:, 1] ** 2)
    rms_radius = float(np.sqrt(np.mean(radii * radii)))

    if fixed_half_extent_mm is None:
        max_r = float(np.percentile(radii, 99.7))
        half_extent = max(max_r * 1.15, 0.015)  # minimum 15 um for crisp in-focus PSF
    else:
        half_extent = float(fixed_half_extent_mm)

    # Bilinear splat into (kernel_size, kernel_size, 3)
    # Axis convention: col = x (sagittal), row = y (meridional, +y = outward radial direction)
    psf = np.zeros((kernel_size, kernel_size, 3), dtype=np.float64)
    scale = (kernel_size - 1) / (2.0 * half_extent)

    # Accumulate geometric + wave-optics diffraction PSF per wavelength.
    # For each wavelength lambda, multiply the geometric PSF spectrum by the
    # incoherent OTF (normalized autocorrelation) of the aperture diaphragm.
    is_wide_open = f_number <= lens.max_f_number * 1.01
    pixel_pitch_mm = (2.0 * half_extent) / max(kernel_size - 1, 1)

    for w_idx, (hits, w_rgb) in enumerate(zip(hits_per_wave, weights_per_wave)):
        if len(hits) == 0:
            continue
        dx = hits[:, 0] - centroid[0]
        dy = hits[:, 1] - centroid[1]
        u = (dx + half_extent) * scale
        v = (dy + half_extent) * scale
        in_bounds = (u >= 0.0) & (u < kernel_size - 1.0) & (v >= 0.0) & (v < kernel_size - 1.0)
        u = u[in_bounds]
        v = v[in_bounds]
        if len(u) == 0:
            continue

        x0 = np.floor(u).astype(np.int32)
        y0 = np.floor(v).astype(np.int32)
        fx = u - x0
        fy = v - y0

        w00 = (1.0 - fx) * (1.0 - fy)
        w10 = fx * (1.0 - fy)
        w01 = (1.0 - fx) * fy
        w11 = fx * fy

        mono = np.zeros((kernel_size, kernel_size), dtype=np.float64)
        splat_add(mono, (y0, x0), w00)
        splat_add(mono, (y0, x0 + 1), w10)
        splat_add(mono, (y0 + 1, x0), w01)
        splat_add(mono, (y0 + 1, x0 + 1), w11)

        mono = apply_aperture_diffraction(
            mono,
            float(SPECTRAL_WAVELENGTHS_NM[w_idx]) * 1e-6,
            f_number,
            pixel_pitch_mm,
            is_wide_open,
            lens.aperture_blades,
            lens.aperture_blade_curvature,
        )

        psf += mono[:, :, None] * w_rgb[None, None, :]

    # Normalize PSF so average energy across RGB sums to 1.0 (preserving relative color balance)
    # Wait: normalize each channel by total flux or luminance?
    # For a white point source passing through clear glass, normalizing by luminance mean preserves
    # true chromatic aberration while keeping neutral integrated color on an infinite flat field.
    ch_sum = psf.sum(axis=(0, 1))
    mean_sum = float(np.mean(ch_sum))
    if mean_sum > 0.0:
        # Normalize each channel independently so flat white areas never get color tinted
        # while localized edges/point sources exhibit true chromatic aberration fringes!
        for c in range(3):
            if ch_sum[c] > 0.0:
                psf[:, :, c] /= ch_sum[c]

    # Approximate relative flux (effective entrance pupil area * cos(theta) projected)
    rel_flux = total_trans * oversample_area * float(np.cos(field_angle_rad))

    return {
        "psf": psf.astype(np.float32),
        "half_extent_mm": half_extent,
        "centroid_mm": centroid,
        "relative_flux": rel_flux,
        "rms_radius_mm": rms_radius,
    }


def compute_distortion_and_vignetting(
    lens: LensSystem,
    f_number: float | None = None,
    image_heights_mm: list[float] | None = None,
    grid_res: int = 81,
    sampling_f_number: float | None = None,
    trace_rays_fn: Callable | None = None,
) -> dict:
    """Compute distortion (%) and relative illumination (%) across image heights at infinity."""
    lam = reference_wavelength_nm(lens.reference_line)
    f_num = lens.max_f_number if f_number is None else float(f_number)
    sensor_z = find_best_focus_sensor_z(lens, np.inf, f_num)
    if image_heights_mm is None:
        image_heights_mm = [0.0, 3.0, 6.0, 9.0, 12.0, 15.0, 18.0, 21.0, 21.6]

    rng = np.random.default_rng(7)
    tracer = trace_rays_3d if trace_rays_fn is None else trace_rays_fn
    flux0 = None
    results = []
    for y_ideal in image_heights_mm:
        theta = float(np.arctan(y_ideal / lens.paraxial.efl_mm))
        origins, dirs, oversample = _launch_pupil_rays(
            lens, theta, np.inf, f_num if sampling_f_number is None else sampling_f_number,
            grid_res=grid_res, jitter=False, rng=rng,
        )
        res, _ = tracer(lens, origins, dirs, lam, sensor_z=sensor_z, f_number=f_num)
        if len(res.sensor_xy) == 0:
            results.append({"y_ideal": y_ideal, "y_actual": np.nan, "distortion_pct": np.nan, "rel_illum_pct": 0.0})
            continue
        # Flux through entrance pupil is proportional to survival * oversample * cos(theta)
        # Plus cos(theta_img) obliquity factor at sensor (already partly in exit pupil projection;
        # standard physical relative illumination uses cos(theta_obj) * projected solid angle)
        cos_img = float(np.mean(res.sensor_dirs[:, 2]))
        flux = res.transmission * oversample * np.cos(theta) * (cos_img ** 3)
        if flux0 is None:
            flux0 = flux
        y_actual = float(res.chief_xy[1])
        dist_pct = 0.0 if y_ideal == 0.0 else 100.0 * (y_actual - y_ideal) / y_ideal
        results.append(
            {
                "y_ideal": float(y_ideal),
                "y_actual": y_actual,
                "distortion_pct": float(dist_pct),
                "rel_illum_pct": float(100.0 * flux / flux0) if flux0 > 0 else 0.0,
            }
        )
    return {"f_number": f_num, "sensor_z_mm": sensor_z, "samples": results}
