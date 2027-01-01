"""LensSystem model, paraxial optics (EFL/BFL/pupils), and unit focusing."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

import numpy as np

from .dispersion import glass_refractive_index, reference_wavelength_nm
from .surfaces import Surface


@dataclass
class ParaxialProperties:
    """First-order paraxial optical properties computed at the reference wavelength."""

    efl_mm: float
    bfl_mm: float
    oal_mm: float
    entrance_pupil_z_mm: float  # Relative to first surface vertex (z=0)
    entrance_pupil_mag: float   # m_ep = r_ep / r_stop
    exit_pupil_z_mm: float      # Relative to last surface vertex
    exit_pupil_mag: float       # m_xp = r_xp / r_stop
    max_stop_radius_mm: float   # Stop radius yielding nominal max_f_number
    sensor_z_inf_mm: float      # Paraxial infinity image plane z (global)


class LensSystem:
    """Sequential optical lens system loaded from a patent prescription JSON."""

    def __init__(
        self,
        lens_id: str,
        name: str,
        patent: str,
        reference_line: str,
        nominal_focal_length_mm: float,
        max_f_number: float,
        nominal_f_number: float,
        image_circle_radius_mm: float,
        min_focus_distance_m: float,
        aperture_blades: int,
        aperture_blade_curvature: float,
        surfaces: list[Surface],
        patent_reference_metrics: dict | None = None,
        dispersion_fn: Callable[[float, float, float, str], float] | None = None,
    ) -> None:
        self.id = lens_id
        self.name = name
        self.patent = patent
        self.reference_line = reference_line
        self.nominal_focal_length_mm = nominal_focal_length_mm
        self.max_f_number = max_f_number
        self.nominal_f_number = nominal_f_number
        self.image_circle_radius_mm = image_circle_radius_mm
        self.min_focus_distance_m = min_focus_distance_m
        self.aperture_blades = aperture_blades
        self.aperture_blade_curvature = aperture_blade_curvature
        self.surfaces = surfaces
        self.patent_reference_metrics = patent_reference_metrics or {}
        self._dispersion_fn = dispersion_fn

        # Assign global z_vertex coordinates (Surface 0 vertex is z = 0)
        z = 0.0
        self.stop_index = -1
        for i, surf in enumerate(self.surfaces):
            surf.z_vertex = z
            if surf.is_stop:
                self.stop_index = i
            if i < len(self.surfaces) - 1:
                z += surf.thickness
        if self.stop_index < 0:
            raise ValueError(f"Lens {lens_id} has no aperture stop surface")

        self.paraxial = self.compute_paraxial(reference_wavelength_nm(self.reference_line))

    @classmethod
    def from_json(cls, path: str | Path) -> "LensSystem":
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        return cls.from_dict(data)

    @classmethod
    def from_dict(cls, data: dict) -> "LensSystem":
        surfaces = []
        for s in data["surfaces"]:
            surfaces.append(
                Surface(
                    id=int(s["id"]),
                    type=s["type"],
                    radius=float(s["radius"]),
                    thickness=float(s["thickness"]),
                    n=float(s["n"]),
                    v=float(s["v"]),
                    semi_diameter=float(s["semi_diameter"]),
                    asphere_k=[float(k) for k in s.get("asphere_k", [])],
                    conic=float(s.get("conic", 0.0)),
                    asphere_a=[float(a) for a in s.get("asphere_a", [])],
                    micro_ripple_nm=float(s.get("micro_ripple_nm", 0.0)),
                    micro_ripple_period_mm=float(s.get("micro_ripple_period_mm", 0.7)),
                    comment=s.get("comment", ""),
                )
            )
        return cls(
            lens_id=data["id"],
            name=data["name"],
            patent=data["patent"],
            reference_line=data["reference_line"],
            nominal_focal_length_mm=float(data["focal_length_mm"]),
            max_f_number=float(data["max_f_number"]),
            nominal_f_number=float(data.get("nominal_f_number", data["max_f_number"])),
            image_circle_radius_mm=float(data.get("image_circle_radius_mm", 21.633)),
            min_focus_distance_m=float(data.get("min_focus_distance_m", 0.7)),
            aperture_blades=int(data.get("aperture_blades", 9)),
            aperture_blade_curvature=float(data.get("aperture_blade_curvature", 0.25)),
            surfaces=surfaces,
            patent_reference_metrics=data.get("patent_reference_metrics", {}),
        )

    def refractive_indices(self, wavelength_nm: float) -> np.ndarray:
        """Return array of refractive indices after each surface (plus air before S0)."""
        # Index 0 is medium before surface 0 (air = 1.0), index i+1 is medium after surface i
        n_fn = self._dispersion_fn or glass_refractive_index
        n_arr = np.ones(len(self.surfaces) + 1, dtype=np.float64)
        for i, s in enumerate(self.surfaces):
            n_arr[i + 1] = n_fn(
                wavelength_nm, s.n, s.v, self.reference_line
            )
        return n_arr

    def _paraxial_trace(
        self, y0: float, u0: float, wavelength_nm: float, start: int = 0, end: int | None = None
    ) -> tuple[float, float, list[float]]:
        """Paraxial ray trace (y, n*u) from surface `start` up to `end` (exclusive)."""
        if end is None:
            end = len(self.surfaces)
        n_arr = self.refractive_indices(wavelength_nm)
        y = y0
        nu = n_arr[start] * u0
        ys = []
        for i in range(start, end):
            surf = self.surfaces[i]
            n_before = n_arr[i]
            n_after = n_arr[i + 1]
            ys.append(y)
            if not surf.is_planar:
                power = (n_after - n_before) / surf.radius
                nu = nu - y * power
            if i < end - 1:
                y = y + surf.thickness * (nu / n_after)
        u_out = nu / n_arr[end]
        return y, u_out, ys

    def compute_paraxial(self, wavelength_nm: float) -> ParaxialProperties:
        """Compute EFL, BFL, OAL, Entrance/Exit Pupil positions & magnifications."""
        # 1. Marginal ray parallel to axis at y0 = 1.0
        y_last, u_last, ys = self._paraxial_trace(1.0, 0.0, wavelength_nm)
        efl = -1.0 / u_last
        bfl = -y_last / u_last
        oal = self.surfaces[-1].z_vertex - self.surfaces[0].z_vertex
        sensor_z_inf = self.surfaces[-1].z_vertex + bfl

        # 2. Entrance pupil: trace backward from stop center (y=0, u=1) through front group
        # Equivalently compute ABCD matrix from S0 to stop
        n_arr = self.refractive_indices(wavelength_nm)
        # Matrix M_front maps [y_0, u_0]^T -> [y_stop, u_stop_before]^T
        m_front = np.eye(2, dtype=np.float64)
        for i in range(self.stop_index):
            surf = self.surfaces[i]
            n1, n2 = n_arr[i], n_arr[i + 1]
            c = 0.0 if surf.is_planar else (1.0 / surf.radius)
            # Refraction: [y, u'] = [[1, 0], [-(n2-n1)/(n2*R), n1/n2]] [y, u]
            r_mat = np.array([[1.0, 0.0], [-(n2 - n1) * c / n2, n1 / n2]])
            t_mat = np.array([[1.0, surf.thickness], [0.0, 1.0]])
            m_front = t_mat @ r_mat @ m_front

        # Entrance pupil is object-space image of stop: a ray aimed at z_ep with y_0 = -z_ep * u_0
        # hits y_stop = 0 => A * (-z_ep) + B = 0 => z_ep = B / A
        a_f, b_f, c_f, d_f = m_front[0, 0], m_front[0, 1], m_front[1, 0], m_front[1, 1]
        z_ep = b_f / a_f
        # Magnification m_ep = r_ep / r_stop: ray from y_ep = 1 parallel? Better: image of y_stop -> y_ep = 1 / A
        # Check: at z = z_ep, transfer from z_ep to S0 is [[1, -z_ep], [0, 1]], so total matrix
        # [[A, B], [C, D]] [[1, -z_ep], [0, 1]] = [[A, 0], [C, D - C*z_ep]]. Thus y_stop = A * y_ep => m_ep = 1/A.
        m_ep = 1.0 / a_f

        # 3. Exit pupil: trace forward from stop through rear group
        m_rear = np.eye(2, dtype=np.float64)
        for i in range(self.stop_index, len(self.surfaces)):
            surf = self.surfaces[i]
            n1, n2 = n_arr[i], n_arr[i + 1]
            c = 0.0 if surf.is_planar else (1.0 / surf.radius)
            r_mat = np.array([[1.0, 0.0], [-(n2 - n1) * c / n2, n1 / n2]])
            m_rear = r_mat @ m_rear
            if i < len(self.surfaces) - 1:
                t_mat = np.array([[1.0, surf.thickness], [0.0, 1.0]])
                m_rear = t_mat @ m_rear

        # Ray from stop center (y_stop=0, u_stop=1) emerges at last surface with y = B_r, u = D_r
        # Intersects axis at z_xp_rel_last = -B_r / D_r
        a_r, b_r, c_r, d_r = m_rear[0, 0], m_rear[0, 1], m_rear[1, 0], m_rear[1, 1]
        z_xp_rel_last = -b_r / d_r
        # Exit pupil magnification m_xp = y_xp / y_stop = A_r + z_xp_rel_last * C_r = (A_r*D_r - B_r*C_r)/D_r = 1/D_r (since air->air det=1)
        m_xp = (a_r * d_r - b_r * c_r) / d_r

        # Entrance pupil radius for max_f_number: R_ep = efl / (2 * N_max)
        r_ep_max = efl / (2.0 * self.max_f_number)
        r_stop_max = r_ep_max / abs(m_ep)

        return ParaxialProperties(
            efl_mm=float(efl),
            bfl_mm=float(bfl),
            oal_mm=float(oal),
            entrance_pupil_z_mm=float(z_ep),
            entrance_pupil_mag=float(m_ep),
            exit_pupil_z_mm=float(z_xp_rel_last),
            exit_pupil_mag=float(m_xp),
            max_stop_radius_mm=float(r_stop_max),
            sensor_z_inf_mm=float(sensor_z_inf),
        )

    def stop_radius_for_f_number(self, f_number: float) -> float:
        """Compute physical stop radius (mm) for a given working f-number."""
        r_ep = self.paraxial.efl_mm / (2.0 * f_number)
        return r_ep / abs(self.paraxial.entrance_pupil_mag)

    def paraxial_sensor_z_for_object(self, object_distance_mm: float, wavelength_nm: float | None = None) -> float:
        """Compute paraxial image plane global z (mm) for an object at distance `object_distance_mm`
        in front of the first lens vertex (z_obj = -object_distance_mm). Pass np.inf for infinity.
        """
        if wavelength_nm is None:
            wavelength_nm = reference_wavelength_nm(self.reference_line)
        if not np.isfinite(object_distance_mm):
            p = self.compute_paraxial(wavelength_nm)
            return p.sensor_z_inf_mm
        # Ray from (0, 0, -object_distance_mm) hitting S0 at y0 = 1.0 has slope u0 = 1 / object_distance_mm
        y_last, u_last, _ = self._paraxial_trace(1.0, 1.0 / object_distance_mm, wavelength_nm)
        bfl_focus = -y_last / u_last
        return self.surfaces[-1].z_vertex + bfl_focus
