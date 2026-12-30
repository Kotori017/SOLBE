"""Polychromatic 3D ray-tracing optical simulator and .lenspack PSF baker."""

from .dispersion import (
    SPECTRAL_WAVELENGTHS_NM,
    glass_refractive_index,
    spectral_weights_rgb,
)
from .lens import LensSystem, ParaxialProperties
from .raytracer import RayTraceResult, trace_psf, trace_rays_3d
from .surfaces import Surface

__all__ = [
    "SPECTRAL_WAVELENGTHS_NM",
    "glass_refractive_index",
    "spectral_weights_rgb",
    "Surface",
    "LensSystem",
    "ParaxialProperties",
    "RayTraceResult",
    "trace_rays_3d",
    "trace_psf",
]
