<img src="icon.png" width="128" alt="SOLBE icon">

# SOLBE

[日本語](README.ja.md) · [shibten / SOLBE](https://github.com/shibten/SOLBE)

SOLBE is an iOS app that simulates how an iPhone photo would look if shot on film and printed, computing color from film spectral sensitivities and dye densities and bokeh from Hasselblad HC optical designs. The name stands for Simulated Optics, Lens Bokeh & Emulsion.

The film pipeline is a Swift and Metal port of [spektrafilm](https://github.com/andreavolpato/spektrafilm), with custom grain and scanner models. Film simulation runs with just the IPA. Bokeh requires both Apple Depth Pro 2 S and H+, which are not distributed (converted or otherwise) because their [license](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL) restricts use to non-commercial research. Other depth models are not supported.

## Why Indigo RAW works best

DNGs from [Adobe Project Indigo](https://research.adobe.com/articles/indigo/indigo.html) merge multiple frames for low noise while staying Bayer RAW before demosaicing, so the full development pipeline can run from scratch.

Highlight headroom matters too. Negative film holds detail well into bright highlights, and clipped inputs starve the upper end of the characteristic curve. Indigo's stack of underexposed frames retains bright tones better than single-frame DNGs. ProRAW and other DNGs, HEIC, JPEG, PNG, and TIFF also open.

## What happens inside

### RAW development

RAW files are decoded with Apple's `CIRAWFilter` into linear RGB (Display P3 on the GPU export and DNG-profiled paths, BT.2020 on the unprofiled preview/CPU path). `sharpnessAmount` and `detailAmount` are set to 0 so grain is not layered over digitally sharpened edges.

### Bokeh

Lens blur runs in linear light before the film stage, so grain lands on top of the bokeh.

Depth Pro 2 produces the depth map, and the tap point plus f-number set the circle of confusion per pixel. PSFs are precomputed by ray tracing the patent prescriptions corresponding to the HC 50 II, 80, and 150 across 7 wavelengths (440–670 nm) and 8 field heights. Values absent from the patents, such as focal-length scaling, element clear apertures (fitted to Hasselblad's published relative illumination curves), and the HC 150 stop position, are estimated from published specs.

Blurring the foreground exposes occluded background behind it. On export, LaMa inpaints those hidden regions; background layers up to the focus plane are composited back to front, foreground layers front to back by transmittance consumption, and the foreground is then combined over the background. Fine hair and branches can still show artifacts where the inpainted fill misses.

### Film

1. RGB is upsampled to a spectrum via Hanatos 2025 (or Mallett 2019) and weighted by each emulsion layer's spectral sensitivity to get exposure.
2. In-emulsion light scatter and multi-bounce halation reflected off the film base are added.
3. Exposure is mapped through the characteristic curves to dye density, with spatially diffused DIR coupler inhibition within and between layers. Inhibition strength is currently shared across all negative stocks.
4. On export, dye clouds are placed individually on the film plane and integrated over each pixel's area (preview uses a single-pass Gaussian proxy). Granularity is calibrated to datasheet 48 µm RMS figures (or digitized Status M curves for cinema stocks); for Kodak still negatives without a published RMS value, it is estimated from published Print Grain Index (PGI) values or push-processing shifts.

### Print and scan

Negatives default to the print path: enlarger light passes through the negative (including its orange mask), and exposure and development are computed again with the paper's spectral sensitivity and curves.

For direct film scans (optional for negatives, always on for reversal stocks), you can pick from four scanner models based on the Noritsu HS-1800, Fujifilm SP-3000, Hasselblad Flextight X5, and a drum scanner. Their profiles are estimated from published specs and sample scans rather than measured from hardware. On the print path the scanner is bypassed by default, though its optical blur and unsharp mask can still be enabled.

## Install

SOLBE requires an iPhone running iOS 26 or newer. Bokeh is meant for models with GPU Neural Accelerators and at least 12 GB of memory, such as iPhone 17 Pro and iPhone Air. Tested on iPhone 17 Pro only. If exports crash, turn on **Memory Safety Limit** on the export screen.

The IPA and distributable archives are on the [Releases](https://github.com/shibten/SOLBE/releases) page. The IPA is ad hoc signed, so sign it with your own Apple ID or certificate before installing.

Sideloading notes:

- With SideStore 0.7.0 and a free Apple ID, the Increased Memory Limit entitlement can get dropped, capping memory at around 3.3 GB and causing export crashes. Installing the same IPA with iloader fixed this in testing ([SideStore #1616](https://github.com/SideStore/SideStore/issues/1616)).
- In LiveContainer, enable "Fix File Picker" in SOLBE's app-specific settings before importing files. The memory limit follows how LiveContainer itself is signed, not SOLBE's entitlement.

The `.aar` files used by the lens screen are Apple Archives, not Android libraries. Open a photo first, open the lens screen, and import each archive from Files. Exporting with bokeh needs all four:

- `lenspacks_hc3.aar` (on Releases): Hasselblad HC 50 II, 80 and 150 lens data
- `lama_w1.aar` (on Releases): LaMa background inpainting model used during export
- `depthpro2-s_w1.aar` (not distributed, non-commercial research only): Depth Pro 2 S for 512 px preview
- `depthpro2-h_t2_w8.aar` (not distributed, non-commercial research only): Depth Pro 2 H+ for 2048 or 2560 px export

Conversion and packaging notes for eligible researchers are in [ARCHIVES.md](ARCHIVES.md).

## Build from source

Requires a Mac with Xcode 27+ (iOS 27 SDK), Metal Toolchain, Python 3.10+, and an iPhone running iOS 26+. The Swift packages and film tables are included in this repo, so building the app does not require the Python film engine or any model downloads.

- The app starts in `ios/SOLBEApp/SOLBEApp.swift`.
- `ios/Packages/SpektrafilmCore` is a Swift port of spektrafilm for film development.
- `OpticalBokehKit` renders lens bokeh.
- `depth_generator/optical_sim` contains lens data and conversion scripts.

1. From the repo root, run `xcodebuild -downloadComponent MetalToolchain` if Metal Toolchain is not installed yet.
2. Set a unique `PRODUCT_BUNDLE_IDENTIFIER` in `ios/Scripts/generate_xcodeproj.py`, run `python3 ios/Scripts/generate_xcodeproj.py`, and open `ios/SOLBE.xcodeproj`.
3. Under Signing & Capabilities for the SOLBE target, pick your development team, use a provisioning profile that includes Increased Memory Limit, and run on your iPhone.
4. To build an arm64 Release IPA, run `bash ios/Scripts/build_ipa.sh`. This regenerates the project, overwrites `ios/build`, and outputs an ad hoc signed `ios/build/SOLBE.ipa` that you will need to re-sign with your own certificate and profile to install.

Release IPAs are built from the release tag and attached automatically by the [release workflow](.github/workflows/release.yml).

## Credits and licenses

SOLBE by shibten is an unofficial [GPLv3](LICENSE) app based on [spektrafilm by Andrea Volpato](https://github.com/andreavolpato/spektrafilm). The film and paper profiles and derived LUTs are licensed under [CC BY-SA 4.0](SPEKTRAFILM_LICENSE.txt). See [CHANGELOG.txt](CHANGELOG.txt) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for details. All trademarks belong to their respective owners; SOLBE is not affiliated with them.

[LaMa](https://github.com/advimman/lama) and [its Core ML conversion by john-rocky (Daisuke Majima)](https://huggingface.co/mlboydaisuke/LaMa-CoreML) are under [Apache 2.0](APACHE-2.0.txt). SOLBE converts the model to FP16 with 63 tensors kept in FP32, compiles it, and packages it as an Apple Archive ([source ZIP and checksum](THIRD_PARTY_NOTICES.md#lama)).
