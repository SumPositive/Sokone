# 底値メモのスクリーンショット

主画面、価格の推移、買いどきを表示した新しい記録の3場面を使います。iPhone 17 Pro Max、iPad Pro 13インチ、iPhone Duoの外側ディスプレイ向けに、日本語の画像を各3枚作成します。

撮影時はコーヒー粉に13日分のサンプルを用意し、連続する記録が同額にならないようにします。価格の推移には各画面の幅に応じて10点以上が並び、撮影時だけプレミアムを指定し、新しい記録では608円を入力して「買いどき」の判定とオレンジの比較線を表示します。

| コマンド | 出力 |
| --- | --- |
| `fastlane screenshots` | `fastlane/screenshots/ja/` に撮影し、App Store用画像も合成 |
| `fastlane compose_screenshots` | 既存の撮影画像を使って `fastlane/screenshots_store/ja/` に合成 |
| `fastlane upload_screenshots` | 合成済みの9枚を App Store Connect に反映 |

合成の初期設定は、主画面がレモン色、価格の推移が空色、新しい記録がミント色の明るい背景です。

App Store Connect の認証が必要なレーンでは、`fastlane/.env` に `ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_KEY_PATH` を設定します。`ASC_KEY_PATH` には絶対パスか、`fastlane/` からの相対パス（例 `AuthKey_XXXXXXXXXX.p8`）を指定します。`.env` と `.p8` は Git の追跡対象外です。

見出し・説明・色は [`showcase.json`](../Scripts/StoreScreenshots/showcase.json) で管理します。画面を撮り直したり文言を変えたりしたときは、合成のほかに、隣接する `azukid.com` リポジトリで `python3 tools/sokone_shots.py` を実行します。取扱説明の日本語版と英語版の前段が更新されます。WebPの生成には Pillow と `cwebp` を使います。
