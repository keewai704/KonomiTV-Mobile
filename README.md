# KonomiTV for iOS / iPadOS

[KonomiTV](https://github.com/tsukumijima/KonomiTV) サーバーにつないで、テレビのライブ視聴と録画番組の再生、番組表、録画予約、キャプチャなどを使うための iPhone・iPad アプリです。SwiftUI で書いています。

## できること

- テレビ: ライブ視聴、ニコニコ実況、データ放送、選局、ピクチャ・イン・ピクチャ、録画
- ビデオ: 録画番組とシリーズの再生、過去ログコメント、チャプター、オフライン保存、マイリスト、視聴履歴
- 番組表・番組検索・録画予約・キーワード自動予約・予約数ランキング
- キャプチャ: 撮影、番組別・タグ別の整理、お気に入り、検索、アップロード
- Twitter / Bluesky への実況投稿、検索、タイムライン
- 設定の同期と、サーバー設定・ユーザー・ログ・メンテナンスの管理

録画予約は、サーバーのバックエンドが EDCB のときだけ使えます。オフライン保存は、アプリを離れても続き、進み具合を Dynamic Island とロック画面で確かめられます (アプリを App スイッチャーで終了すると止まります)。字幕の不透明度の指定 (WebUI の設定) には対応していません。

## 構成

- `App/KonomiTV` … アプリ本体 (SwiftUI)
- `Packages/KonomiCore` … サーバー API のモデルと通信 (Linux でもテストできる Swift パッケージ)
- `BML` … データ放送のページ (web-bml)。`App/KonomiTV/Resources/BML` に出力する
- `project.yml` … XcodeGen の設定

## ビルド

```sh
brew install xcodegen
xcodegen generate
open KonomiTV.xcodeproj
```

ビルドには Xcode 27.1 以降が必要です (iPhone Duo に対応した SDK のため)。アプリは iOS 26 以降で動きます。

コアのテストは Linux でも実行できます。

```sh
cd Packages/KonomiCore && swift test
```
