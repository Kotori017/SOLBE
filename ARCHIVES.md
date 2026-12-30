# Optional Apple Archives

[日本語](ARCHIVES.ja.md)

These are Apple Archives, not Android libraries. Work in a fresh directory at the project root with Xcode's command line tools and `aa` on macOS. The archive script extracts to a temporary directory and compares the result with the input. Keep generated models and archives outside version control.

## Lens data

With Python 3.11+, NumPy and SciPy installed, run the CPU baker. Allow space for intermediate rows. Only the three resulting lenspack directories belong in the archive.

```sh
mkdir -p work/lenspacks_hc3 work/archives
python3 depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --out work/rows --grid-res 624 --workers 4 --write-packs
cp -R work/rows/*.lenspack work/lenspacks_hc3/
bash ios/Scripts/make_model_archive.sh work/lenspacks_hc3 work/archives
```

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

**Restricted to non-commercial scientific research and academic development.** Review Apple's [model terms](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL) before any access or conversion. The same limits apply to converted models. This is a reproducibility record for eligible researchers. No weights are provided. **This Colab sequence was not run for this release.** The scripts fetch the upstream default branch, so API and dependency compatibility may change.

1. In a fresh private Colab runtime, place `colab_export_s512.py`, `colab_export_h2048_2560_w8.py` and `rewrite_h_fp16attn.py` from `depth_generator/optical_sim/scripts/` together under `/content/`. Do not reuse slot files from another run.
2. Run this single shell cell. The first script clones Apple's repository and installs its package and coremltools 9.0. Only proceed if the runtime and model access comply with the license. Record the upstream revision. S has five FP16 preview functions. H has ten W8A16 functions across two resolutions and automatically invokes the rewrite script.

```bash
%%bash
set -eu
cd /content
python colab_export_s512.py
git -C ml-depth-pro-2 rev-parse HEAD
python colab_export_h2048_2560_w8.py
ls -lh depthpro2-s_w1.mlpackage.tar depthpro2-h_2048_2560_w8.mlpackage.tar
```

3. For authorized local research, transfer those two private tar files to `work/` on the Mac. Do not publish weights, tar files, compiled models or depth archives. Compile the packages and wrap the contents of each compiled directory.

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

4. Keep the archives private. In the app's lens controls, import both the S and H+ archives from Files for preview and export. The lens data and LaMa archive are separate dependencies.
