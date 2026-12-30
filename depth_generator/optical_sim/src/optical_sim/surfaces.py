"""Optical surface geometry (spheres, Leica chord aspheres, conic aspheres) and iris blades."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Literal

import numpy as np

SurfaceType = Literal["sphere", "leica_chord_asphere", "conic_asphere", "general_asphere", "stop"]


@dataclass
class Surface:
    """Single optical surface in a sequential lens system."""

    id: int
    type: SurfaceType
    radius: float  # Vertex radius of curvature in mm (0 or inf = planar)
    thickness: float  # Distance to next surface vertex along +z in mm
    n: float  # Refractive index after this surface at reference line (1.0 = air)
    v: float  # Abbe number after this surface (0.0 = air)
    semi_diameter: float  # Clear aperture semi-diameter in mm
    z_vertex: float = 0.0  # Global axial position of vertex along +z in mm
    asphere_k: list[float] = field(default_factory=list)  # Leica US5161060 chord coeffs K(1..6)
    conic: float = 0.0  # Conic constant k for standard even asphere
    asphere_a: list[float] = field(default_factory=list)  # Even asphere A4, A6, A8...
    # Microscopic concentric machining ripple on aspheric surfaces (SPDT / molded glass) -> physical "onion-ring" bokeh!
    micro_ripple_nm: float = 0.0        # Peak-to-valley amplitude in nanometers (e.g. 30-55 nm for precision ground asphere)
    micro_ripple_period_mm: float = 0.7 # Concentric groove period in mm
    comment: str = ""

    @property
    def is_stop(self) -> bool:
        return self.type == "stop"

    @property
    def is_planar(self) -> bool:
        return self.type == "stop" or self.radius == 0.0 or not np.isfinite(self.radius)

    def sag(self, r: np.ndarray) -> np.ndarray:
        """Compute local axial sag z_loc(r) for cross-section plotting and initialization."""
        r_arr = np.asarray(r, dtype=np.float64)
        if self.is_planar:
            return np.zeros_like(r_arr)

        c = 1.0 / self.radius
        r2 = r_arr * r_arr

        if self.type == "sphere":
            disc = np.maximum(1.0 - (c * c) * r2, 0.0)
            return (c * r2) / (1.0 + np.sqrt(disc))

        if self.type == "leica_chord_asphere":
            # Implicit equation: p = sum_{n=1..6} K(n) * ((r^2 + p^2) / 2)^n
            # Solve for p(r) using Newton iterations initialized from the vertex sphere.
            disc = np.maximum(1.0 - (c * c) * r2, 1e-12)
            p = (c * r2) / (1.0 + np.sqrt(disc))
            ks = self.asphere_k
            for _ in range(12):
                u = 0.5 * (r2 + p * p)
                g = np.zeros_like(p)
                dg_du = np.zeros_like(p)
                u_pow = np.ones_like(p)
                for idx, k_val in enumerate(ks, start=1):
                    dg_du += idx * k_val * u_pow
                    u_pow = u_pow * u
                    g += k_val * u_pow
                f = p - g
                df_dp = 1.0 - dg_du * p
                step = f / np.where(np.abs(df_dp) > 1e-12, df_dp, 1e-12)
                p = p - step
                if np.max(np.abs(step)) < 1e-13:
                    break
            return p

        if self.type == "conic_asphere":
            disc = np.maximum(1.0 - (1.0 + self.conic) * (c * c) * r2, 0.0)
            z = (c * r2) / (1.0 + np.sqrt(disc))
            r_pow = r2 * r2
            for a_val in self.asphere_a:
                z = z + a_val * r_pow
                r_pow = r_pow * r2
            return z

        if self.type == "general_asphere":
            r_abs = np.abs(r_arr)
            disc = np.maximum(1.0 - (1.0 + self.conic) * (c * c) * r2, 0.0)
            z = (c * r2) / (1.0 + np.sqrt(disc))
            r_pow = r2 * r_abs
            for a_val in self.asphere_a:
                z = z + a_val * r_pow
                r_pow = r_pow * r_abs
            return z

        raise ValueError(f"Unsupported surface type: {self.type}")

    def intersect_and_normal(
        self, origins: np.ndarray, dirs: np.ndarray
    ) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        """Intersect 3D rays with this surface and return (hit_points, normals, valid_mask).

        origins, dirs: shape (N, 3) float64, dirs assumed unit vectors with dirs[:, 2] > 0.
        Normals are returned unit-length pointing against incident rays (dot(n, d) < 0).
        """
        n_rays = origins.shape[0]
        zv = self.z_vertex

        if self.is_planar:
            dz = dirs[:, 2]
            valid = np.abs(dz) > 1e-12
            t = np.where(valid, (zv - origins[:, 2]) / np.where(valid, dz, 1.0), 0.0)
            pts = origins + t[:, None] * dirs
            normals = np.zeros((n_rays, 3), dtype=np.float64)
            normals[:, 2] = -1.0
            return pts, normals, valid

        # Shift ray origin into local frame where surface vertex is at (0, 0, 0)
        ox = origins[:, 0]
        oy = origins[:, 1]
        oz = origins[:, 2] - zv
        dx = dirs[:, 0]
        dy = dirs[:, 1]
        dz = dirs[:, 2]

        # Analytic intersection with vertex sphere (exact for sphere, initial guess for asphere)
        R = self.radius
        # Sphere center at (0, 0, R): |p(t) - (0,0,R)|^2 = R^2
        # t^2 + 2*(ox*dx + oy*dy + (oz-R)*dz)*t + (ox^2 + oy^2 + oz^2 - 2*R*oz) = 0
        oc_z = oz - R
        b = ox * dx + oy * dy + oc_z * dz
        c_term = ox * ox + oy * oy + oz * oz - 2.0 * R * oz
        disc = b * b - c_term
        valid = disc >= 0.0
        sqrt_disc = np.sqrt(np.maximum(disc, 0.0))

        # Choose the branch closest to the vertex (for R > 0: smaller root -b - sqrt; for R < 0: -b + sqrt)
        if R > 0.0:
            t = -b - sqrt_disc
        else:
            t = -b + sqrt_disc

        if self.type == "sphere":
            lx = ox + t * dx
            ly = oy + t * dy
            lz = oz + t * dz
            # Outward normal of sphere centered at (0, 0, R) (do NOT mutate lx, ly, lz!)
            nx_raw = lx
            ny_raw = ly
            nz_raw = lz - R
            inv_len = 1.0 / np.sqrt(nx_raw * nx_raw + ny_raw * ny_raw + nz_raw * nz_raw + 1e-30)
            nx = nx_raw * inv_len
            ny = ny_raw * inv_len
            nz = nz_raw * inv_len
            flip = np.where(nx * dx + ny * dy + nz * dz > 0.0, -1.0, 1.0)
            normals = np.stack([nx * flip, ny * flip, nz * flip], axis=-1)
            pts = np.stack([lx, ly, lz + zv], axis=-1)
            return pts, normals, valid

        if self.type == "leica_chord_asphere":
            # Implicit surface: F(x, y, z) = z - sum_{n=1..6} K(n) * ((x^2 + y^2 + z^2)/2)^n = 0
            # Note: even if vertex sphere missed slightly near the rim, initialize from plane z=0
            t = np.where(valid, t, -oz / np.where(np.abs(dz) > 1e-12, dz, 1.0))
            ks = self.asphere_k
            converged = np.ones(n_rays, dtype=bool)
            for _ in range(12):
                lx = ox + t * dx
                ly = oy + t * dy
                lz = oz + t * dz
                u = 0.5 * (lx * lx + ly * ly + lz * lz)
                g = np.zeros(n_rays, dtype=np.float64)
                dg_du = np.zeros(n_rays, dtype=np.float64)
                u_pow = np.ones(n_rays, dtype=np.float64)
                for idx, k_val in enumerate(ks, start=1):
                    dg_du += idx * k_val * u_pow
                    u_pow = u_pow * u
                    g += k_val * u_pow
                f = lz - g
                du_dt = lx * dx + ly * dy + lz * dz
                df_dt = dz - dg_du * du_dt
                ok = np.abs(df_dt) > 1e-12
                step = np.where(ok, f / np.where(ok, df_dt, 1.0), 0.0)
                t = t - step
                if np.max(np.abs(step)) < 1e-12:
                    break

            lx = ox + t * dx
            ly = oy + t * dy
            lz = oz + t * dz
            u = 0.5 * (lx * lx + ly * ly + lz * lz)
            g = np.zeros(n_rays, dtype=np.float64)
            dg_du = np.zeros(n_rays, dtype=np.float64)
            u_pow = np.ones(n_rays, dtype=np.float64)
            for idx, k_val in enumerate(ks, start=1):
                dg_du += idx * k_val * u_pow
                u_pow = u_pow * u
                g += k_val * u_pow
            residual = np.abs(lz - g)
            valid = converged & (residual < 1e-7) & np.isfinite(t)

            # Analytical gradient of F = z - g((x^2 + y^2 + z^2)/2)
            nx = -dg_du * lx
            ny = -dg_du * ly
            nz = 1.0 - dg_du * lz
            # Optional microscopic concentric machining ripple (physical onion-ring bokeh on aspheric elements)
            if self.micro_ripple_nm > 0.0 and self.micro_ripple_period_mm > 0.0:
                r_xy = np.sqrt(lx * lx + ly * ly + 1e-18)
                amp_mm = self.micro_ripple_nm * 1e-6
                k_wave = (2.0 * np.pi) / self.micro_ripple_period_mm
                # Surface perturbation dz_ripple(r) = amp * sin(k*r) + 0.35*amp * sin(2.1*k*r + 0.7)
                # Derivative d(dz)/dr perturbs the radial normal component cleanly
                dripple_dr = amp_mm * k_wave * (
                    np.cos(k_wave * r_xy) + 0.735 * np.cos(2.1 * k_wave * r_xy + 0.7)
                )
                # Taper softly near optical vertex r -> 0 so vertex slope stays C1 smooth
                taper = np.minimum(r_xy / (self.micro_ripple_period_mm * 0.5), 1.0)
                slope = dripple_dr * taper
                nx = nx - slope * (lx / r_xy)
                ny = ny - slope * (ly / r_xy)
            inv_len = 1.0 / np.sqrt(nx * nx + ny * ny + nz * nz + 1e-30)
            nx *= inv_len
            ny *= inv_len
            nz *= inv_len
            flip = np.where(nx * dx + ny * dy + nz * dz > 0.0, -1.0, 1.0)
            normals = np.stack([nx * flip, ny * flip, nz * flip], axis=-1)
            pts = np.stack([lx, ly, lz + zv], axis=-1)
            return pts, normals, valid

        if self.type == "conic_asphere":
            t = np.where(valid, t, -oz / np.where(np.abs(dz) > 1e-12, dz, 1.0))
            c = 1.0 / R
            k_conic = self.conic
            a_coeffs = self.asphere_a
            for _ in range(12):
                lx = ox + t * dx
                ly = oy + t * dy
                lz = oz + t * dz
                r2 = lx * lx + ly * ly
                disc_c = np.maximum(1.0 - (1.0 + k_conic) * c * c * r2, 1e-12)
                sq = np.sqrt(disc_c)
                z_sag = (c * r2) / (1.0 + sq)
                dz_dr2 = 0.5 * c / sq
                r_pow = r2 * r2
                r_pow_prev = r2
                for idx, a_val in enumerate(a_coeffs, start=2):
                    z_sag = z_sag + a_val * r_pow
                    dz_dr2 = dz_dr2 + idx * a_val * r_pow_prev
                    r_pow_prev = r_pow
                    r_pow = r_pow * r2
                f = lz - z_sag
                dr2_dt = 2.0 * (lx * dx + ly * dy)
                df_dt = dz - dz_dr2 * dr2_dt
                ok = np.abs(df_dt) > 1e-12
                step = np.where(ok, f / np.where(ok, df_dt, 1.0), 0.0)
                t = t - step
                if np.max(np.abs(step)) < 1e-12:
                    break
            lx = ox + t * dx
            ly = oy + t * dy
            lz = oz + t * dz
            r2 = lx * lx + ly * ly
            disc_c = np.maximum(1.0 - (1.0 + k_conic) * c * c * r2, 1e-12)
            sq = np.sqrt(disc_c)
            dz_dr2 = 0.5 * c / sq
            r_pow_prev = r2
            for idx, a_val in enumerate(a_coeffs, start=2):
                dz_dr2 = dz_dr2 + idx * a_val * r_pow_prev
                r_pow_prev = r_pow_prev * r2
            z_sag = self.sag(np.sqrt(r2))
            valid = (np.abs(lz - z_sag) < 1e-7) & np.isfinite(t)
            nx = -2.0 * dz_dr2 * lx
            ny = -2.0 * dz_dr2 * ly
            nz = np.ones(n_rays, dtype=np.float64)
            if self.micro_ripple_nm > 0.0 and self.micro_ripple_period_mm > 0.0:
                r_xy = np.sqrt(lx * lx + ly * ly + 1e-18)
                amp_mm = self.micro_ripple_nm * 1e-6
                k_wave = (2.0 * np.pi) / self.micro_ripple_period_mm
                dripple_dr = amp_mm * k_wave * (
                    np.cos(k_wave * r_xy) + 0.735 * np.cos(2.1 * k_wave * r_xy + 0.7)
                )
                taper = np.minimum(r_xy / (self.micro_ripple_period_mm * 0.5), 1.0)
                slope = dripple_dr * taper
                nx = nx - slope * (lx / r_xy)
                ny = ny - slope * (ly / r_xy)
            inv_len = 1.0 / np.sqrt(nx * nx + ny * ny + nz * nz + 1e-30)
            nx *= inv_len
            ny *= inv_len
            nz *= inv_len
            flip = np.where(nx * dx + ny * dy + nz * dz > 0.0, -1.0, 1.0)
            normals = np.stack([nx * flip, ny * flip, nz * flip], axis=-1)
            pts = np.stack([lx, ly, lz + zv], axis=-1)
            return pts, normals, valid

        if self.type == "general_asphere":
            t = np.where(valid, t, -oz / np.where(np.abs(dz) > 1e-12, dz, 1.0))
            c = 1.0 / R
            k_conic = self.conic
            a_coeffs = self.asphere_a
            for _ in range(14):
                lx = ox + t * dx
                ly = oy + t * dy
                lz = oz + t * dz
                r2 = lx * lx + ly * ly
                r = np.sqrt(r2 + 1e-30)
                disc_c = np.maximum(1.0 - (1.0 + k_conic) * c * c * r2, 1e-12)
                sq = np.sqrt(disc_c)
                z_sag = (c * r2) / (1.0 + sq)
                dz_dr = (c * r) / sq
                r_pow = r2 * r
                r_pow_prev = r2
                for m, a_val in enumerate(a_coeffs, start=3):
                    z_sag = z_sag + a_val * r_pow
                    dz_dr = dz_dr + m * a_val * r_pow_prev
                    r_pow_prev = r_pow
                    r_pow = r_pow * r
                f = lz - z_sag
                dr_dt = (lx * dx + ly * dy) / r
                df_dt = dz - dz_dr * dr_dt
                ok = np.abs(df_dt) > 1e-12
                step = np.where(ok, f / np.where(ok, df_dt, 1.0), 0.0)
                t = t - step
                if np.max(np.abs(step)) < 1e-12:
                    break
            lx = ox + t * dx
            ly = oy + t * dy
            lz = oz + t * dz
            r2 = lx * lx + ly * ly
            r = np.sqrt(r2 + 1e-30)
            disc_c = np.maximum(1.0 - (1.0 + k_conic) * c * c * r2, 1e-12)
            sq = np.sqrt(disc_c)
            dz_dr = (c * r) / sq
            r_pow = r2 * r
            r_pow_prev = r2
            for m, a_val in enumerate(a_coeffs, start=3):
                dz_dr = dz_dr + m * a_val * r_pow_prev
                r_pow_prev = r_pow
                r_pow = r_pow * r
            z_sag = self.sag(r)
            valid = (np.abs(lz - z_sag) < 1e-7) & np.isfinite(t)
            slope_over_r = dz_dr / r
            nx = -slope_over_r * lx
            ny = -slope_over_r * ly
            nz = np.ones(n_rays, dtype=np.float64)
            if self.micro_ripple_nm > 0.0 and self.micro_ripple_period_mm > 0.0:
                r_xy = np.sqrt(lx * lx + ly * ly + 1e-18)
                amp_mm = self.micro_ripple_nm * 1e-6
                k_wave = (2.0 * np.pi) / self.micro_ripple_period_mm
                dripple_dr = amp_mm * k_wave * (
                    np.cos(k_wave * r_xy) + 0.735 * np.cos(2.1 * k_wave * r_xy + 0.7)
                )
                taper = np.minimum(r_xy / (self.micro_ripple_period_mm * 0.5), 1.0)
                slope = dripple_dr * taper
                nx = nx - slope * (lx / r_xy)
                ny = ny - slope * (ly / r_xy)
            inv_len = 1.0 / np.sqrt(nx * nx + ny * ny + nz * nz + 1e-30)
            nx *= inv_len
            ny *= inv_len
            nz *= inv_len
            flip = np.where(nx * dx + ny * dy + nz * dz > 0.0, -1.0, 1.0)
            normals = np.stack([nx * flip, ny * flip, nz * flip], axis=-1)
            pts = np.stack([lx, ly, lz + zv], axis=-1)
            return pts, normals, valid

        raise ValueError(f"Unsupported surface type: {self.type}")


def aperture_pass_mask(
    x: np.ndarray,
    y: np.ndarray,
    radius: float,
    is_wide_open: bool,
    blades: int = 9,
    blade_curvature: float = 0.25,
) -> np.ndarray:
    """Test whether rays at (x, y) on the stop plane pass through the iris diaphragm.

    - Wide open: circular clear aperture of `radius`.
    - Stopped down: `blades`-sided curved polygon (rounded iris diaphragm) whose inscribed
      area matches the circular aperture pi * radius^2.
    """
    r2 = x * x + y * y
    if is_wide_open or blades < 3:
        return r2 <= radius * radius

    # Regular polygon with subtle outward blade curvature (0 = straight edges, 1 = circle)
    # In polar coords, within sector [-pi/N, pi/N]:
    # straight edge radius r_poly(phi) = r_in / cos(phi)
    # curved blade blends smoothly toward a circle.
    sector = 2.0 * np.pi / blades
    theta = np.arctan2(y, x)
    # Fold angle into [-sector/2, +sector/2]
    phi = ((theta + 0.5 * sector) % sector) - 0.5 * sector

    # Area-preserving inscribed radius for straight N-gon: A = N * r_in^2 * tan(pi/N) = pi * R^2
    r_in_straight = radius * np.sqrt(np.pi / (blades * np.tan(np.pi / blades)))
    r_straight = r_in_straight / np.cos(phi)

    # Blend between straight polygon and circle according to blade_curvature
    c = float(np.clip(blade_curvature, 0.0, 1.0))
    r_edge = (1.0 - c) * r_straight + c * radius
    return r2 <= (r_edge * r_edge)
