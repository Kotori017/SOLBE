"""Optical glass dispersion models and CIE 1931 -> Linear Display P3 / sRGB spectral weights."""

from __future__ import annotations

import numpy as np

# Fraunhofer spectral line wavelengths (nm)
LAMBDA_G = 435.8343   # Hg g-line
LAMBDA_FP = 479.9914  # Cd F'-line
LAMBDA_F = 486.1327   # H  F-line
LAMBDA_E = 546.0740   # Hg e-line
LAMBDA_D = 587.5618   # He d-line
LAMBDA_CP = 643.8469  # Cd C'-line
LAMBDA_C = 656.2725   # H  C-line

# 7 well-spaced visible wavelengths for polychromatic PSF synthesis (nm)
SPECTRAL_WAVELENGTHS_NM = np.array(
    [440.0, 480.0, 520.0, 555.0, 595.0, 635.0, 670.0], dtype=np.float64
)

# CIE 1931 2-deg color matching functions (x_bar, y_bar, z_bar) and CIE D65 SPD
# sampled at SPECTRAL_WAVELENGTHS_NM (exact CIE standard table values)
_CIE_XYZ_7 = np.array(
    [
        [0.348280, 0.023000, 1.747060],  # 440 nm
        [0.095640, 0.139020, 0.812950],  # 480 nm
        [0.063270, 0.710000, 0.078250],  # 520 nm
        [0.512050, 0.999980, 0.005750],  # 555 nm
        [1.056700, 0.694900, 0.001000],  # 595 nm
        [0.541900, 0.217000, 0.000000],  # 635 nm
        [0.087400, 0.032000, 0.000000],  # 670 nm
    ],
    dtype=np.float64,
)

_D65_SPD_7 = np.array(
    [104.865, 115.923, 104.790, 100.000, 92.810, 83.700, 82.278],
    dtype=np.float64,
)

# Bandwidth spacing (nm) for trapezoidal integration across the 7 samples
_DELTA_LAMBDA_7 = np.array([40.0, 40.0, 37.5, 37.5, 40.0, 37.5, 35.0], dtype=np.float64)

# Standard CIE XYZ (D65) -> Linear RGB conversion matrices
_XYZ_TO_LINEAR_SRGB = np.array(
    [
        [3.2404542, -1.5371385, -0.4985314],
        [-0.9692660, 1.8760108, 0.0415560],
        [0.0556434, -0.2040259, 1.0572252],
    ],
    dtype=np.float64,
)

_XYZ_TO_LINEAR_DISPLAY_P3 = np.array(
    [
        [2.4934969, -0.9313836, -0.4027108],
        [-0.8294890, 1.7626641, 0.0236247],
        [0.0358458, -0.0761724, 0.9568845],
    ],
    dtype=np.float64,
)


def reference_wavelength_nm(reference_line: str) -> float:
    """Return reference wavelength in nm for 'd' or 'e' line."""
    line = reference_line.lower()
    if line == "d":
        return LAMBDA_D
    if line == "e":
        return LAMBDA_E
    raise ValueError(f"Unsupported reference line: {reference_line!r}")


def fit_cauchy3_coefficients(
    n_ref: float, v_ref: float, reference_line: str = "d"
) -> tuple[float, float, float]:
    """Fit a 3-term Cauchy dispersion model n(lam) = A + B/lam^2 + C/lam^4 (lam in um).

    Matches the exact patent (n_ref, v_ref) at the reference line ('d' or 'e')
    and enforces the Schott normal partial dispersion line P_{g,F} = 0.6438 - 0.001682 * v_d
    so secondary spectrum in the blue/violet region closely tracks real Schott optical glasses.
    """
    if n_ref <= 1.0001 or v_ref <= 0.0:
        return (1.0, 0.0, 0.0)

    line = reference_line.lower()
    if line == "d":
        lam_ref = LAMBDA_D * 1e-3
        lam_b = LAMBDA_F * 1e-3
        lam_r = LAMBDA_C * 1e-3
        v_d_est = v_ref
    elif line == "e":
        lam_ref = LAMBDA_E * 1e-3
        lam_b = LAMBDA_FP * 1e-3
        lam_r = LAMBDA_CP * 1e-3
        # Approximate v_d from v_e for Schott normal line P_{g,F}
        v_d_est = v_ref * 1.005
    else:
        raise ValueError(f"Unsupported reference line: {reference_line!r}")

    lam_g = LAMBDA_G * 1e-3
    lam_f = LAMBDA_F * 1e-3
    lam_c = LAMBDA_C * 1e-3

    # Principal dispersion dn = n(lam_b) - n(lam_r)
    dn = (n_ref - 1.0) / v_ref

    # Schott normal glass line partial dispersion: P_{g,F} = (n_g - n_F) / (n_F - n_C)
    p_gf = np.clip(0.6438 - 0.001682 * v_d_est, 0.50, 0.64)

    # Solve 3x3 linear system for [A, B, C]:
    # 1) A + B/lam_ref^2 + C/lam_ref^4 = n_ref
    # 2) B*(1/lam_b^2 - 1/lam_r^2) + C*(1/lam_b^4 - 1/lam_r^4) = dn
    # 3) (n_g - n_F) - P_{g,F}*(n_F - n_C) = 0
    m = np.array(
        [
            [1.0, lam_ref**-2, lam_ref**-4],
            [0.0, lam_b**-2 - lam_r**-2, lam_b**-4 - lam_r**-4],
            [
                0.0,
                (lam_g**-2 - lam_f**-2) - p_gf * (lam_f**-2 - lam_c**-2),
                (lam_g**-4 - lam_f**-4) - p_gf * (lam_f**-4 - lam_c**-4),
            ],
        ],
        dtype=np.float64,
    )
    rhs = np.array([n_ref, dn, 0.0], dtype=np.float64)
    a, b, c = np.linalg.solve(m, rhs)
    return float(a), float(b), float(c)


def glass_refractive_index(
    wavelength_nm: float | np.ndarray,
    n_ref: float,
    v_ref: float,
    reference_line: str = "d",
) -> float | np.ndarray:
    """Evaluate refractive index n(wavelength_nm) for a glass specified by (n_ref, v_ref)."""
    if n_ref <= 1.0001 or v_ref <= 0.0:
        if np.ndim(wavelength_nm) == 0:
            return 1.0
        return np.ones_like(wavelength_nm, dtype=np.float64)
    a, b, c = fit_cauchy3_coefficients(n_ref, v_ref, reference_line)
    lam_um = np.asarray(wavelength_nm, dtype=np.float64) * 1e-3
    inv2 = 1.0 / (lam_um * lam_um)
    n = a + b * inv2 + c * (inv2 * inv2)
    return float(n) if np.ndim(wavelength_nm) == 0 else n


def spectral_weights_rgb(color_space: str = "display_p3") -> np.ndarray:
    """Return (7, 3) linear RGB weights for SPECTRAL_WAVELENGTHS_NM under D65 illuminant.

    Each column sums to 1.0 so an achromatic (wavelength-independent) PSF maps to neutral white.
    Note: individual wavelengths can have small negative lobes outside gamut; for physical
    bokeh synthesis we also provide a non-negative clipped & re-normalized variant when needed.
    """
    cs = color_space.lower()
    if cs == "display_p3":
        mat = _XYZ_TO_LINEAR_DISPLAY_P3
    elif cs == "srgb":
        mat = _XYZ_TO_LINEAR_SRGB
    else:
        raise ValueError(f"Unsupported color_space: {color_space!r}")

    xyz_weighted = _CIE_XYZ_7 * (_D65_SPD_7 * _DELTA_LAMBDA_7)[:, None]
    rgb = xyz_weighted @ mat.T
    # Clamp tiny out-of-gamut negative sidelobes per spectral bin so PSF energy stays >= 0
    # everywhere, then normalize each channel to sum to 1.0 for exact D65 white balance.
    rgb = np.maximum(rgb, 0.0)
    rgb /= rgb.sum(axis=0, keepdims=True)
    return rgb
