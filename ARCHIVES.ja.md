# 追加の Apple Archive

[English](ARCHIVES.md)

これらは Android のライブラリではなく Apple Archive です。自作レンズと Depth Pro 2 は Windows や Colab でも作成できます。Mac が必要なのは、付属レンズデータと LaMa を `make_model_archive.sh` で梱包する手順と、Mac での事前コンパイルだけです。生成したモデルやアーカイブはバージョン管理の外に置いてください。

## レンズデータ

Python 3.11 以上、NumPy、SciPy が入った環境で CPU 用の生成スクリプトを実行します。中間データ（行ごとのファイル）が入る空き容量を確保しておいてください。アーカイブに含めるのは、最終的にできる 3 つの `.lenspack` ディレクトリだけです。

```sh
mkdir -p work/lenspacks_hc3 work/archives
python3 depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --out work/rows --grid-res 624 --workers 4 --write-packs
cp -R work/rows/*.lenspack work/lenspacks_hc3/
bash ios/Scripts/make_model_archive.sh work/lenspacks_hc3 work/archives
```

## 自作レンズ

任意の目標レンズの設計データ（特許の実施例など）から `.lenspack` を生成し、iPhone に取り込めます。他社レンズの処方 JSON はリポジトリに含んでいません。

以下のコマンドはすべてリポジトリのルートで [uv](https://docs.astral.sh/uv/) を使って実行します。

### 処方 JSON

見本は `depth_generator/optical_sim/scripts/example_80.json` です。曲率半径・間隔・有効半径の単位はすべて mm です。

トップレベル項目:

| キー | 必須 | 既定値 | 内容 |
| --- | --- | --- | --- |
| `id` | 必須 | — | 英数字で始まり、英数字・`_`・`-` で 96 文字以内。付属レンズの予約名や Windows 予約語は不可 |
| `focal_length_mm` | 必須 | — | 設計上の焦点距離（mm）。近軸計算の EFL と ±20% 以内で一致する必要あり |
| `max_f_number` | 必須 | — | 開放 F 値 |
| `surfaces` | 必須 | — | 物体側から像面側への面データ配列 |
| `name` | 任意 | `id` と同じ | アプリ上の表示名 |
| `brand` | 任意 | `id` の先頭 18 文字 | カード上段のメーカー名。前後空白を除き 1〜18 文字、制御文字は不可 |
| `accent_color` | 任意 | アプリのアクセントカラー | カード上部の帯の色（`"#RRGGBB"`）。帯だけに反映 |
| `format` | 任意 | `image_circle_radius_mm` から自動 | カード下段のセンサーサイズ名。前後空白を除き 1〜12 文字、制御文字は不可 |
| `patent` | 任意 | 空文字 | 特許番号などの出典メモ |
| `reference_line` | 任意 | `"d"` | 基準波長。`"d"` または `"e"` |
| `image_circle_radius_mm` | 任意 | `21.633` | イメージサークル半径（mm）。既定値は 35mm フルサイズ |
| `min_focus_distance_m` | 任意 | `0.7` | 最短合焦距離（m）。`86` 未満 |
| `near_vertex_limit_m` | 任意 | `min_focus_distance_m` と同じ | 計算時の近距離下限（m）。`min_focus_distance_m` 以下 |
| `aperture_blades` | 任意 | `9` | 絞り羽根枚数（3〜128 の整数） |
| `aperture_blade_curvature` | 任意 | `0.25` | 羽根の丸み（0 で直線、1 で円形） |
| `focus_gaps` | 任意 | `{}` | 繰り出し可変空気間隔。空なら全体繰り出し |
| `coc_positive_axis_mm` | 任意 | 入射瞳径から自動 | 正側の 35mm 換算 CoC 半径配列（mm、昇順・最大 20 点） |

`focus_gaps` のキーは 1 始まりの面番号を文字列で指定します（例: `"10"`）。対象の面は空気間隔（`n = 1`）に限り、無限遠から近距離の順に厚みを 2 点以上並べます。先頭の値は対応する面の `thickness` と一致させ、複数キーがある場合は要素数をそろえます。

レンズカードは上段にメーカー名、中段に `name` と開放 F 値、下段にセンサーサイズ名と 35mm 換算の焦点距離（例: `645 · 51mm`）を表示します。`name` に F 値が含まれるときは中段の F 値を省き、35mm 判では下段を `Full Frame` のみにします。`format` 省略時は `image_circle_radius_mm` から 1-inch・M4/3・APS-C・APS-H・Full Frame・44×33・645・6×6・6×7・6×9・4×5・8×10 を自動で割り当て、該当しなければイメージサークルの直径（例: `⌀60mm`）を出します。

`surfaces` の各面:

| キー | 必須 | 既定値 | 内容 |
| --- | --- | --- | --- |
| `type` | 必須 | — | `sphere`、`stop`、`conic_asphere`、`general_asphere`、`leica_chord_asphere` |
| `radius` | 必須 | — | 曲率半径（mm）。平面は `0` |
| `thickness` | 必須 | — | 次の面までの間隔（mm、0 以上） |
| `n` | 必須 | — | 基準波長での屈折率（空気は `1`、1〜4） |
| `v` | 必須 | — | アッベ数（空気は `0`、ガラスは `10` 以上） |
| `id` | 任意 | 1 始まりの連番 | 面番号。指定する場合は 1 始まりの連番に合わせる |
| `semi_diameter` | 任意 | 光線から自動推定 | 有効半径（mm） |
| `conic` | 任意 | `0.0` | 非球面の円錐定数 $k$ |
| `asphere_a` | 任意 | `[]` | 非球面係数。`conic_asphere` は $r^4, r^6, \dots$、`general_asphere` は $r^3, r^4, r^5, \dots$ |
| `asphere_k` | 任意 | `[]` | `leica_chord_asphere` 用の係数 $K_1 \dots K_6$（同型では必須） |
| `micro_ripple_nm` | 任意 | `0.0` | 非球面加工の同心円うねり振幅（nm、PV） |
| `micro_ripple_period_mm` | 任意 | `0.7` | 同心円うねりの周期（mm） |
| `comment` | 任意 | 空文字 | メモ |

`stop` は 1 面だけ入れ、`radius: 0`・`n: 1` にします。`semi_diameter` を省くと光線の通る範囲から自動推定しますが、周辺光線を遮らないため口径食は実物より弱く出ます。

### 確認

計算前に `--check` で処方を検証します。

```sh
uv run --no-project --with numpy --with scipy python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --prescription my_lens.json --check
```

EFL、BFL、35mm 換算の焦点距離と F 値、合焦確認範囲などが数秒で表示されます。焦点距離やバックフォーカスが特許の値と合うかここで確認します。

### 計算

PSF を計算し、`.lenspack` を組み立てます。

```sh
uv run --no-project --with numpy --with scipy python depth_generator/optical_sim/scripts/bake_hc_lenspacks.py --prescription my_lens.json --out tmp/custom --grid-res 624 --workers 4 --low-priority --write-packs
```

計算する行数は `3 合焦距離 × F 値段数 × CoC 軸点数` です。既定の CoC 軸 19 点では、35mm 換算の開放 F 値が F1.95 未満なら 285 行、それ以外は開放 F 値に応じて 114〜228 行になります。

PC の 1 プロセス・`--grid-res 624` で 1 行 25〜31 秒かかります。`--workers` で並列数を指定でき、8 並列なら 285 行で約 22 分です。`--low-priority` は Windows でワーカーの優先度を下げます。

完了した行は `tmp/custom/parts/` に `.npz` で保存されます。途中で止めても、同じ `--out`・処方・`--grid-res`・`--backend` で再実行すれば完了済みの行を飛ばして再開します。処方や設定を変えた場合は自動で再計算します。全行をやり直すときは `--overwrite` を付けます。

`brand`・`accent_color`・`format` だけを変えた場合は、`parts/` に完了済みの `.npz` が残っていれば、`--overwrite` を付けずに同じ `--out`・`--grid-res`・`--backend` と `--write-packs` で `bake_hc_lenspacks.py` を再実行するだけで、PSF を計算し直さず `.lenspack` を作り直せます。

完了すると `tmp/custom/<id>.lenspack/` が出力されます。

### 梱包

`.lenspack` を Apple Archive（`.aar`）に梱包します。Windows・macOS のどちらでも実行できます。

```sh
uv run --no-project --with lzfse==0.4.2.post1 python ios/Scripts/make_lens_archive.py tmp/custom/<id>.lenspack --out tmp/custom/lenspacks_<名前>.aar
```

出力ファイル名は `lenspacks` で始める必要があります。複数の `.lenspack` を並べて 1 つの `.aar` にまとめることもできます。同名の出力ファイルが既にあるとエラーになるため、作り直すときは先に消すか別名にします。

### 取り込み

1. 作った `lenspacks_<名前>.aar` を iPhone の「ファイル」アプリ（iCloud Drive など）に置きます。
2. SOLBE で写真を 1 枚読み込み、レンズ画面の「レンズデータを取り込む」から `.aar` を選びます。

付属の Hasselblad HC 3 本を残したまま追加でき、同じ `id` のデータだけ上書きされます。アプリの一覧では付属レンズと自作レンズが 35mm 換算の焦点距離順に並びます。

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

**非商用の科学研究・学術開発に限定されます**。変換後のモデルも同じ条件です（[Apple のモデル利用規約](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL)）。

### Colab での作成

GPU は不要です。ハイメモリのランタイムを推奨します。手元のマシンで実行する場合はパスを置き換えてください。

1. 新しい Colab ランタイムを用意します。別の実行で作られたスロットファイルは使い回しません。
2. 次の 4 ファイルを `/content/` 直下に置きます。
   - `depth_generator/optical_sim/scripts/colab_export_s512.py`
   - `depth_generator/optical_sim/scripts/colab_export_h2048_2560_w8.py`
   - `depth_generator/optical_sim/scripts/rewrite_h_fp16attn.py`
   - `ios/Scripts/make_lens_archive.py`
3. 次のセルを実行します。最初のスクリプトが Apple のリポジトリを clone し、パッケージと coremltools 9.0 を入れます。出力されたコミットハッシュを控えておきます。S はプレビュー用の FP16 関数を 5 つ、H+ は 2 段階の解像度にわたる W8A16 関数を 10 個持ちます。H+ のスクリプトは書き換えスクリプトも自動で呼び出します。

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

4. 生成された `depthpro2-s_w1.aar` と `depthpro2-h_t2_w8.aar` をダウンロードし、iPhone の「ファイル」に置きます。
5. アプリのレンズ画面で両方のアーカイブを取り込みます。モデルは iPhone 内でコンパイルされます。H+ は重みが約 870 MB あり、取り込み中は展開済みパッケージとコンパイル後のモデルが一時的に両方入るため、空き容量を確保しておいてください。

レンズデータと LaMa のアーカイブは別途必要です。

### 手元のパッケージの梱包

手元にある `.mlpackage` を `.aar` に梱包するコマンドです。Windows、Mac、Linux のいずれでも同じ手順で動きます。

```sh
uv run --no-project --with lzfse==0.4.2.post1 python ios/Scripts/make_lens_archive.py work/depthpro2-s_w1.mlpackage --out work/depthpro2-s_w1.aar
```

出力ファイル名は H+ なら `depthpro2-h_t2_w8.aar`、LaMa なら `lama_w1.aar` にします。

### Mac での事前コンパイル

`--aar` を外して Colab のスクリプトを実行すると tar が出力されます。Mac の `work/` へ移し、コンパイルしてから梱包します。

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
