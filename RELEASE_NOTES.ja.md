# Disc Diffraction Studio 日本語版

**Disc Diffraction Studio** は、普通の DVD-R のデータ面に「回折格子」として画像を書き込み、ディスクを傾けたり回したりして
立体画像やアニメーションを裸眼で見るための Windows アプリです。これは
[Neo-626/DiscDiffractStudio](https://github.com/Neo-626/DiscDiffractStudio)（GPL-3.0-or-later）のフォークで、
画面表示・エンジンのレポート・ユーザーガイドを日本語化したテストビルドです。

## ダウンロード

| ファイル | 内容 |
|---|---|
| `DiscDiffractStudio-v1.0.1-ja.1-portable.exe` | **これ 1 つで動きます（おすすめ）**。初回起動時に `%TEMP%\.net\DiscDiffractStudio` へ展開されます |
| `DiscDiffractStudio-v1.0.1-ja.1-win-x64.zip` | 展開して `DiscDiffractStudio.exe` を実行する通常版。エンジン一式が入っています |

Windows x64 用です（.NET のインストールは不要。ランタイム同梱）。

## 起動と日本語化について

1. ダウンロードした `...-portable.exe` をダブルクリックします。
2. 初回起動時に言語選択ダイアログが出ます。**「日本語」が最初から選ばれています**ので、そのまま「続ける」を押してください。
   （English / 简体中文 にも切り替えられます。設定は `%APPDATA%\DiscDiffractStudio\settings.json` に保存されます）
3. あとから変えたいときは、メニューの **ヘルプ → 言語 / Language…** で変更できます（次回起動時に反映）。
   ユーザーガイドは **ヘルプ → 使い方** でブラウザーに開きます。

日本語化した範囲:

- 画面のラベル・ボタン・メニュー・ツールチップ・メッセージボックス・ステータスバー（実行時翻訳カタログ `data/lang_ja.json`、全 2175 項目）
- エンジンが書き出すレポート（レイアウト／チェックレポート、光の当て方の説明など）
- ユーザーガイド（ヘルプ → 使い方。`data/guide_ja.html` から `scripts/make_guide.py` で生成）

## このテストビルドの注意

- **GPU (CUDA) なしの CPU 版エンジン**です。動作はしますが、ISO 生成や 3D モデル、人物の浮き出しなどは上流の
  リリース（`onnxruntime-gpu` + CuPy 同梱）より遅くなります。ディスクへの書き込み自体は同じです。
- 切り抜き／深度推定モデル（合計で数 GB）は同梱していません。該当機能を初めて使うときに、アプリが
  ダウンロードしてインストールします（上流と同じ動作）。
- 書き込みは **DVD-R などの書き込み可能ディスク**と対応ドライブが必要です。まずは DiscImageStudio で
  ディスクのキャリブレーションを行ってください（上流の手順と同じ）。
- 書き込みはディスクを消費します。大事なデータは必ず別に保管し、テスト用のディスクで試してください。
- ガイド内の図・スクリーンショットは上流の英語版を流用しています（画面の文字は日本語版では日本語になります）。

## ビルド

GitHub Actions の `Build Japanese release` ワークフロー（`.github/workflows/build-ja-release.yml`）でビルドします。
手元の Windows でビルドする場合:

```bat
python -m venv .venv
.venv\Scripts\python -m pip install -r requirements.txt
powershell -ExecutionPolicy Bypass -File scripts\build_release.ps1 -Version v1.0.1-ja.1
```

`out\` に portable exe と zip ができます。

## ライセンスとクレジット

- 本アプリケーションは GNU General Public License v3.0 or later（[LICENSE](LICENSE)）です。
- 上流: [Neo-626/DiscDiffractStudio](https://github.com/Neo-626/DiscDiffractStudio)
- DiscImageStudio（EFMPlus エンコード、書き込み、キャリブレーションの基盤）:
  [JiaFeiMiao-K-Cat/DiscImageStudio](https://github.com/JiaFeiMiao-K-Cat/DiscImageStudio)
- 同梱コンポーネントのライセンスは [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) と、リリースに含まれる
  `licenses\` フォルダにあります。

このプログラムはディスクに書き込みます。無保証です（ライセンスを参照）。空のディスクを使い、
キャリブレーションを確認し、大事なものは自分の手元にも控えを残してください。

---

## v1.0.1-ja.2 の変更（実験的）

### DVD 互換性（実験的、DDSTUDIO_COMPAT）
DiscImageStudio の「DVD 互換性（試験的）」の考え方を取り入れた実験機能です。画像のうち **光を出さない暗部のバイト**
（暗セルの 0xA5、暗背景の 0xA7/0xB1）を、同じ暗部ファミリーの値に一定間隔で置き換え、同じ値の連続を壊します。
絵を描いているキャリア（0x92 など）には触れません。一部のドライブで書き込みが不安定になるのを避けるためのものです。

有効にするには、起動前に環境変数を設定してください（コマンドプロンプトで）:

```
set DDSTUDIO_COMPAT=1
DiscDiffractStudio.exe
```

- `1` = 暗部バイトの 1/4 を置換（DiscImageStudio の既定に相当）
- `2` = 1/2 を置換（強い設定）
- `3` = LBA 100,000〜299,999 で 2、それ以外で 1

未設定（`0`）なら従来どおりです。ISO を生成し直すときに適用されます。画質は変わりません（暗部のみ）。
将来のビルドで画面から選べるようにします。

### 書き込みの最後（セッションクローズ）失敗の扱い
全セクターを書き終えたあとにドライブがセッションを閉じられず `E_FAIL` を返す場合、
「データは書けている」として成功扱いにしました（ディスクは未ファイナライズのまま）。
読み戻しは未ファイナライズのため失敗することがありますが、回折像の観賞には影響しません。

## v1.0.1-ja.5 の変更（実験的）

- DVD 互換性（`DDSTUDIO_COMPAT`）は**背景の暗部だけ**を置換するようにしました。画像の暗いセル（絵を描くオフ画素）は
  設計どおり 0xA5 のままで、置換による像のかすれ・伸びを避けます。
- 焼きスクリプトのセッションクローズ失敗の許容は PowerShell 側で行い、C# は ja.1 と同じ（コンパイル確認済み）です。

## v1.0.1-ja.6 の変更（実験的）

- **静止画（1枚画像）の広角補正**：画像が中心線から大きく外れる場合（約30°以上）、セルごとにキャリア周期を補正して、
  設計位置で画像が正しく見えるようにしました（アニメーションと同じ仕組み）。従来は静止画が単一周期固定で、
  24mm では問題ないものの 40mm では画像が同心円状にねじれて見えました。
- 24mm などの狭い画像は従来どおり（実測済みの単一周期ペア）で、挙動は変わりません。
- 補正は既定で視距離 50cm を想定します（オブジェクトの `eye_distance_mm` で変更可）。

## v1.0.1-ja.7 の変更

- ja.6 の「静止画の広角補正」は自動適用をやめ、**明示指定したときだけ**有効にしました
  （オブジェクトに `"compensate_wide": true` を書くか、`"eye_distance_mm"` を指定した場合）。
  既定の動作は ja.5 と同じです。
