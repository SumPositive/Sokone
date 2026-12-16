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
- JSONでバックアップを書き出し、機種変更後に読み込み

| 利用プラン | 商品・店舗の上限 | 1商品あたりの記録 | 1記録あたりの写真 |
| --- | --- | --- | --- |
| 広告なし | 各5件 | 10件 | 1枚 |
| 広告付き | 各20件 | 30件 | 1枚 |
| プレミアム（買い切り） | 制限なし | 制限なし | 5枚 |

プレミアムでは広告がなく、iCloud Driveの「底値メモ／Sokone_Automatic_Backups」への自動バックアップを最新5世代まで残せます。保存先は後から変更できます。

## 開発ガイド

- iOS 18以降。Xcodeで `Sokone.xcodeproj` を開き、`Sokone` スキームを選択
- プロジェクト設定は `Sokone.xcodeproj` だけで管理する（XcodeGen は使わない）。Info.plist の項目は `AppInfo.plist` に直接書く
- SwiftUIとSwiftDataを使用。アプリの言語は日本語（`ja`）
- データ整合性のテストは `SokoneTests`、撮影テストは `SokoneUITests`
- Debugでは「設定」→「デバッグ」から利用プランと、記録一覧の追加表示件数（10件／100件）を切り替え可能
- 課金のローカル確認は `Configuration/Sokone.storekit` を使用。課金商品は `com.azukid.sokone.plus`
- 撮影と画像の合成手順は [スクリーンショットガイド](fastlane/README_screenshots.md)、日本語の掲載文は [fastlaneのメタデータ](fastlane/metadata/ja)
- 課金審査用の画像は [プレミアムの購入画面](fastlane/review/ja/Sokone-Plus-IAP-Review.png)
- 保存上限、価格計算、バックアップの仕様は [設計書](DESIGN.md)

### バーコードの商品名検索

商品追加のバーコード読み取りと商品名検索は保留中です。商品は名前を手入力して登録できます。楽天ウェブサービスでJANコード検索を利用できるようになった時点で再開します。
