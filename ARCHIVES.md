# Optional Apple Archives

[日本語](ARCHIVES.ja.md)

These are Apple Archives, not Android libraries. Custom lenses and Depth Pro 2 archives can be built on Windows or Colab. A Mac is only needed to pack the bundled lens data or LaMa with `make_model_archive.sh`, or to precompile Depth Pro 2 on macOS. Keep generated models and archives outside version control.

## Lens data

With Python 3.11+, NumPy and SciPy installed, run the CPU baker. Allow space for intermediate rows. Only the three resulting lenspack directories belong in the archive.

```sh
mkdir -p work/lenspacks_hc3 work/archives
python3 depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --out work/rows --grid-res 624 --workers 4 --write-packs
cp -R work/rows/*.lenspack work/lenspacks_hc3/
bash ios/Scripts/make_model_archive.sh work/lenspacks_hc3 work/archives
```

## Custom lenses

You can build a `.lenspack` for any target lens from its optical prescription (such as a patent example) and import it on iPhone. Third-party prescriptions are not included in this repository.

Run all commands below from the repository root with [uv](https://docs.astral.sh/uv/).

### Prescription JSON

See `depth_generator/optical_sim/scripts/example_80.json` for a complete sample. All surface radii, thicknesses, and semi-diameters are in mm.

Top-level fields:

| Key | Required | Default | Description |
| --- | --- | --- | --- |
| `id` | Yes | — | Starts with an ASCII letter or digit; letters, digits, `_`, `-` up to 96 chars. Built-in lens keys and Windows device names are reserved |
| `focal_length_mm` | Yes | — | Design focal length in mm. Must stay within ±20% of the paraxial EFL |
| `max_f_number` | Yes | — | Wide-open f-number |
| `surfaces` | Yes | — | Ordered list of optical surfaces from object to image side |
| `name` | No | Same as `id` | Display name in the app |
| `brand` | No | First 18 chars of `id` | Manufacturer name on the top line of the lens card. 1–18 chars after trimming; no control characters |
| `accent_color` | No | App accent color | Top stripe color on the lens card (`"#RRGGBB"`). Affects only the stripe |
| `format` | No | Derived from `image_circle_radius_mm` | Sensor format label on the bottom line of the lens card. 1–12 chars after trimming; no control characters |
| `patent` | No | `""` | Patent number or source reference |
| `reference_line` | No | `"d"` | Reference spectral line: `"d"` or `"e"` |
| `image_circle_radius_mm` | No | `21.633` | Image circle radius in mm (35mm full-frame default) |
| `min_focus_distance_m` | No | `0.7` | Minimum focus distance in m (must be `< 86`) |
| `near_vertex_limit_m` | No | Same as `min_focus_distance_m` | Near focus floor used during baking (must be `<= min_focus_distance_m`) |
| `aperture_blades` | No | `9` | Iris blade count (integer `3`–`128`) |
| `aperture_blade_curvature` | No | `0.25` | Blade curvature (`0` = straight, `1` = circular) |
| `focus_gaps` | No | `{}` | Variable air gaps for internal focusing; leave empty for unit focus |
| `coc_positive_axis_mm` | No | Scaled from entrance pupil | Positive half of the 35mm-equivalent CoC radius grid in mm (strictly increasing, max 20 entries) |

Keys in `focus_gaps` are 1-based surface numbers as strings (for example `"10"`). Each target surface must be an air gap (`n = 1`) with at least two thickness samples from infinity to near focus. The first sample must match the surface's `thickness`, and every entry in `focus_gaps` must have the same sample count.

The lens card shows the manufacturer on the top line, `name` and wide-open f-number in the middle, and the sensor format with the 35mm-equivalent focal length on the bottom line (for example `645 · 51mm`). If `name` already includes an f-number, the middle line omits the duplicate, and 35mm full-frame lenses show `Full Frame` without the focal length. When `format` is omitted, SOLBE maps `image_circle_radius_mm` to 1-inch, M4/3, APS-C, APS-H, Full Frame, 44×33, 645, 6×6, 6×7, 6×9, 4×5, or 8×10, or falls back to the image circle diameter (for example `⌀60mm`).

Surface fields (`surfaces[]`):

| Key | Required | Default | Description |
| --- | --- | --- | --- |
| `type` | Yes | — | `sphere`, `stop`, `conic_asphere`, `general_asphere`, or `leica_chord_asphere` |
| `radius` | Yes | — | Vertex radius of curvature in mm (`0` for planar) |
| `thickness` | Yes | — | Distance to the next surface in mm (`>= 0`) |
| `n` | Yes | — | Refractive index at the reference line (`1` for air, range `1`–`4`) |
| `v` | Yes | — | Abbe number (`0` for air, `>= 10` for glass) |
| `id` | No | 1-based index | Surface number; if set, must match its 1-based position |
| `semi_diameter` | No | Estimated from rays | Clear aperture semi-diameter in mm |
| `conic` | No | `0.0` | Conic constant $k$ |
| `asphere_a` | No | `[]` | Polynomial terms: $r^4, r^6, \dots$ for `conic_asphere`; $r^3, r^4, r^5, \dots$ for `general_asphere` |
| `asphere_k` | No | `[]` | Chord coefficients $K_1 \dots K_6$ (required for `leica_chord_asphere`) |
| `micro_ripple_nm` | No | `0.0` | Concentric asphere machining ripple amplitude in nm (PV) |
| `micro_ripple_period_mm` | No | `0.7` | Concentric ripple period in mm |
| `comment` | No | `""` | Free-text note |

Include exactly one `stop` surface with `radius: 0` and `n: 1`. Omitting `semi_diameter` estimates clear apertures from the ray envelope, which does not clip off-axis rays and yields weaker vignetting than the real lens.

### Validation

Check the prescription before baking:

```sh
uv run --no-project --with numpy --with scipy python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --prescription my_lens.json --check
```

This prints EFL, BFL, 35mm-equivalent focal length and f-number, and the checked focus range in a few seconds. Confirm that the focal length and back focus match the patent figures.

### Baking

Trace the PSF rows and assemble the `.lenspack` bundle:

```sh
uv run --no-project --with numpy --with scipy python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --prescription my_lens.json --out tmp/custom --grid-res 624 --workers 4 --low-priority --write-packs
```

The total row count is `3 focus distances × f-stop count × CoC axis length`. With the default 19-point CoC axis, a lens faster than 35mm-equivalent F1.95 has 285 rows; slower lenses have 114–228 rows depending on equivalent max f-number.

At `--grid-res 624`, one row takes 25–31 seconds in a single CPU process. Set parallelism with `--workers`; 8 workers finish 285 rows in about 22 minutes. `--low-priority` lowers worker priority on Windows.

Finished rows are cached as `.npz` files under `tmp/custom/parts/`. If a run stops early, re-running the same command with the same `--out`, prescription, `--grid-res`, and `--backend` skips valid cached rows and resumes automatically. Editing the prescription or baking settings invalidates old cache rows. Pass `--overwrite` to rebake every row.

If you edit only `brand`, `accent_color`, or `format` while the cached `.npz` rows remain in `parts/`, re-run `bake_hc_lenspacks.py` with `--write-packs` and the same `--out`, `--grid-res`, and `--backend` without `--overwrite` to rebuild the `.lenspack` without rebaking PSF rows.

When baking completes, the bundle is written to `tmp/custom/<id>.lenspack/`.

### Packaging

Pack one or more `.lenspack` directories into an Apple Archive (`.aar`). This works on both Windows and macOS:

```sh
uv run --no-project --with lzfse==0.4.2.post1 python ios/Scripts/make_lens_archive.py tmp/custom/<id>.lenspack --out tmp/custom/lenspacks_<name>.aar
```

The output filename must start with `lenspacks`. Pass multiple `.lenspack` paths to combine several lenses into one `.aar`. The script fails if the output file already exists, so remove the old archive or pick a new name before repacking.

### Import

1. Copy `lenspacks_<name>.aar` into the iPhone Files app (for example via iCloud Drive).
2. Open a photo in SOLBE, go to Lens Studio, and tap **Import Lens Data** to select the `.aar` file.

Custom lenses install alongside the three bundled Hasselblad HC lenses; only packs with a matching `id` are replaced. The lens list sorts bundled and custom lenses together by 35mm-equivalent focal length.

## LaMa

Use [LaMa.mlpackage.zip](https://huggingface.co/mlboydaisuke/LaMa-CoreML/tree/main) by john-rocky. Check `shasum -a 256 LaMa.mlpackage.zip` against the [source record](THIRD_PARTY_NOTICES.md#lama) before extracting it. On Apple silicon with Python 3.12, coremltools, Pillow and NumPy, use the FP16 output, not the experimental W8 variant.

```sh
mkdir -p work/compiled work/archives
ditto -x -k LaMa.mlpackage.zip work
python3 depth_generator/optical_sim/scripts/convert_lama_fp16.py work/LaMa.mlpackage work/lama
cp -R work/lama/lama_fp16.mlpackage work/lama_w1.mlpackage
xcrun coremlcompiler compile work/lama_w1.mlpackage work/compiled
bash ios/Scripts/make_model_archive.sh work/compiled/lama_w1.mlmodelc work/archives
```

Include [Apache 2.0](APACHE-2.0.txt) and the [modification notice](THIRD_PARTY_NOTICES.md#lama) with the LaMa archive.

## Depth Pro 2 research protocol

**Restricted to non-commercial scientific research and academic development.** The same terms apply to converted models ([Apple's model terms](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL)).

### Colab build

No GPU is required. Use a high-RAM runtime. If you run the scripts locally, adjust the paths to match your machine.

1. Start a fresh Colab runtime. Do not reuse slot files from an earlier run.
2. Place these four files directly under `/content/`:
   - `depth_generator/optical_sim/scripts/colab_export_s512.py`
   - `depth_generator/optical_sim/scripts/colab_export_h2048_2560_w8.py`
   - `depth_generator/optical_sim/scripts/rewrite_h_fp16attn.py`
   - `ios/Scripts/make_lens_archive.py`
3. Run this cell. The first script clones Apple's repository and installs its package along with coremltools 9.0. Record the printed commit hash. S contains five FP16 preview functions. H+ contains ten W8A16 functions across two resolutions and runs the rewrite script automatically.

```bash
%%bash
set -eu
cd /content
python -m pip install lzfse==0.4.2.post1
python colab_export_s512.py --aar
git -C ml-depth-pro-2 rev-parse HEAD
python colab_export_h2048_2560_w8.py --aar
ls -lh depthpro2-s_w1.aar depthpro2-h_t2_w8.aar
```

4. Download `depthpro2-s_w1.aar` and `depthpro2-h_t2_w8.aar` and save them to Files on your iPhone.
5. Import both archives from the lens screen in the app. SOLBE compiles each model on the iPhone. H+ has roughly 870 MB of weights, and both the extracted package and the compiled output sit on disk during import, so keep enough free storage available.

The lens data and LaMa archive are separate dependencies.

### Local packaging

To pack an existing `.mlpackage` into a `.aar` on Windows, macOS, or Linux:

```sh
uv run --no-project --with lzfse==0.4.2.post1 python ios/Scripts/make_lens_archive.py work/depthpro2-s_w1.mlpackage --out work/depthpro2-s_w1.aar
```

Use `depthpro2-h_t2_w8.aar` for H+ and `lama_w1.aar` for LaMa.

### Mac precompilation

Omitting `--aar` writes tar files instead. Move them to `work/` on a Mac, compile each package, and wrap the compiled output.

```sh
set -eu
mkdir -p work/compiled work/archives
tar -xf work/depthpro2-s_w1.mlpackage.tar -C work
tar -xf work/depthpro2-h_2048_2560_w8.mlpackage.tar -C work
for name in depthpro2-s_w1 depthpro2-h_t2_w8; do
    xcrun coremlcompiler compile "work/$name.mlpackage" work/compiled
    bash ios/Scripts/make_model_archive.sh "work/compiled/$name.mlmodelc" work/archives
done
```
