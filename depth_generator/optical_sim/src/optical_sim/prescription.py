"""Read a user prescription and preflight the same lens used by the baker."""

from dataclasses import replace
import json
import math
from pathlib import Path
import re
from typing import get_args

import numpy as np

from .hc_prescriptions import (
    HC_LENS_KEYS, HC_PRESCRIPTIONS, HCPrescription, build_hc_lens,
    hc_focus_distances_m, hc_equiv_infinity_efl_mm,
)
from .lens import LensSystem
from .raytracer import _launch_pupil_rays, trace_rays_3d
from .surfaces import SurfaceType


def number(value, label, minimum=-math.inf):
    if type(value) not in (int, float) or not math.isfinite(value) or value < minimum:
        raise ValueError(f"{label}: expected a finite number >= {minimum}, got {value!r}")
    return float(value)


def _estimate(lenses, missing):
    # Envelope of transmitted rays, with a small allowance for finite pupil sampling.
    radii = np.zeros(len(lenses[0][0].surfaces))
    for lens, distance in lenses:
        for h in np.linspace(0, 1, 9):
            angle = np.arctan(h * lens.image_circle_radius_mm / lens.paraxial.efl_mm)
            origins, dirs, _ = _launch_pupil_rays(lens, angle, distance, lens.max_f_number, 49, jitter=False)
            result, paths = trace_rays_3d(lens, origins, dirs, 587.56,
                                          lens.paraxial_sensor_z_for_object(distance),
                                          lens.max_f_number, record_paths=True)
            if not result.valid_mask.any():
                raise ValueError(f"No transmitted rays at field {h:g}, distance {distance:g} mm; check image circle and apertures")
            xy = paths[1:-1, result.valid_mask, :2]
            radii = np.maximum(radii, np.linalg.norm(xy, axis=2).max(axis=1))
    for i in missing:
        print(f"surface {i+1}: estimated semi_diameter = {1.05*radii[i]:.5f} mm")
    if missing:
        print("Estimated semi-diameters do not clip off-axis light: vignetting is weaker than in a real lens")
    return radii * 1.05


def load_prescription(path):
    data = json.loads(Path(path).read_text(encoding="utf-8-sig"))
    key = data["id"]
    reserved = {*HC_LENS_KEYS, *(HC_PRESCRIPTIONS[k].lens_id for k in HC_LENS_KEYS)}
    if (not isinstance(key, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}", key)
            or key.lower() in reserved or re.fullmatch(r"con|prn|aux|nul|com[1-9]|lpt[1-9]", key, re.I)):
        raise ValueError("id: use a unique, non-reserved ASCII filename (letters, digits, _ and -, up to 96 characters)")
    data.setdefault("name", key)
    for field, limit in (("brand", 18), ("format", 12)):
        if field not in data:
            continue
        value = data[field]
        if (not isinstance(value, str) or not 1 <= len(value.strip()) <= limit
                or re.search(r"[\x00-\x1f\x7f-\x9f]", value)):
            raise ValueError(f"{field} must be 1 to {limit} characters after trimming, without control characters")
        data[field] = value.strip()
    if "accent_color" in data and (not isinstance(data["accent_color"], str)
                                   or not re.fullmatch(r"#[0-9A-Fa-f]{6}", data["accent_color"])):
        raise ValueError("accent_color must be a #RRGGBB string")
    data.setdefault("patent", "")
    data.setdefault("reference_line", "d")
    if not isinstance(data["name"], str) or not data["name"].strip() or not isinstance(data["patent"], str):
        raise ValueError("name must be nonempty and patent must be text")
    if data["reference_line"] not in ("d", "e"):
        raise ValueError("reference_line must be d or e")
    for field in ("focal_length_mm", "max_f_number"):
        number(data[field], field, 0.001)
    for field in ("image_circle_radius_mm", "min_focus_distance_m", "nominal_f_number"):
        if field in data:
            number(data[field], field, 0.001)
    blades = data.get("aperture_blades", 9)
    if type(blades) is not int or not 3 <= blades <= 128:
        raise ValueError("aperture_blades must be an integer from 3 to 128")
    if number(data.get("aperture_blade_curvature", .25), "aperture_blade_curvature", 0) > 1:
        raise ValueError("aperture_blade_curvature must be <= 1")
    rows = data["surfaces"]
    missing = []
    for i, row in enumerate(rows):
        label = f"surfaces[{i}]"
        row.setdefault("id", i+1)
        if row["id"] != i+1 or row["type"] not in get_args(SurfaceType):
            raise ValueError(f"{label}: expected id {i+1} and type in {get_args(SurfaceType)}")
        if "semi_diameter" not in row:
            missing.append(i)
            row["semi_diameter"] = 1e6
        for field, lower in (("radius", -math.inf), ("thickness", 0), ("n", 1), ("v", 0), ("semi_diameter", 1e-9)):
            number(row.get(field), f"{label}.{field}", lower)
        if row["n"] > 1 and row["v"] == 0:
            raise ValueError(f"{label}: glass requires a positive Abbe number v")
        if row["n"] > 4 or (row["n"] > 1 and row["v"] < 10):
            raise ValueError(f"{label}: check n and v; got n={row['n']:g}, v={row['v']:g}")
        if row["type"] == "stop" and (row["radius"] or row["n"] != 1):
            raise ValueError(f"{label}: stop requires radius=0 and n=1")
        for field in ("conic", "micro_ripple_nm", "micro_ripple_period_mm"):
            if field in row:
                number(row[field], f"{label}.{field}", 1e-9 if field.endswith("period_mm") else -math.inf)
        for field in ("asphere_k", "asphere_a"):
            for v in row.get(field, []):
                number(v, f"{label}.{field}")
        if row["type"] == "leica_chord_asphere" and not row.get("asphere_k"):
            raise ValueError(f"{label}: missing asphere_k")
    if sum(r["type"] == "stop" for r in rows) != 1:
        raise ValueError("surfaces must contain exactly one stop")
    gaps = {}
    for sid, values in data.get("focus_gaps", {}).items():
        i = int(sid)-1
        if not 0 <= i < len(rows) or rows[i]["n"] != 1 or len(values) < 2:
            raise ValueError(f"focus_gaps[{sid}]: use an air gap and at least two samples")
        gaps[i] = tuple(number(v, f"focus_gaps[{sid}]", 0) for v in values)
        if gaps[i][0] != rows[i]["thickness"] or len(gaps[i]) != len(next(iter(gaps.values()))):
            raise ValueError(f"focus_gaps[{sid}]: start at thickness and use equal sample counts")
    # Defocus blur grows with the entrance pupil, so scale the HC 80 axis by pupil diameter f/N.
    base = HC_PRESCRIPTIONS["hc80"]
    pupil = data["focal_length_mm"] / data["max_f_number"] / (base.real_focal_length_mm / base.real_max_f_number)
    axis = tuple(number(x, "coc_positive_axis_mm", 1e-8) for x in
                 data.get("coc_positive_axis_mm", [float(f"{x*pupil:.4g}") for x in base.coc_positive_axis_mm]))
    if not axis or any(a >= b for a, b in zip(axis, axis[1:])):
        raise ValueError("coc_positive_axis_mm must be nonempty and strictly increasing")
    if 3 * 2 * (2*len(axis)+1) * 8 > 2048:
        raise ValueError("coc_positive_axis_mm exceeds the 2048-slice active Metal atlas")
    lens = LensSystem.from_dict(data)
    near = number(data.get("near_vertex_limit_m", lens.min_focus_distance_m), "near_vertex_limit_m", .001)
    if not near <= lens.min_focus_distance_m < 86:
        raise ValueError("require near_vertex_limit_m <= min_focus_distance_m < 86 for the 100 m focus grid")
    rx = HCPrescription(key, key, lens.name, lens.patent, lens.nominal_focal_length_mm,
                        lens.max_f_number, lens.image_circle_radius_mm, lens.min_focus_distance_m,
                        near, lens.stop_index, blades, lens.aperture_blade_curvature,
                        tuple((s.radius, s.thickness, s.n, s.v) for s in lens.surfaces),
                        tuple(s.semi_diameter for s in lens.surfaces), gaps, axis,
                        tuple(lens.surfaces), lens.reference_line,
                        brand=data.get("brand"), accent_color=data.get("accent_color"), format=data.get("format"))
    from .hc_baker import _cached_best_focus_sensor_z

    HC_PRESCRIPTIONS[key] = rx
    for fn in (build_hc_lens, hc_equiv_infinity_efl_mm, _cached_best_focus_sensor_z):
        fn.cache_clear()
    lenses = []
    for distance in [1e7, near*1000, *(m*1000 for m in hc_focus_distances_m(key))]:
        try:
            state = build_hc_lens(key, distance)
        except ValueError as exc:
            raise ValueError(f"focus_gaps cannot focus at {distance/1000:g} m: {exc}") from exc
        p = state.paraxial
        if not all(math.isfinite(x) and x > 0 for x in (p.efl_mm, p.bfl_mm,
                state.paraxial_sensor_z_for_object(distance)-state.surfaces[-1].z_vertex)):
            raise ValueError(f"invalid EFL or back focus at {distance/1000:g} m; check radius signs and thickness")
        lenses.append((state, distance))
    p = lenses[0][0].paraxial
    if not 0.1 <= rx.real_max_f_number*rx.scale <= 1000:
        raise ValueError("equivalent max_f_number must be between 0.1 and 1000")
    if near*1000 <= p.efl_mm*rx.scale or abs(p.efl_mm / rx.real_focal_length_mm - 1) > .2:
        raise ValueError(f"EFL {p.efl_mm:g} mm inconsistent with focal_length_mm or near_vertex_limit_m")
    estimates = _estimate(lenses, missing)
    if missing:
        rx = replace(rx, semi_diameters_mm=tuple(float(estimates[i]) if i in missing else v
                                                 for i, v in enumerate(rx.semi_diameters_mm)))
        HC_PRESCRIPTIONS[key] = rx
        build_hc_lens.cache_clear()
    print(f"EFL {p.efl_mm:.4f} mm, BFL {p.bfl_mm:.4f} mm, F{rx.real_max_f_number:g}, "
          f"image circle radius {rx.image_circle_radius_mm:g} mm, equivalent "
          f"{p.efl_mm*rx.scale:.3f} mm F{rx.real_max_f_number*rx.scale:.3f}, "
          f"focus checked {near:g} m .. infinity, atlas {hc_focus_distances_m(key)} m")
    return rx
