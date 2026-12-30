<img src="icon.png" width="128" alt="SOLBE のアイコン">

# SOLBE

[English](README.md)

Simulated Optics, Lens Bokeh & Emulsion

スマートフォンの写真に大口径レンズのボケを付け、フィルムで撮って印画紙に焼いた色と粒を計算する iOS アプリです。

フィルム処理は [spektrafilm](https://github.com/andreavolpato/spektrafilm) の Swift / Metal 移植をベースに、粒状とスキャナーを作り替えています。フィルム処理だけなら IPA 単体で動きます。ボケ機能には追加のファイルが 4 つ必要です。

## 追加ファイル

アプリで写真を 1 枚読み込んでからレンズ画面を開き、「ファイル」から取り込みます。ボケ付きで書き出すには次の 4 つがすべて必要です。

- `lenspacks_hc3.aar`（Releases で配布）: Hasselblad HC 50 II・80・150 のレンズデータ
- `lama_w1.aar`（Releases で配布）: 書き出し時の背景補完に使う LaMa モデル
- `depthpro2-s_w1.aar`（非配布・非商用の研究目的限定）: 512 px プレビュー用の Depth Pro 2 S
- `depthpro2-h_t2_w8.aar`（非配布・非商用の研究目的限定）: 2048／2560 px 書き出し用の Depth Pro 2 H+

Depth Pro 2 の変換・梱包手順は [ARCHIVES.ja.md](ARCHIVES.ja.md) にまとめています。

## 入力

[Adobe Project Indigo](https://research.adobe.com/articles/indigo/indigo.html) の DNG が一番向いています。

- マルチフレーム合成かつ、デモザイク前の Bayer RAW のまま保存される
- 暗めに撮った複数枚を重ねるので、シングル DNG より白飛びしにくい。入力が白飛びしていると、ネガのハイライトは再現しにくい

ProRAW や通常の DNG、HEIC、JPEG、PNG、TIFF も開けます。

## 処理

### 現像

RAW は Apple の `CIRAWFilter` でリニア RGB として読み込みます。デジタルのシャープ処理に粒が乗らないよう、`sharpnessAmount` と `detailAmount` は 0 にしています。

### ボケ

フィルムに感光させる前のリニア光でボケを計算するため、ボケの上にも粒が乗ります。

Depth Pro 2 で距離マップを作り、タップした合焦位置と F 値から各画素の錯乱円（CoC）を決めます。PSF は HC 50 II・80・150 に対応する特許設計を 7 波長（440–670 nm）・8 像高で光線追跡し、事前計算しています。特許に載っていない縮尺、各レンズ面の有効径、HC 150 の絞り位置などは公表仕様や周辺光量データから推定しています。

前景をぼかすと、後ろに隠れていた背景が必要になります。書き出しでは LaMa で補完し、前景と背景を別々に合成してから重ねます。

### フィルム

1. Hanatos 2025 や Mallett 2019 の分光アップサンプリングで RGB からスペクトルを近似し、各層の分光感度を掛けて感光量にします。
2. 乳剤内の光散乱と、ベース面で反射する多段ハレーションを足します。
3. 特性曲線で色素濃度に変換します。DIR カプラーの現像抑制は、同じ層、ほかの層、周囲への拡散を計算します。
4. フィルム面に色素の雲を一つずつ置き、画素ごとに積分して粒を作ります。プレビューだけはガウス近似です。粒状度はデータシートの 48 µm RMS に合わせ、RMS 非公表の Kodak スチル用ネガは Print Grain Index（PGI）や増感シフトから推定しています。

### プリントとスキャン

ネガは印画紙へのプリントが既定で、直接スキャンにも切り替えられます。リバーサルは直接スキャンだけです。

プリントでは、オレンジベース込みのネガに引き伸ばし機の光を通し、印画紙の分光感度と特性曲線でもう一度感光・現像を計算します。

直接スキャンでは、Noritsu HS-1800、Fujifilm SP-3000、Hasselblad Flextight X5、ドラムスキャナーから選べます。特性は公表仕様と作例から推定しています。

## インストール

iOS 26 以上の iPhone で動きます。ボケ機能は、GPU に Neural Accelerator があり、メモリが 12 GB 以上の機種（iPhone 17 Pro、iPhone Air など）向けです。動作確認は iPhone 17 Pro だけで行っています。書き出し中に落ちる場合は、書き出し画面で「メモリ保護（解像度上限）」をオンにしてください。

IPA と配布できるアーカイブは [Releases](https://github.com/shibten/SOLBE/releases) に置いてあります。IPA は仮署名なので、自分の Apple ID や証明書で署名して入れてください。

サイドロード時の注意点:

- SideStore 0.7.0 と無料の Apple ID で入れると Increased Memory Limit が外れ、メモリ上限が約 3.3 GB になって書き出し中に落ちることがあります。同じ IPA を iloader で入れると解消することを確認しています（[SideStore #1616](https://github.com/SideStore/SideStore/issues/1616)）。
- LiveContainer で使う場合は、SOLBE の個別設定で「Fix File Picker」をオンにしてください。使えるメモリ上限は SOLBE 側ではなく LiveContainer 本体の署名で決まります。

## ビルド

Mac、Xcode 27 以上（iOS 27 SDK）、Metal Toolchain、Python 3.10 以上、iOS 26 以上の iPhone が必要です。Swift パッケージとフィルム用テーブルはリポジトリに入っているため、ビルド時に Python 版のフィルムエンジンやモデルを取得する必要はありません。

- アプリの入口は `ios/SOLBEApp/SOLBEApp.swift` です。
- `ios/Packages/SpektrafilmCore` はフィルム現像を行う spektrafilm の Swift 移植版です。
- `OpticalBokehKit` はレンズのボケを描画します。
- `depth_generator/optical_sim` にはレンズデータと変換スクリプトがあります。

1. リポジトリのルートで、Metal Toolchain が未導入なら `xcodebuild -downloadComponent MetalToolchain` を実行します。
2. 実機で動かす場合は `ios/Scripts/generate_xcodeproj.py` の `PRODUCT_BUNDLE_IDENTIFIER` を自分の値に変え、`python3 ios/Scripts/generate_xcodeproj.py` を実行して `ios/SOLBE.xcodeproj` を開きます。
3. SOLBE ターゲットの Signing & Capabilities で自分の開発チームを選び、Increased Memory Limit が有効なプロファイルで署名して実機実行します。
4. arm64 の Release 用 IPA を作るときは `bash ios/Scripts/build_ipa.sh` を実行します。プロジェクトを再生成し、`ios/build` の前回の出力を上書きして仮署名の `ios/build/SOLBE.ipa` を作ります。インストール時は自分の証明書とプロファイルで署名し直してください。

リリースの IPA はタグから [リリース用ワークフロー](.github/workflows/release.yml) で自動ビルド・添付しています。

## 課題

ボケの大きさは Depth Pro 2 の距離から決めるため、距離の誤りがそのままボケ量の誤りになります。書き出し時の深度推定は長辺 2048 px（既定）か 2560 px です。12 MP や 48 MP の写真に対して粗く、髪・枝・柵のような細いものの輪郭が苦手です。

前景と背景の光が混ざる輪郭の画素にも、深度モデルは 1 つの距離しか返しません。中間の値になりやすく、前景と背景に分けきれないと、周りがぼけても元の輪郭の形が残ります。

iPhone のレンズで既に付いたボケは、半径の 2 乗の差で大きさだけ差し引いて HC レンズのボケを足しています。元のボケの形までは打ち消していません。形を打ち消す残差カーネルも試しましたが、採用していません。書き出し時の玉ボケの描き直しはピント面より奥だけで、手前は対象外です。

RGB の 3 値から元のスペクトルは一意に決まらず、鮮やかな色ほど誤差が出やすいです。センサー値から各層の感光量を直接求める方式は試作までは済んでいますが、アプリには入っていません。DIR カプラーの抑制の強さは推定値で、ネガ全銘柄に同じ値を使っています。

## ライセンス

SOLBE は [Andrea Volpato 作の spektrafilm](https://github.com/andreavolpato/spektrafilm) を基にした非公式の [GPLv3](LICENSE) アプリです。フィルム・印画紙プロファイルと派生 LUT は [CC BY-SA 4.0](SPEKTRAFILM_LICENSE.txt) です。詳細は[変更点](CHANGELOG.txt)と[データの出典・謝辞](THIRD_PARTY_NOTICES.md)を見てください。記載の商標は各権利者に帰属し、SOLBE は各社と無関係です。

[LaMa](https://github.com/advimman/lama) と [john-rocky（Daisuke Majima）による Core ML 版](https://huggingface.co/mlboydaisuke/LaMa-CoreML) は [Apache 2.0](APACHE-2.0.txt) です。SOLBE では 63 テンソルを FP32 のまま残して FP16 化し、コンパイル後に Apple Archive にしています（[取得元 ZIP とハッシュ](THIRD_PARTY_NOTICES.md#lama)）。
