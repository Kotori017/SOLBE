<img src="icon.png" width="128" alt="SOLBE のアイコン">

# SOLBE

[English](README.md) · [shibten / SOLBE](https://github.com/shibten/SOLBE)

iPhone で撮った写真に対し、フィルムの分光感度・色素濃度と Hasselblad HC レンズの光学設計から「フィルムで撮って焼いた画」を計算する iOS アプリです。名前は Simulated Optics, Lens Bokeh & Emulsion から取りました。

フィルム部分のベースは [spektrafilm](https://github.com/andreavolpato/spektrafilm) の Swift / Metal 移植で、粒状モデルとスキャナー周りを独自に作り替えています。フィルム処理だけなら IPA 単体で動きます。ボケ機能には Apple Depth Pro 2 の S と H+ が両方必要ですが、[ライセンス](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL)が非商用の研究目的に限られるため、変換版を含め配布していません（ほかの深度モデルには非対応です）。

## 入力は Indigo の RAW がおすすめ

一番相性がいいのは [Adobe Project Indigo](https://research.adobe.com/articles/indigo/indigo.html) の DNG です。複数フレームを合成してノイズを抑えつつ、デモザイク前の Bayer RAW のまま保存されるため、現像の最初から手を入れられます。

ハイライトの余裕も効いてきます。ネガフィルムは高輝度側のラティチュードが広く、入力側が白飛びしていると特性曲線の上側を活かせません。暗めに露出して重ねる Indigo のほうが、1 枚撮りの DNG より高輝度の階調を残しやすいです。ProRAW などの DNG、HEIC、JPEG、PNG、TIFF も開けます。

## 中でやっていること

### 現像

RAW は Apple の `CIRAWFilter` でリニア RGB（GPU 書き出しや DNG プロファイル適用時は Display P3、それ以外のプレビュー／CPU 経路では BT.2020）として受け取ります。このとき `sharpnessAmount` と `detailAmount` を 0 に落とし、デジタルの輪郭強調に粒が乗らないようにしています。

### ボケ

レンズのボケはフィルムに感光させる前のリニア光の段階で計算するので、ボケの上にも粒状が乗ります。

Depth Pro 2 で距離マップを出し、タップした合焦位置と F 値から各画素の錯乱円（CoC）を決めます。PSF は HC 50 II・80・150 に対応する特許実施例の設計値を 7 波長（440–670 nm）・8 像高で光線追跡して焼いたものです。特許に載っていない縮尺、各レンズ面の有効径（公式データシートの周辺光量低下曲線にフィット）、HC 150 の絞り位置などは公表仕様から推定しています。

前景をぼかすと、その裏に隠れていた背景（オクルージョン）が必要になります。書き出しではそこを LaMa で補完したうえで、背景と合焦面を奥から手前へ、前景を手前から奥へ透過率消費で合成し、最後に前景を背景に重ねます。細い髪や枝の周りは補完が崩れることがあります。

### フィルム

1. RGB から Hanatos 2025（または Mallett 2019）の分光アップサンプリングでスペクトルを近似し、フィルム各層の分光感度を掛けて感光量にします。
2. 乳剤内の光散乱と、ベース面で反射して戻る光（多段ハレーション）を足します。
3. 特性曲線で色素濃度に変換しつつ、DIR カプラーによる層内・層間の現像抑制を空間拡散込みで計算します。抑制の強さは今のところネガ全銘柄で共通の値です。
4. 書き出し時はフィルム面に色素の雲を一つずつ配置し、各画素の面積で積分して粒を作ります（プレビューは軽量なガウス近似）。粒の量はデータシートの 48 µm RMS 粒状度（シネマ銘柄は Status M 曲線から読み取り）に合わせており、RMS の公表がない Kodak スチル用ネガは公表の Print Grain Index（PGI）や増感シフトから推定しています。

### プリントとスキャン

ネガの既定はプリント経路です。引き伸ばし機の光をネガ（オレンジベース込み）に通し、印画紙の分光感度と特性曲線でもう一度感光・現像を計算します。

フィルムを直接スキャンする場合（ネガは手動切替、リバーサルはプリントせず直接スキャン固定）は、Noritsu HS-1800、Fujifilm SP-3000、Hasselblad Flextight X5、ドラムスキャナーを模した 4 機種から選びます。各機種の特性は公表仕様と作例から推定したもので、実機測定ではありません。なお、プリント経路では既定でスキャナーをバイパスしますが、光学ボケやアンシャープマスクだけを掛けることもできます。

## 入れ方と必要なファイル

iOS 26 以上の iPhone で動きます。ボケ機能は、GPU に Neural Accelerator があり、メモリが 12 GB 以上の機種（iPhone 17 Pro、iPhone Air など）向けです。動作確認は iPhone 17 Pro だけで行っています。書き出し中に落ちる場合は、書き出し画面で「メモリ保護（解像度上限）」をオンにしてください。

IPA と配布できるアーカイブは [Releases](https://github.com/shibten/SOLBE/releases) に置いてあります。IPA は仮署名なので、自分の Apple ID や証明書で署名して入れてください。

サイドロード時の注意点:

- SideStore 0.7.0 と無料の Apple ID で入れると Increased Memory Limit が外れ、メモリ上限が約 3.3 GB になって書き出し中に落ちることがあります。同じ IPA を iloader で入れると解消することを確認しています（[SideStore #1616](https://github.com/SideStore/SideStore/issues/1616)）。
- LiveContainer で使う場合は、SOLBE の個別設定で「Fix File Picker」をオンにしてください。使えるメモリ上限は SOLBE 側ではなく LiveContainer 本体の署名で決まります。

レンズ機能で使う `.aar` ファイルは Android のライブラリではなく Apple Archive です。アプリで写真を 1 枚読み込んでからレンズ画面を開き、「ファイル」から取り込みます。ボケ付きで書き出すには次の 4 つがすべて必要です。

- `lenspacks_hc3.aar`（Releases で配布）: Hasselblad HC 50 II・80・150 のレンズデータ
- `lama_w1.aar`（Releases で配布）: 書き出し時の背景補完に使う LaMa モデル
- `depthpro2-s_w1.aar`（非配布・非商用の研究目的限定）: 512 px プレビュー用の Depth Pro 2 S
- `depthpro2-h_t2_w8.aar`（非配布・非商用の研究目的限定）: 2048／2560 px 書き出し用の Depth Pro 2 H+

Depth Pro 2 の変換・梱包手順は研究用途向けの記録として [ARCHIVES.ja.md](ARCHIVES.ja.md) にまとめています。

## 自分でビルドする

Mac、Xcode 27 以上（iOS 27 SDK）、Metal Toolchain、Python 3.10 以上、iOS 26 以上の iPhone が必要です。Swift パッケージとフィルム用テーブルはリポジトリに入っているため、ビルド時に Python 版のフィルムエンジンやモデルを取得する必要はありません。

- アプリの入口は `ios/SOLBEApp/SOLBEApp.swift` です。
- `ios/Packages/SpektrafilmCore` はフィルム現像を行う spektrafilm の Swift 移植版です。
- `OpticalBokehKit` はレンズのボケを描画します。
- `depth_generator/optical_sim` にはレンズデータと変換スクリプトがあります。

1. リポジトリのルートで、Metal Toolchain が未導入なら `xcodebuild -downloadComponent MetalToolchain` を実行します。
2. 実機で動かす場合は `ios/Scripts/generate_xcodeproj.py` の `PRODUCT_BUNDLE_IDENTIFIER` を自分の値に変え、`python3 ios/Scripts/generate_xcodeproj.py` を実行して `ios/SOLBE.xcodeproj` を開きます。
3. SOLBE ターゲットの Signing & Capabilities で自分の開発チームを選び、Increased Memory Limit が有効なプロファイルで署名して実機実行します。
4. arm64 の Release 用 IPA を作るときは `bash ios/Scripts/build_ipa.sh` を実行します。プロジェクトを再生成し、`ios/build` の前回の出力を上書きして仮署名の `ios/build/SOLBE.ipa` を作ります。インストール時は自分の証明書とプロファイルで署名し直してください。

なお、リリースの IPA はタグから [リリース用ワークフロー](.github/workflows/release.yml) で自動ビルド・添付しています。

## 謝辞とライセンス

SOLBE（shibten 作）は [Andrea Volpato 作の spektrafilm](https://github.com/andreavolpato/spektrafilm) を基にした非公式の [GPLv3](LICENSE) アプリです。フィルム・印画紙プロファイルと派生 LUT は [CC BY-SA 4.0](SPEKTRAFILM_LICENSE.txt) です。詳細は[変更点](CHANGELOG.txt)と[データの出典・謝辞](THIRD_PARTY_NOTICES.md)を見てください。記載の商標は各権利者に帰属し、SOLBE は各社と無関係です。

[LaMa](https://github.com/advimman/lama) と [john-rocky（Daisuke Majima）による Core ML 版](https://huggingface.co/mlboydaisuke/LaMa-CoreML) は [Apache 2.0](APACHE-2.0.txt) です。SOLBE では 63 テンソルを FP32 のまま残して FP16 化し、コンパイル後に Apple Archive にしています（[取得元 ZIP とハッシュ](THIRD_PARTY_NOTICES.md#lama)）。
