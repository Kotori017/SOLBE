"""Regenerate ScannerParams.swift with --write, or check it (NumPy, SciPy, colour-science)."""
import argparse
import json
import re
from pathlib import Path

import colour
import numpy as np
from scipy.optimize import minimize

CORE = Path(__file__).resolve().parents[1] / "Packages/SpektrafilmCore/Sources/SpektrafilmCore"
SOURCE = CORE / "Params/ScannerParams.swift"
LUMA = np.array([.2126, .7152, .0722])


def basis(rgb):
    r, g, b = np.maximum(rgb, 1e-15).T
    return np.column_stack([
        r, g, b, (r*g)**.5, (g*b)**.5, (r*b)**.5,
        (r*g*g)**(1/3), (g*b*b)**(1/3), (r*b*b)**(1/3),
        (g*r*r)**(1/3), (b*g*g)**(1/3), (b*r*r)**(1/3), (r*g*b)**(1/3),
    ])


def fit(bands):
    data = json.loads((CORE / "Resources/profiles/kodak_ektachrome_100.json").read_text("utf8"))["data"]
    shape = colour.SpectralShape(380, 780, 5)
    wl = shape.wavelengths
    np.testing.assert_array_equal(data["wavelengths"], wl)
    dyes = np.array(data["channel_density"], float)
    base = np.array(data["base_density"], float)
    maximum = np.nanmax(np.array(data["density_curves"], float), axis=0)
    weights = np.column_stack([np.exp(-.5*((wl-c)/(w/2.354820045))**2) for c, w in bands])
    weights /= weights.sum(0)

    def grid(n, scale):
        axis = np.linspace(0, scale, n)
        cmy = np.stack(np.meshgrid(axis, axis, axis, indexing="ij"), -1).reshape(-1, 3) * maximum
        density = np.einsum("nk,lk->nl", cmy, dyes) + base
        return 10**-np.nan_to_num(density, nan=np.inf)

    light = colour.SDS_ILLUMINANTS["D50"].copy().align(shape).values
    light /= light.mean()
    cmf = colour.MSDS_CMFS["CIE 1931 2 Degree Standard Observer"].copy().align(shape).values
    yn = (light * cmf[:, 1]).sum()
    t = grid(9, 1)
    target = colour.XYZ_to_RGB((t*light) @ cmf / yn, "sRGB",
                               illuminant=colour.XYZ_to_xy(light @ cmf / yn),
                               chromatic_adaptation_transform="CAT02")
    divisor = (target @ LUMA + .02)[:, None]**.67
    features = basis(t @ weights)
    weight = 1 / divisor
    matrix = np.linalg.lstsq(features * weight, target * weight, rcond=None)[0]

    # Luminance must decrease along dye axes and weakly coupled channel attenuation.
    rgb = grid(13, 1.6) @ weights
    b = basis(rgb).reshape(13, 13, 13, 13)
    rows = [-np.diff(b, axis=i).reshape(-1, 13) for i in range(3)]
    for i in range(3):
        rows.append(b.reshape(-1, 13) - basis(rgb * np.where(np.arange(3) == i, .96, .9996)))
    d = np.vstack(rows)
    d /= np.linalg.norm(d, axis=1, keepdims=True)
    y = matrix @ LUMA
    if (d @ y).min() >= 0:
        return matrix
    a = features / divisor
    h = a.T @ a
    result = minimize(lambda z: .5*(z-y) @ h @ (z-y), y, jac=lambda z: h @ (z-y),
                      method="SLSQP", constraints=[dict(type="ineq", fun=lambda z: d @ z - .0001,
                                                        jac=lambda z: d)],
                      options={"ftol": 1e-12, "maxiter": 200})
    if not result.success:
        raise RuntimeError(result.message)
    return matrix + (result.x-y)[:, None]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    source = SOURCE.read_text("utf8")
    pattern = r"(?m)^( +)spectralBandsNM: (.+),\n(?: +slideRows: \[\n((?: +SIMD3\(.+\),\n)+) +\],\n)?"

    def update(match):
        indent, line, rows = match.groups()
        bands = [tuple(map(float, pair.split(","))) for pair in re.findall(r"SIMD2\((.*?)\)", line)]
        matrix = fit(bands)
        if not args.write:
            actual = [list(map(float, row.split(","))) for row in re.findall(r"SIMD3\((.*?)\)", rows or "")]
            np.testing.assert_allclose(actual, matrix, rtol=0, atol=1e-7)
            return match[0]
        body = "".join(indent + "    SIMD3(" + ", ".join(map(repr, row)) + "),\n"
                       for row in matrix.tolist())
        return f"{indent}spectralBandsNM: {line},\n{indent}slideRows: [\n{body}{indent}],\n"

    updated, count = re.subn(pattern, update, source)
    if not count or count != source.count("return ScannerProfileSpec("):
        raise ValueError("Expected one spectralBandsNM per scanner")
    if args.write:
        SOURCE.write_bytes(updated.encode("utf8"))
    print(f"{count} scanner profiles {'written' if args.write else 'checked'}")


if __name__ == "__main__":
    main()
