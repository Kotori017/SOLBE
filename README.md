<img src="icon.png" width="128" alt="SOLBE icon">

# SOLBE

[日本語](README.ja.md)

Simulated Optics, Lens Bokeh & Emulsion

An iOS app that adds large-aperture lens bokeh to smartphone photos and computes the color and grain of shooting them on film and printing on paper.

The film engine is a Swift and Metal port of [spektrafilm](https://github.com/andreavolpato/spektrafilm) with custom grain and scanner models. Film simulation works with just the IPA. Bokeh needs four additional files.

## Additional files

Load a photo first, open the lens screen, and import each archive from Files. Exporting with bokeh needs all four:

- `lenspacks_hc3.aar` (on Releases): Hasselblad HC 50 II, 80 and 150 lens data
- `lama_w1.aar` (on Releases): LaMa background inpainting model used during export
- `depthpro2-s_w1.aar` (not distributed, non-commercial research only): Depth Pro 2 S for 512 px preview
- `depthpro2-h_t2_w8.aar` (not distributed, non-commercial research only): Depth Pro 2 H+ for 2048 or 2560 px export

Conversion and packaging steps for Depth Pro 2 are in [ARCHIVES.md](ARCHIVES.md).

## Input

DNGs from [Adobe Project Indigo](https://research.adobe.com/articles/indigo/indigo.html) work best:

- Merged from multiple frames and saved as pre-demosaic Bayer RAW.
- Indigo stacks underexposed frames, so highlights clip less than in single-shot DNGs. Negative film highlights are hard to reproduce from a clipped input.

ProRAW, standard DNG, HEIC, JPEG, PNG, and TIFF also open.

## Pipeline

### RAW

RAW files are decoded into linear RGB with Apple's `CIRAWFilter`. Both `sharpnessAmount` and `detailAmount` are set to 0 so film grain does not sit on top of digital sharpening.

### Bokeh

Bokeh runs in linear light before the film stage, so grain lands on top of the blur.

Depth Pro 2 estimates the depth map, and the tap point and f-number set the per-pixel circle of confusion. PSFs are precomputed by ray tracing the patent prescriptions for the HC 50 II, 80, and 150 across 7 wavelengths (440–670 nm) and 8 field heights. Values missing from the patents, such as focal-length scaling, element clear apertures, and the HC 150 stop position, are estimated from published specs and relative illumination data.

Blurring the foreground exposes background that was hidden behind it. Exports fill it in with LaMa, composite foreground and background separately, then combine them.

### Film

1. RGB is upsampled to a spectrum with Hanatos 2025 or Mallett 2019, then weighted by each emulsion layer's spectral sensitivity to get exposure.
2. In-emulsion scatter and multi-bounce halation off the film base are added.
3. Characteristic curves map exposure to dye density. DIR coupler inhibition is computed within each layer, between layers, and as it diffuses into nearby areas.
4. Dye clouds are placed one by one on the film plane and integrated over each pixel to form grain. Previews use a Gaussian approximation instead. Granularity is matched to datasheet 48 µm RMS figures. For Kodak still negatives without a published RMS value, it is estimated from Print Grain Index (PGI) or push-processing shifts.

### Print and scan

Negatives are printed on paper by default and can be switched to direct scanning. Reversal stocks are always scanned directly.

For prints, enlarger light passes through the negative (orange mask included), and exposure and development run again using the paper's spectral sensitivity and curves.

For direct scans, choose a Noritsu HS-1800, Fujifilm SP-3000, Hasselblad Flextight X5, or drum scanner profile. These are estimated from published specs and sample scans.

## Install

SOLBE requires an iPhone running iOS 26 or newer. Bokeh is meant for models with GPU Neural Accelerators and at least 12 GB of memory, such as iPhone 17 Pro and iPhone Air. Tested on iPhone 17 Pro only. If exports crash, turn on **Memory Safety Limit** on the export screen.

The IPA and distributable archives are on the [Releases](https://github.com/shibten/SOLBE/releases) page. The IPA is ad hoc signed, so sign it with your own Apple ID or certificate before installing.

Sideloading notes:

- With SideStore 0.7.0 and a free Apple ID, the Increased Memory Limit entitlement can get dropped, capping memory at around 3.3 GB and causing export crashes. Installing the same IPA with iloader fixed this in testing ([SideStore #1616](https://github.com/SideStore/SideStore/issues/1616)).
- In LiveContainer, enable "Fix File Picker" in SOLBE's app-specific settings before importing files. The memory limit follows how LiveContainer itself is signed, not SOLBE's entitlement.

## Build

Requires a Mac with Xcode 27+ (iOS 27 SDK), Metal Toolchain, Python 3.10+, and an iPhone running iOS 26+. The Swift packages and film tables are included in this repo, so building the app does not require the Python film engine or any model downloads.

- The app starts in `ios/SOLBEApp/SOLBEApp.swift`.
- `ios/Packages/SpektrafilmCore` is a Swift port of spektrafilm for film development.
- `OpticalBokehKit` renders lens bokeh.
- `depth_generator/optical_sim` contains lens data and conversion scripts.

1. From the repo root, run `xcodebuild -downloadComponent MetalToolchain` if Metal Toolchain is not installed yet.
2. Set a unique `PRODUCT_BUNDLE_IDENTIFIER` in `ios/Scripts/generate_xcodeproj.py`, run `python3 ios/Scripts/generate_xcodeproj.py`, and open `ios/SOLBE.xcodeproj`.
3. Under Signing & Capabilities for the SOLBE target, pick your development team, use a provisioning profile that includes Increased Memory Limit, and run on your iPhone.
4. To build an arm64 Release IPA, run `bash ios/Scripts/build_ipa.sh`. This regenerates the project, overwrites `ios/build`, and outputs an ad hoc signed `ios/build/SOLBE.ipa`. Re-sign it with your own certificate and profile before installing.

Release IPAs are built from the release tag and attached automatically by the [release workflow](.github/workflows/release.yml).

## Known issues

Blur size comes from Depth Pro 2's distance estimates, so depth errors turn directly into blur errors. On export, depth runs at 2048 px on the long side by default, or 2560 px. That is coarse next to a 12 or 48 MP photo, and thin edges like hair, branches, and fences are a weak spot.

Where foreground and background light mix on an edge pixel, the depth model still outputs a single distance, often somewhere in between. If foreground and background aren't separated cleanly, the original edge shape stays visible even when the surroundings blur.

Blur already produced by the iPhone lens is only subtracted in size, using the difference of squared radii, before adding the HC lens blur. Its shape isn't cancelled out. A residual kernel to cancel the shape was tried, but not adopted. Redrawing highlight bokeh on export only covers areas behind the focus plane; foreground highlights aren't redrawn.

Three RGB values don't uniquely determine a spectrum, so saturated colors are more prone to error. A path that computes each layer's exposure directly from sensor values has been prototyped, but isn't in the app. DIR coupler inhibition strength is an estimate, and the same values are used across all negative stocks.

## Licenses

SOLBE is an unofficial [GPLv3](LICENSE) app based on [spektrafilm by Andrea Volpato](https://github.com/andreavolpato/spektrafilm). The film and paper profiles and derived LUTs are licensed under [CC BY-SA 4.0](SPEKTRAFILM_LICENSE.txt). See [CHANGELOG.txt](CHANGELOG.txt) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for details. All trademarks belong to their respective owners; SOLBE is not affiliated with them.

[LaMa](https://github.com/advimman/lama) and [its Core ML conversion by john-rocky (Daisuke Majima)](https://huggingface.co/mlboydaisuke/LaMa-CoreML) are under [Apache 2.0](APACHE-2.0.txt). SOLBE converts the model to FP16 with 63 tensors kept in FP32, compiles it, and packages it as an Apple Archive ([source ZIP and checksum](THIRD_PARTY_NOTICES.md#lama)).
