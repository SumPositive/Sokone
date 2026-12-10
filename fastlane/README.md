fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios preview_metadata

```sh
[bundle exec] fastlane ios preview_metadata
```

日本語のテキストメタデータを送信前にプレビューする

### ios upload_metadata

```sh
[bundle exec] fastlane ios upload_metadata
```

日本語のテキストメタデータを反映する（審査提出なし）

### ios screenshots

```sh
[bundle exec] fastlane ios screenshots
```

主画面・価格の推移・買いどき表示付きの新しい記録を日本語で撮影する

### ios compose_screenshots

```sh
[bundle exec] fastlane ios compose_screenshots
```

撮影済みの3画面から日本語のApp Store用画像を作る

### ios upload_screenshots

```sh
[bundle exec] fastlane ios upload_screenshots
```

合成した日本語のスクリーンショットを反映する（審査提出なし）

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
