# 底値メモ Sokone

いつも買う商品の価格を記録し、店頭で入力した価格を自分が実際に買った値段と見比べる iOS アプリです。

**1.0.0 準備中**

## 取扱説明

[日本語](https://azukid.com/jp/sumpo/Sokone/sokone.html) / [English](https://azukid.com/en/sumpo/Sokone/sokone.html)

主画面、価格の推移、今日の価格を比較する新しい記録の3画面を図解しています。英語版も日本語UIの画像を使っています。

## 1.0.0の主な機能

- 店頭の表示価格に値引き・ポイント・消費税を反映し、商品1パッケージ分の税込価格を比較
- 今日の価格を履歴のグラフに重ね、最近の購入実績から求めた「買いどき」の目安を確認
- 買った価格と確認しただけの価格を分けて記録し、日付・店舗・メモ・写真を保存
- 商品を複数のタグで絞り込み、直近の買い値を表示
- JSONでバックアップを書き出し、機種変更後に読み込み（どのプランでも全件を復元し、上限は追加時だけ適用）

| 利用プラン | 商品・店舗の上限 | 1商品あたりの記録 | 1記録あたりの写真 |
| --- | --- | --- | --- |
| 広告なし | 各5件 | 10件 | 1枚 |
| 広告付き | 各20件 | 30件 | 1枚 |
| プレミアム（買い切り） | 制限なし | 制限なし | 5枚 |

プレミアムでは広告がなく、iCloud Driveの「底値メモ／Sokone_Automatic_Backups」への自動バックアップを最新5世代まで残せます。保存先は後から変更できます。

## 開発ガイド

- iOS 18以降（iPhone・iPad）。Xcodeで `Sokone.xcodeproj` を開き、`Sokone` スキームを選択
- プロジェクト設定は `Sokone.xcodeproj` だけで管理する（XcodeGen は使わない）。Info.plist の項目は `AppInfo.plist` に直接書く
- ビルド番号は自動で繰り上げるため、プロジェクトの `CURRENT_PROJECT_VERSION` は1のまま変えない
- iCloud Driveへの自動バックアップはコンテナ `iCloud.com.azukid.sokone` を使う。権限は `Configuration/Sokone.entitlements`、「ファイル」アプリでの表示名は `AppInfo.plist` で設定
- 広告はSwift Package ManagerのGoogle Mobile Adsを使用。Debugはテスト広告、Releaseは `ADMOB_APP_ID` と `ADMOB_BANNER_UNIT_ID` の本番IDで配信
- SwiftUIとSwiftDataを使用。アプリの言語は日本語（`ja`）
- データ整合性のテストは `SokoneTests`、撮影テストは `SokoneUITests`
- Debugでは「設定」→「デバッグ」から利用プランと、記録一覧の追加表示件数（10件／100件）を切り替え可能
- 課金のローカル確認は `Configuration/Sokone.storekit` を使用。課金商品は `com.azukid.sokone.plus`
- 撮影と画像の合成手順は [スクリーンショットガイド](fastlane/README_screenshots.md)、日本語の掲載文は [fastlaneのメタデータ](fastlane/metadata/ja)
- App Store Connectへの反映は `fastlane upload_metadata`（掲載文）と `fastlane upload_screenshots`（合成済みの画像）。どちらも審査には提出しない
- 審査用の資料は [課金画面の画像](fastlane/review/ja/Sokone-Plus-IAP-Review.png) と [審査への返信文](fastlane/review/ja/AppReview-Reply-1.0.0.txt)。審査用の動画はGitHubの容量制限を超えるため、Gitに含めず手元で保管
- アプリアイコンの元データは `Scripts/AppIcon-source.svg`
- 保存上限、価格計算、バックアップの仕様は [設計書](DESIGN.md)

### バーコードの商品名検索

商品追加のバーコード読み取りと商品名検索は保留中です。商品は名前を手入力して登録できます。楽天ウェブサービスでJANコード検索を利用できるようになった時点で再開します。
