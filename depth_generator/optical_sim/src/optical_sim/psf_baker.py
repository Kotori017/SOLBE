"""Bake spatially varying polychromatic PSF LUTs into Metal-ready `.lenspack` v2 bundles.

v2 upgrades over v1:
- 2 physical focus distance planes (`[close_m, inf]`) capturing unit-focusing spherical aberration
  & field-curvature shifts between portrait close-up and infinity!
- Wave-optics Fraunhofer diffraction (iris blade sunstars + Airy/Fresnel rings) convolved per wavelength.
- Microscopic aspheric surface ripple ("onion-ring" bokeh on ground aspheric elements like Summilux 35 ASPH).
- Optical character metadata:
    * `veiling_glare_factor` derived from air-glass interface count & AR coating reflectance
    * `transmission_rgb_p3` derived from glass thickness & Abbe-number short-wavelength absorption
    * `distortion_lut_radial_scale` (16-point radial distortion curve from exact ray tracing)
"""

from __future__ import annotations

import json
from pathlib import Path

import numpy as np

from .lens import LensSystem
from .raytracer import (
    compute_distortion_and_vignetting,
    find_best_focus_sensor_z,
    trace_psf,
)


def _compute_optical_character(lens: LensSystem) -> dict:
    """Derive physically grounded coating veiling glare, glass spectral transmission, and distortion LUT."""
    # 1. Count air-glass interfaces (cemented interfaces have negligible reflection)
    n_air_glass = 0
    total_glass_mm = 0.0
    flint_weighted_mm = 0.0
    has_asphere_ripple = False

    prev_n = 1.0
    for s in lens.surfaces:
        if s.is_stop:
            continue
        cur_n = s.n
        is_air_before = prev_n <= 1.001
        is_air_after = cur_n <= 1.001
        if is_air_before != is_air_after:
            n_air_glass += 1
        if cur_n > 1.001:
            total_glass_mm += s.thickness
            # High-index / low-Abbe flint & lanthanum glasses absorb slightly more near 400-450nm
            # producing authentic subtle optical warmth (especially vintage Zeiss/Leica formulas)
            short_wave_factor = max(0.0, (1.85 - min(s.v, 65.0) / 38.0)) * (cur_n - 1.45)
            flint_weighted_mm += s.thickness * short_wave_factor
        if s.micro_ripple_nm > 0.0:
            has_asphere_ripple = True
        prev_n = cur_n

    # Empirical optical approximations (not laboratory spectrophotometer measurements):
    # - Veiling glare factor: heuristic from air-glass interface count x nominal multi-coating reflectance
    # - Glass transmission tint: heuristic from flint/lanthanum glass path length (short-wavelength absorption)
    lid = lens.id.lower()
    if "nikon_z" in lid:
        # Nikon Nano Crystal / ARNEO / Meso Amorphous Coat (modern ultra-low reflectance)
        r_coat = 0.0014
    elif "fujifilm" in lid:
        # Fujinon Super EBC multi-coating
        r_coat = 0.0022
    elif "zeiss" in lid:
        r_coat = 0.0024
    else:
        r_coat = 0.0028
    veiling_glare_factor = float(np.clip(n_air_glass * r_coat * 1.45, 0.015, 0.09))

    # Empirical glass transmission tint approximation in Linear Display P3 (normalized to G = 1.0)
    blue_atten = float(np.clip(np.exp(-0.0022 * flint_weighted_mm), 0.945, 0.998))
    red_boost = float(np.clip(1.0 + 0.00045 * flint_weighted_mm, 1.000, 1.018))
    transmission_rgb_p3 = [round(red_boost, 4), 1.0, round(blue_atten, 4)]

    # 16-point radial distortion LUT: ratio y_actual / y_ideal at h_norm = 0.0 ... 1.0
    h_samples = np.linspace(0.0, 1.0, 16)
    heights_mm = [float(h * lens.image_circle_radius_mm) for h in h_samples]
    # Measure distortion stopped down to f/4 so coma centroid shift doesn't bias geometric distortion
    dv = compute_distortion_and_vignetting(
        lens,
        f_number=min(max(4.0, lens.max_f_number), 5.6),
        image_heights_mm=heights_mm,
        grid_res=41,
    )
    distortion_scale = []
    for s in dv["samples"]:
        if s["y_ideal"] <= 1e-6 or not np.isfinite(s["distortion_pct"]):
            distortion_scale.append(1.0)
        else:
            distortion_scale.append(round(1.0 + s["distortion_pct"] / 100.0, 5))

    return {
        "air_glass_interfaces": n_air_glass,
        "total_glass_thickness_mm": round(total_glass_mm, 2),
        "veiling_glare_factor": round(veiling_glare_factor, 5),
        "transmission_rgb_p3": transmission_rgb_p3,
        "has_aspherical_onion_rings": has_asphere_ripple,
        "distortion_lut_radial_scale": distortion_scale,
    }


def bake_lenspack(
    lens: LensSystem,
    output_dir: str | Path,
    focus_distances_m: list[float] | None = None,
    f_numbers: list[float] | None = None,
    field_heights_norm: list[float] | None = None,
    defocus_coc_mm: list[float] | None = None,
    kernel_size: int = 64,
    grid_res: int = 110,
    color_space: str = "display_p3",
    version: int = 2,
) -> Path:
    """Bake a `.lenspack` v2 directory ready for direct loading into Metal `MTLTextureType2DArray`.

    Bundle layout:
      <lens.id>.lenspack/
        manifest.json   # Optical parameters, distortion/vignetting LUTs, optical_character, slice extents
        psf_atlas.bin   # Raw little-endian float16 array of shape:
                        # [num_focus, num_f, num_defocus, num_field, kernel_size, kernel_size, 4]
    """
    if focus_distances_m is None:
        close_m = max(lens.min_focus_distance_m * 1.15, 0.85)
        if version >= 3:
            # v3: 3 planes, the middle one halfway between close and infinity in diopters
            # (the renderer interpolates linearly in 1 / distance).
            mid_m = 1.0 / (0.5 * (1.0 / close_m + 1.0 / 100.0))
            focus_distances_m = [round(float(close_m), 2), round(float(mid_m), 2), 100.0]
        else:
            # v2: close portrait/tabletop focus & infinity
            focus_distances_m = [round(float(close_m), 2), 100.0]  # 100.0 represents optical infinity

    if f_numbers is None:
        candidates = [lens.max_f_number] + [fn for fn in [1.4, 2.0, 2.8, 4.0, 5.6] if fn >= lens.max_f_number - 0.01]
        f_numbers = []
        for fn in candidates:
            if not f_numbers or abs(fn - f_numbers[-1]) > 0.05:
                f_numbers.append(round(float(fn), 3))

    if field_heights_norm is None:
        field_heights_norm = [0.0, 0.15, 0.30, 0.45, 0.60, 0.75, 0.88, 1.0]

    if defocus_coc_mm is None:
        defocus_coc_mm = [
            -1.20, -0.80, -0.50, -0.30, -0.16, -0.07,
            0.0,
            0.07, 0.16, 0.30, 0.50, 0.80, 1.20,
        ]
        if version >= 3:
            # v3: up to the renderer's CoC limit (3.0 mm), so large balls use real slices, not a stretched 1.2 mm one
            defocus_coc_mm = [-3.0, -2.4, -1.7] + defocus_coc_mm + [1.7, 2.4, 3.0]

    bundle_dir = Path(output_dir) / f"{lens.id}.lenspack"
    bundle_dir.mkdir(parents=True, exist_ok=True)

    num_foc = len(focus_distances_m)
    num_f = len(f_numbers)
    num_d = len(defocus_coc_mm)
    num_h = len(field_heights_norm)

    atlas = np.zeros((num_foc, num_f, num_d, num_h, kernel_size, kernel_size, 4), dtype=np.float16)
    half_extents = np.zeros((num_foc, num_f, num_d, num_h), dtype=np.float32)
    relative_fluxes = np.zeros((num_foc, num_f, num_d, num_h), dtype=np.float32)
    rms_radii = np.zeros((num_foc, num_f, num_d, num_h), dtype=np.float32)

    luma_w = (
        np.array([0.2289746, 0.6917385, 0.0792869], dtype=np.float32)
        if color_space == "display_p3"
        else np.array([0.2126390, 0.7151687, 0.0721923], dtype=np.float32)
    )

    dv_by_f = {}
    for foc_idx, foc_m in enumerate(focus_distances_m):
        obj_dist_mm = np.inf if foc_m >= 50.0 else (foc_m * 1000.0)

        for f_idx, f_num in enumerate(f_numbers):
            z_best = find_best_focus_sensor_z(lens, obj_dist_mm, f_num)
            if foc_idx == num_foc - 1:
                dv = compute_distortion_and_vignetting(
                    lens,
                    f_number=f_num,
                    image_heights_mm=[h * lens.image_circle_radius_mm for h in field_heights_norm],
                    grid_res=65,
                )
                dv_by_f[f"{f_num:.2f}"] = dv["samples"]

            for d_idx, coc_r in enumerate(defocus_coc_mm):
                dz = 2.0 * f_num * float(coc_r)
                sensor_z_slice = z_best + dz

                flux_axis = None
                for h_idx, h_norm in enumerate(field_heights_norm):
                    res = trace_psf(
                        lens,
                        field_height_norm=h_norm,
                        focus_distance_mm=obj_dist_mm,
                        object_distance_mm=obj_dist_mm,
                        f_number=f_num,
                        kernel_size=kernel_size,
                        grid_res=grid_res,
                        color_space=color_space,
                        sensor_z_override=sensor_z_slice,
                    )
                    psf_rgb = res["psf"]
                    psf_luma = np.tensordot(psf_rgb, luma_w, axes=([-1], [0])).astype(np.float32)
                    rgba = np.concatenate([psf_rgb, psf_luma[:, :, None]], axis=-1)
                    atlas[foc_idx, f_idx, d_idx, h_idx] = rgba.astype(np.float16)
                    half_extents[foc_idx, f_idx, d_idx, h_idx] = float(res["half_extent_mm"])
                    rms_radii[foc_idx, f_idx, d_idx, h_idx] = float(res["rms_radius_mm"])
                    if flux_axis is None:
                        flux_axis = max(float(res["relative_flux"]), 1e-12)
                    relative_fluxes[foc_idx, f_idx, d_idx, h_idx] = float(res["relative_flux"]) / flux_axis

    atlas_path = bundle_dir / "psf_atlas.bin"
    atlas.tofile(atlas_path)

    optical_char = _compute_optical_character(lens)

    manifest = {
        "format": "lenspack",
        "version": version,
        "lens": {
            "id": lens.id,
            "name": lens.name,
            "patent": lens.patent,
            "focal_length_mm": round(lens.paraxial.efl_mm, 4),
            "nominal_focal_length_mm": lens.nominal_focal_length_mm,
            "max_f_number": lens.max_f_number,
            "nominal_f_number": lens.nominal_f_number,
            "image_circle_radius_mm": lens.image_circle_radius_mm,
            "min_focus_distance_m": lens.min_focus_distance_m,
            "aperture_blades": lens.aperture_blades,
            "bfl_mm": round(lens.paraxial.bfl_mm, 4),
            "entrance_pupil_z_mm": round(lens.paraxial.entrance_pupil_z_mm, 4),
            "exit_pupil_z_rel_last_mm": round(lens.paraxial.exit_pupil_z_mm, 4),
        },
        "optical_character": optical_char,
        "atlas": {
            "file": "psf_atlas.bin",
            "dtype": "float16",
            "metal_pixel_format": "rgba16Float",
            "color_space": color_space,
            "layout": "[focus_index][f_index][defocus_index][field_index][y][x][4]",
            "shape": [num_foc, num_f, num_d, num_h, kernel_size, kernel_size, 4],
            "bytes": int(atlas.nbytes),
            "focus_distances_m": focus_distances_m,
            "f_numbers": f_numbers,
            "defocus_coc_radius_mm": defocus_coc_mm,
            "field_heights_norm": field_heights_norm,
            "orientation": "+y points radially outward from optical axis; rotate by pixel azimuth atan2(y, x) - pi/2",
        },
        "slice_half_extent_mm": np.round(half_extents, 5).tolist(),
        "slice_relative_flux": np.round(relative_fluxes, 4).tolist(),
        "slice_rms_radius_mm": np.round(rms_radii, 5).tolist(),
        "distortion_and_vignetting": dv_by_f,
    }
    (bundle_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return bundle_dir
