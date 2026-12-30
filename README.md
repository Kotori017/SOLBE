<img src="icon.png" width="128" alt="SOLBE icon">

# SOLBE

[日本語](README.ja.md) · [shibten / SOLBE](https://github.com/shibten/SOLBE)

SOLBE (Simulated Optics, Lens Bokeh & Emulsion) is an iPhone app for film simulation and single-photo lens bokeh.

You can use the film workflow on its own without any extra files. Open a RAW or standard photo, pick a film and paper profile, adjust exposure and print settings, and export. **Import → Test Chart** also gives you color patches and a gray ramp to try things out.

For lens blur, tap where you want to focus and change the aperture to adjust foreground and background defocus. Bokeh requires both Apple Depth Pro 2 S and H+. Under the [Apple Machine Learning Research Model license](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL), those weights and converted models are restricted to non-commercial scientific research and academic development, so SOLBE does not distribute them and does not support other depth models.

## Recommended input

I recommend RAW (DNG) files from [Adobe Project Indigo](https://research.adobe.com/articles/indigo/indigo.html). The main reason is that they are merged from multiple frames yet still saved as Bayer RAW, before demosaicing. You get low noise without color interpolation already baked in.

Negative film holds a lot of highlight detail, which is hard to reproduce once the input has clipped. Single-frame DNGs clip more easily. Indigo merges several underexposed frames, so more of the highlights survive.

ProRAW and other DNG files also work, as do HEIC, JPEG, PNG, and TIFF.

## How it works

1. Load the photo. RAW files are developed with sharpening and detail enhancement turned off.
2. If bokeh is on, estimate depth from the photo and render lens blur for the chosen focus point and aperture.
3. Simulate film exposure and development, including halation and grain.
4. Finish as a paper print or a film scan, then export.

Bokeh comes before film, so blurred areas get film grain too.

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
