# 底値メモ Sokone

いつも買う商品の価格を記録し、店頭の価格を自分の買い物履歴と比べる iOS アプリです。

## 取扱説明

[日本語](https://azukid.com/jp/sumpo/Sokone/sokone.html) / [English](https://azukid.com/en/sumpo/Sokone/sokone.html)

主画面、価格の推移、「買いどき」の比較グラフを表示した新しい記録の3画面を、撮影した画面で解説しています。英語版の説明にも日本語UIの画面を使っています。

## 主な機能

- 商品をタグで絞り込み、直近の買い値を確認
- 税込価格をグラフで振り返り、購入履歴から求めた「買いどき」と比較
- 店舗・購入の有無・メモを価格と一緒に記録

## 開発環境

- iOS 17 以降、SwiftUI、SwiftData
- アプリのロケールは日本語（`ja`）
- スクリーンショットは `fastlane screenshots` で撮影し、`fastlane/screenshots/ja/` に出力
- [App Store用スクリーンショットの合成手順](fastlane/README_screenshots.md)
