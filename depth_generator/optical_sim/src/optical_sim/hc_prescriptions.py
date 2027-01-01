"""Hasselblad HC 3-lens optical prescriptions (HC 50 II, HC 80, HC 150) and OHARA Sellmeier dispersion.

Sources
-------
- HC 3.5/50 II : US 2012/0063011 Example 1 (f=50.688 mm, F3.5; datasheet min focus 0.6 m)
- HC 2.8/80    : US 2001/0050819 Example 3 (scaled to datasheet f=82.3 mm, F2.8; min focus 0.7 m)
- HC 3.2/150   : US 2002/0075570 Example 1 (e-line converted to d-line, f=150 mm, F3.2; min focus 1.3 m)
- Iris blades  : 8 straight blades (Victor 2/2008 p.33 bokeh photo; craphto.com post-813 iris photo);
                 wide-open aperture is circular.
- Semi-diameters: Fitted to Hasselblad official datasheet relative illumination curves at infinity.
- Glass dispersion: OHARA Sellmeier formula-2 coefficients from refractiveindex.info (CC0);
                    the two HC 150 elements without a close OHARA match fall back to the
                    normal-line Cauchy model in `optical_sim.dispersion`.
"""

from __future__ import annotations

from dataclasses import dataclass, field, replace
import functools

import numpy as np
from scipy.optimize import brentq

from .dispersion import glass_refractive_index
from .lens import LensSystem
from .surfaces import Surface

# Medium-format (34.85 mm image circle radius) -> 35 mm full-frame (21.633 mm) conversion scale.
HC_REAL_IMAGE_CIRCLE_RADIUS_MM = 34.85
FF_IMAGE_CIRCLE_RADIUS_MM = 21.633
FF_EQUIV_SCALE = FF_IMAGE_CIRCLE_RADIUS_MM / HC_REAL_IMAGE_CIRCLE_RADIUS_MM

HC_LENS_KEYS: tuple[str, ...] = ("hc50ii", "hc80", "hc150")

# Equivalent F-stops below wide open.
HC_EQUIV_F_STOPS: tuple[float, ...] = (2.0, 2.8, 4.0, 5.6)

# OHARA catalog Sellmeier formula-2 coefficients [c0, B1, C1, B2, C2, B3, C3]
# (refractiveindex.info, CC0) for the glasses matched by the HC 3-lens prescriptions.
OHARA_SELLMEIER_COEFFS: dict[str, tuple[float, ...]] = {
    "S-BAH27": (0.0, 1.68939052, 0.0103598193, 0.133081013, 0.0533982239, 1.41165515, 126.515503),
    "S-BSL7": (0.0, 1.1515019, 0.010598413, 0.118583612, -0.011822519, 1.26301359, 129.617662),
    "S-BSM16": (0.0, 1.14490383, 0.0137034916, 0.439563911, -0.00186514205, 1.27688079, 119.535585),
    "S-FPL51": (0.0, 1.17010505, 0.00616203924, 0.0475710783, 0.0263372876, 0.763832445, 141.882642),
    "S-FSL5": (0.0, 1.17447043, 0.00841855181, 0.0140056154, -0.0581790767, 1.19272435, 129.599726),
    "S-LAH51": (0.0, 1.82586991, 0.00935297152, 0.283023349, 0.0373803057, 1.35964319, 100.655798),
    "S-LAH55": (0.0, 1.95615766, 0.00979338965, 0.319216215, 0.0376836296, 1.39173189, 94.8775271),
    "S-LAH58": (0.0, 1.78764964, 0.00847378536, 0.6526356, 0.0313126408, 1.79914564, 132.788001),
    "S-LAH60V": (0.0, 2.05081962, 0.0116035991, 0.208475257, 0.0526489359, 1.31486394, 99.38065),
    "S-LAH66": (0.0, 1.39280586, 0.00608475118, 0.679577094, 0.0233925351, 1.38702069, 95.8354094),
    "S-LAM60": (0.0, 1.60673056, 0.0077504614, 0.36641564, 0.0289967611, 1.31761804, 93.0720709),
    "S-NBH55": (0.0, 1.83145156, 0.0122443139, 0.287818024, 0.057387731, 2.152083, 186.099124),
    "S-NBH8": (0.0, 1.61344136, 0.0106386752, 0.257295888, 0.0487071624, 1.98364455, 159.784404),
    "S-NPH53": (0.0, 1.85484904, 0.0134621486, 0.396194484, 0.0631945361, 2.43512461, 170.864886),
    "S-TIH10": (0.0, 1.61549392, 0.0119830897, 0.262433239, 0.059651024, 2.09426189, 181.657554),
    "S-TIM28": (0.0, 1.5427081, 0.0113925005, 0.217113891, 0.0579224572, 1.81904459, 167.697189),
    "S-TIM5": (0.0, 1.38531342, 0.0104074567, 0.122372945, 0.0557440088, 1.40508326, 144.878733),
}


def _sellmeier_n(coeffs: tuple[float, ...], wavelength_nm: float) -> float:
    q = (wavelength_nm / 1000.0) ** 2
    return float(
        (
            1.0
            + coeffs[0]
            + sum(coeffs[i] * q / (q - coeffs[i + 1]) for i in range(1, len(coeffs) - 1, 2))
        )
        ** 0.5
    )


_OHARA_ND_VD: dict[str, tuple[float, float]] = {
    name: (
        _sellmeier_n(c, 587.5618),
        (_sellmeier_n(c, 587.5618) - 1.0) / (_sellmeier_n(c, 486.1327) - _sellmeier_n(c, 656.2725)),
    )
    for name, c in OHARA_SELLMEIER_COEFFS.items()
}


@functools.lru_cache(maxsize=None)
def match_ohara_glass(n_d: float, v_d: float) -> str | None:
    """Match a patent (n_d, v_d) pair to the closest OHARA catalog glass within tolerance."""
    if v_d <= 0.0 or n_d < 1.01:
        return None
    best = min(
        _OHARA_ND_VD,
        key=lambda g: abs(_OHARA_ND_VD[g][0] - n_d) / 0.0005 + abs(_OHARA_ND_VD[g][1] - v_d) / 0.25,
    )
    if abs(_OHARA_ND_VD[best][0] - n_d) < 0.0012 and abs(_OHARA_ND_VD[best][1] - v_d) < 0.4:
        return best
    return None


def hc_glass_refractive_index(
    wavelength_nm: float,
    n_ref: float,
    v_ref: float,
    reference_line: str = "d",
) -> float:
    """Evaluate refractive index using OHARA Sellmeier dispersion when matched, else Cauchy3."""
    glass = match_ohara_glass(float(n_ref), float(v_ref)) if reference_line == "d" else None
    if glass is not None:
        return float(n_ref) + _sellmeier_n(OHARA_SELLMEIER_COEFFS[glass], float(wavelength_nm)) - _OHARA_ND_VD[glass][0]
    return float(glass_refractive_index(wavelength_nm, n_ref, v_ref, reference_line))


@dataclass(frozen=True)
class HCPrescription:
    """Immutable optical prescription and baking schedule for one Hasselblad HC lens."""

    key: str
    lens_id: str
    name: str
    patent: str
    real_focal_length_mm: float
    real_max_f_number: float
    image_circle_radius_mm: float
    min_focus_distance_m: float
    near_vertex_limit_m: float
    stop_index: int
    aperture_blades: int
    aperture_blade_curvature: float
    # Each surface tuple: (radius_mm, thickness_mm, n_d, v_d)
    surfaces: tuple[tuple[float, float, float, float], ...]
    # Fitted mechanical semi-diameters (mm), matching `surfaces` order
    semi_diameters_mm: tuple[float, ...]
    # Variable air gaps indexed by surface index -> thickness samples across focus state s in [0, N-1]
    focus_gaps: dict[int, tuple[float, ...]]
    # Positive half of equivalent CoC radius grid (mm); full axis is symmetric with 0 in center (19 slices)
    coc_positive_axis_mm: tuple[float, ...]
    templates: tuple[Surface, ...] = ()
    reference_line: str = "d"
    # row_fingerprint hashes repr(rx). Card styling does not affect the PSF.
    brand: str | None = field(default=None, repr=False)
    accent_color: str | None = field(default=None, repr=False)
    format: str | None = field(default=None, repr=False)

    @property
    def scale(self) -> float:
        return FF_IMAGE_CIRCLE_RADIUS_MM / self.image_circle_radius_mm


def _parse_surfaces(spec: str, scale: float = 1.0) -> list[tuple[float, float, float, float]]:
    rows: list[tuple[float, float, float, float]] = []
    for line in spec.split(";"):
        vals = [float(x) for x in line.split()]
        rows.append(
            (
                vals[0] * scale,
                vals[1] * scale,
                vals[2] if len(vals) > 2 else 1.0,
                vals[3] if len(vals) > 3 else 0.0,
            )
        )
    return rows


def _ne_to_nd(rows: list[tuple[float, float, float, float]]) -> list[tuple[float, float, float, float]]:
    return [
        (r, t, 1.0 + (n - 1.0) / (1.0 + 0.235 / v) if v else n, v)
        for r, t, n, v in rows
    ]


# HC 50 II: US 2012/0063011 Example 1 (f=50.688 mm, F3.5)
_HC50II_SURFACES = tuple(
    _parse_surfaces(
        "44.666 9.2 1.83481 42.7;"
        "26.888 6.47;"
        "85.626 6.5 1.84666 23.9;"
        "26.887 8.32;"
        "97.855 9.89 1.883 40.8;"
        "-45.984 10.02 1.48749 70.2;"
        "33.114 9.55 1.83481 42.7;"
        "73.76 1.85;"
        "-47.229 4.89 1.62041 60.3;"
        "-28.844 6.75;"
        "0 7.64;"
        "33.067 3.04 1.84666 23.9;"
        "47.032 7.21;"
        "-175.66 1.3 1.8 29.8;"
        "29.231 12.75 1.497 81.5;"
        "-19.077 1.63 1.70154 41.2;"
        "-43.882 .2;"
        "-144.9 4.35 1.83481 42.7;"
        "-46.43 61.835"
    )
)

_HC50II_SEMIS = (
    26.852108673043148,
    19.586243973278528,
    19.586243973278528,
    15.95331162339622,
    15.795358042966555,
    15.795358042966555,
    11.846518532224918,
    11.37265779093592,
    10.582889888787593,
    10.582889888787593,
    10.204915728303186,
    10.00336788529873,
    9.598100559601257,
    12.384645883356463,
    13.932726618776021,
    13.932726618776021,
    16.25484772190536,
    18.11254460440883,
    18.11254460440883,
)

# HC 80: US 2001/0050819 Example 3 scaled from 80 mm to datasheet 82.3 mm (F2.8)
_HC80_SCALE = 82.3 / 80.0
_HC80_SURFACES = tuple(
    (r * _HC80_SCALE, t * _HC80_SCALE, n, v)
    for r, t, n, v in _parse_surfaces(
        "47.5493 5.8309 1.78589 44.2;"
        "110.7501 1.2136;"
        "36.2705 7.4828 1.5168 64.1;"
        "164.6727 .059;"
        "138.2651 2.5583 1.60342 38;"
        "24.0395 14.5773;"
        "0 12.1477;"
        "-26.8994 3.2434 1.72825 28.5;"
        "-253.6194 .2502;"
        "-174.5745 9.1108 1.78589 44.2;"
        "-39.236 .243;"
        "-618.1006 8.5034 1.7433 49.3;"
        "-55.9127 76.09",
        scale=0.8,
    )
)

_HC80_SEMIS = (
    22.035074140341294,
    21.3329761897912,
    18.03851657567155,
    17.498441229094556,
    17.06638095183296,
    11.827650090036135,
    10.506698325933922,
    9.734629418111055,
    12.761933984545907,
    13.278041608920924,
    14.873283356989162,
    16.65620060483014,
    16.65620060483014,
)

# HC 150: US 2002/0075570 Example 1 (e-line -> d-line, f=150 mm, F3.2)
# Stop sits inside the 37.941 mm (0.25294 * 150) air gap at fraction FR = 0.5640101921831474
# so that entrance pupil distance to film plane matches datasheet 68.0 mm.
_HC150_STOP_GAP_MM = 0.25294 * 150.0
_HC150_STOP_FRACTION = 0.5640101921831474
_HC150_BASE_SURFACES = _ne_to_nd(
    _parse_surfaces(
        ".42343 .07107 1.77621 49.6;"
        "3.85964 .0016;"
        ".30558 .054 1.49845 81.6;"
        ".94549 .00973;"
        "2.15041 .02033 1.69416 31.2;"
        ".23598 .02393;"
        ".42167 .03333 1.49845 81.6;"
        "1.928 .03327;"
        "-7.90178 .012 1.6738 57.2;"
        ".1667 .02667 1.83932 37.2;"
        ".27822 .1626;"
        "0 .09034;"
        ".80694 .04 1.56433 45.3;"
        "-.49884 .03713;"
        "-.22037 .01333 1.72538 34.7;"
        "-2.21253 .0032;"
        "-1.32331 .06347 1.77621 49.6;"
        "-.25914 .5",
        scale=150.0,
    )
)
_HC150_BASE_SURFACES[10] = (
    _HC150_BASE_SURFACES[10][0],
    _HC150_STOP_GAP_MM * _HC150_STOP_FRACTION,
    1.0,
    0.0,
)
_HC150_BASE_SURFACES[11] = (
    0.0,
    _HC150_STOP_GAP_MM * (1.0 - _HC150_STOP_FRACTION),
    1.0,
    0.0,
)
_HC150_SURFACES = tuple(_HC150_BASE_SURFACES)

_HC150_SEMIS = (
    32.23998546258381,
    32.033759542780494,
    26.46565970809118,
    26.39691773482341,
    26.46565970809118,
    19.79768830111756,
    20.76007592686633,
    20.76007592686633,
    16.635557530800174,
    14.955573238271107,
    14.642040306034861,
    13.485122972410897,
    18.183827407708463,
    18.183827407708463,
    17.969900026441298,
    20.893574237092466,
    20.822265110003418,
    22.533684160140684,
)

HC_PRESCRIPTIONS: dict[str, HCPrescription] = {
    "hc50ii": HCPrescription(
        key="hc50ii",
        lens_id="hasselblad_hc_50_f35_ii",
        name="Hasselblad HC 3.5/50 II",
        patent="US 2012/0063011 Example 1",
        real_focal_length_mm=50.688,
        real_max_f_number=3.5,
        image_circle_radius_mm=HC_REAL_IMAGE_CIRCLE_RADIUS_MM,
        min_focus_distance_m=0.6,
        near_vertex_limit_m=0.65,
        stop_index=10,
        aperture_blades=8,
        aperture_blade_curvature=0.0,
        surfaces=_HC50II_SURFACES,
        semi_diameters_mm=_HC50II_SEMIS,
        focus_gaps={10: (7.64, 3.64), 18: (61.835, 65.835)},
        coc_positive_axis_mm=(0.02, 0.045, 0.075, 0.11, 0.16, 0.26, 0.5, 0.8, 1.2),
    ),
    "hc80": HCPrescription(
        key="hc80",
        lens_id="hasselblad_hc_80_f28",
        name="Hasselblad HC 2.8/80",
        patent="US 2001/0050819 Example 3",
        real_focal_length_mm=80.0 * (82.3 / 80.0),
        real_max_f_number=2.8,
        image_circle_radius_mm=HC_REAL_IMAGE_CIRCLE_RADIUS_MM,
        min_focus_distance_m=0.7,
        near_vertex_limit_m=0.65,
        stop_index=6,
        aperture_blades=8,
        aperture_blade_curvature=0.0,
        surfaces=_HC80_SURFACES,
        semi_diameters_mm=_HC80_SEMIS,
        focus_gaps={},
        coc_positive_axis_mm=(0.04, 0.08, 0.13, 0.2, 0.32, 0.5, 0.8, 1.2, 1.7),
    ),
    "hc150": HCPrescription(
        key="hc150",
        lens_id="hasselblad_hc_150_f32",
        name="Hasselblad HC 3.2/150",
        patent="US 2002/0075570 Example 1",
        real_focal_length_mm=150.0,
        real_max_f_number=3.2,
        image_circle_radius_mm=HC_REAL_IMAGE_CIRCLE_RADIUS_MM,
        min_focus_distance_m=1.3,
        near_vertex_limit_m=1.1,
        stop_index=11,
        aperture_blades=8,
        aperture_blade_curvature=0.0,
        surfaces=_HC150_SURFACES,
        semi_diameters_mm=_HC150_SEMIS,
        focus_gaps={
            7: (0.03327 * 150.0, 0.11327 * 150.0),
            10: (
                _HC150_STOP_GAP_MM * _HC150_STOP_FRACTION,
                _HC150_STOP_GAP_MM * _HC150_STOP_FRACTION - 12.0,
            ),
        },
        coc_positive_axis_mm=(0.07, 0.14, 0.22, 0.35, 0.55, 0.9, 1.4, 2.0, 3.0),
    ),
}


def hc_equiv_f_numbers(lens_key: str) -> list[float]:
    """Full-frame equivalent F-number grid for `lens_key`."""
    rx = HC_PRESCRIPTIONS[lens_key]
    open_eq = rx.real_max_f_number * rx.scale
    stops = [f for f in HC_EQUIV_F_STOPS if f > open_eq + 0.05]
    return [open_eq] + (stops or [open_eq * 2**0.5])


def hc_focus_distances_m(lens_key: str) -> list[float]:
    """Focus distance planes (m) baked into the HC atlas."""
    rx = HC_PRESCRIPTIONS[lens_key]
    close_m = max(rx.min_focus_distance_m * 1.15, 0.85)
    return [round(close_m, 2), round(1.0 / (0.5 * (1.0 / close_m + 0.01)), 2), 100.0]


def hc_defocus_coc_axis_mm(lens_key: str) -> list[float]:
    """19-slice signed equivalent CoC radius axis (mm)."""
    pos = list(HC_PRESCRIPTIONS[lens_key].coc_positive_axis_mm)
    return [-x for x in reversed(pos)] + [0.0] + pos


def _make_lens_at_state(rx: HCPrescription, focus_state: float) -> LensSystem:
    surfaces: list[Surface] = []
    for i, ((radius, thickness, n_d, v_d), semi) in enumerate(
        zip(rx.surfaces, rx.semi_diameters_mm)
    ):
        t = thickness
        if i in rx.focus_gaps:
            samples = rx.focus_gaps[i]
            t = float(np.interp(focus_state, range(len(samples)), samples))
        if rx.templates:
            surfaces.append(replace(rx.templates[i], thickness=t, semi_diameter=semi))
            continue
        surfaces.append(
            Surface(
                id=i + 1,
                type="stop" if i == rx.stop_index else "sphere",
                radius=radius,
                thickness=t,
                n=n_d,
                v=v_d,
                semi_diameter=semi,
            )
        )
    return LensSystem(
        lens_id=rx.lens_id,
        name=rx.name,
        patent=rx.patent,
        reference_line=rx.reference_line,
        nominal_focal_length_mm=rx.real_focal_length_mm,
        max_f_number=rx.real_max_f_number,
        nominal_f_number=rx.real_max_f_number,
        image_circle_radius_mm=rx.image_circle_radius_mm,
        min_focus_distance_m=rx.min_focus_distance_m,
        aperture_blades=rx.aperture_blades,
        aperture_blade_curvature=rx.aperture_blade_curvature,
        surfaces=surfaces,
        dispersion_fn=hc_glass_refractive_index,
    )


def _total_track_mm(rx: HCPrescription, focus_state: float) -> float:
    return sum(
        float(np.interp(focus_state, range(len(rx.focus_gaps[i])), rx.focus_gaps[i]))
        if i in rx.focus_gaps
        else rx.surfaces[i][1]
        for i in range(len(rx.surfaces))
    )


def solve_hc_focus_state(lens_key: str, focus_distance_mm: float) -> float:
    """Solve internal focus-group state `s` for object distance `focus_distance_mm`."""
    rx = HC_PRESCRIPTIONS[lens_key]
    if not rx.focus_gaps:
        return 0.0
    d_clamped = min(float(focus_distance_mm), 1e7)
    z0 = _make_lens_at_state(rx, 0.0).paraxial_sensor_z_for_object(1e7)
    t0 = _total_track_mm(rx, 0.0)
    n_max = len(next(iter(rx.focus_gaps.values()))) - 1
    return float(
        brentq(
            lambda s: _make_lens_at_state(rx, s).paraxial_sensor_z_for_object(d_clamped)
            - z0
            - (_total_track_mm(rx, s) - t0),
            0.0,
            float(n_max),
            xtol=1e-5,
        )
    )


@functools.lru_cache(maxsize=64)
def build_hc_lens(lens_key: str, focus_distance_mm: float = 1e7) -> LensSystem:
    """Construct a Hasselblad HC `LensSystem` focused at `focus_distance_mm` (real mm)."""
    rx = HC_PRESCRIPTIONS[lens_key]
    state = solve_hc_focus_state(lens_key, focus_distance_mm)
    return _make_lens_at_state(rx, state)


@functools.lru_cache(maxsize=8)
def hc_equiv_infinity_efl_mm(lens_key: str) -> float:
    """Full-frame equivalent infinity EFL (mm) for `lens_key`."""
    return build_hc_lens(lens_key, 1e7).paraxial.efl_mm * HC_PRESCRIPTIONS[lens_key].scale
