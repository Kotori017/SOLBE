# 追加の Apple Archive

[English](ARCHIVES.md)

これらは Android のライブラリではなく Apple Archive です。macOS 上で Xcode のコマンドラインツールと `aa` コマンドを使い、プロジェクトルートに新しい作業用ディレクトリを作って進めます。アーカイブ作成スクリプトは、作ったアーカイブを一時ディレクトリに展開して元の内容と照合します。生成したモデルやアーカイブはバージョン管理の外に置いてください。

## レンズデータ

Python 3.11 以上、NumPy、SciPy が入った環境で CPU 用の生成スクリプトを実行します。中間データ（行ごとのファイル）が入る空き容量を確保しておいてください。アーカイブに含めるのは、最終的にできる 3 つの `.lenspack` ディレクトリだけです。

```sh
mkdir -p work/lenspacks_hc3 work/archives
python3 depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --out work/rows --grid-res 624 --workers 4 --write-packs
cp -R work/rows/*.lenspack work/lenspacks_hc3/
bash ios/Scripts/make_model_archive.sh work/lenspacks_hc3 work/archives
```

## LaMa

john-rocky による [LaMa.mlpackage.zip](https://huggingface.co/mlboydaisuke/LaMa-CoreML/tree/main) を使います。展開する前に `shasum -a 256 LaMa.mlpackage.zip` を実行し、[取得元の記録](THIRD_PARTY_NOTICES.md#lama)と一致することを確認してください。Apple シリコンの Mac で Python 3.12、coremltools、Pillow、NumPy を使って変換し、実験的な W8 版ではなく FP16 の出力を使います。

```sh
mkdir -p work/compiled work/archives
ditto -x -k LaMa.mlpackage.zip work
python3 depth_generator/optical_sim/scripts/convert_lama_fp16.py work/LaMa.mlpackage work/lama
cp -R work/lama/lama_fp16.mlpackage work/lama_w1.mlpackage
xcrun coremlcompiler compile work/lama_w1.mlpackage work/compiled
bash ios/Scripts/make_model_archive.sh work/compiled/lama_w1.mlmodelc work/archives
```

LaMa のアーカイブを扱う際は、[Apache 2.0](APACHE-2.0.txt) と[改変に関する記載](THIRD_PARTY_NOTICES.md#lama)を添えてください。

## Depth Pro 2 の研究用再現手順

**非商用の科学研究・学術開発に限定されます**。アクセスや変換を行う前に、Apple の[モデル利用規約](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL)を確認してください。変換後のモデルにも同じ制限が適用されます。ここは条件を満たす研究者向けの再現手順の記録であり、重みは配布していません。**この Colab 手順は今回のリリースで通して実行していません**。スクリプトは上流リポジトリの既定ブランチを取得するため、API や依存関係の互換性が変わることがあります。

1. 新しい非公開の Colab ランタイムを用意し、`depth_generator/optical_sim/scripts/` にある `colab_export_s512.py`、`colab_export_h2048_2560_w8.py`、`rewrite_h_fp16attn.py` をまとめて `/content/` 直下に置きます。別の実行で作られたスロットファイルは使い回さないでください。
2. 次のセルを 1 つ実行します。最初のスクリプトが Apple のリポジトリを clone し、パッケージと coremltools 9.0 を入れます。ランタイムとモデルへのアクセスがライセンス条件を満たす場合だけ進めてください。上流のリビジョン（コミットハッシュ）は控えておきます。S はプレビュー用の FP16 関数を 5 つ持ち、H は 2 段階の解像度にわたる W8A16 関数を 10 個持ちます。H 用のスクリプトは書き換えスクリプトも自動で呼び出します。

```bash
%%bash
set -eu
cd /content
python colab_export_s512.py
git -C ml-depth-pro-2 rev-parse HEAD
python colab_export_h2048_2560_w8.py
ls -lh depthpro2-s_w1.mlpackage.tar depthpro2-h_2048_2560_w8.mlpackage.tar
```

3. 許可された研究をローカルで行う場合は、作成した 2 つの非公開 tar ファイルを Mac の `work/` へ移します。重み、tar ファイル、コンパイル済みモデル、深度アーカイブはいずれも公開しないでください。各パッケージをコンパイルし、出力されたディレクトリの中身をアーカイブにします。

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

4. アーカイブは非公開のまま保管してください。アプリのレンズ画面で、プレビュー用の S と書き出し用の H+ の両方のアーカイブを「ファイル」から取り込みます。レンズデータと LaMa のアーカイブは別途必要です。
