# KonomiTV for iOS / iPadOS

[KonomiTV](https://github.com/tsukumijima/KonomiTV) サーバーにつないで、テレビのライブ視聴と録画番組の再生、番組表、録画予約、キャプチャなどを使うための iPhone・iPad アプリです。SwiftUI で書いています。

## 構成

- `App/KonomiTV` … アプリ本体 (SwiftUI)
- `Packages/KonomiCore` … サーバー API のモデルと通信 (Linux でもテストできる Swift パッケージ)
- `project.yml` … XcodeGen の設定

## ビルド

```sh
brew install xcodegen
xcodegen generate
open KonomiTV.xcodeproj
```

iOS 26 以降、Xcode 26 以降が必要です。

コアのテストは Linux でも実行できます。

```sh
cd Packages/KonomiCore && swift test
```
