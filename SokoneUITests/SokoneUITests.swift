import XCTest

final class SokoneUITests: XCTestCase {
    @MainActor
    func testCatalogHelpAndCalendarShortcuts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "plus"]
        app.launch()

        // 本文をスクロールしても上部のボタンでヘルプを閉じられる
        let help = app.buttons["商品登録のヘルプ"]
        XCTAssertTrue(help.waitForExistence(timeout: 15))
        help.tap()
        let bar = app.navigationBars["商品登録のヘルプ"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["商品を探す・追加する"].exists)
        app.swipeUp()
        bar.buttons["閉じる"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))

        // 別の月から「今日」で新規記録の初期日付に戻れる
        app.buttons["☕️コーヒー粉の価格の推移"].tap()
        app.buttons["今日の価格を記録する"].tap()
        let amount = app.buttons["表示価格"]
        XCTAssertTrue(amount.waitForExistence(timeout: 15))
        app.buttons["1"].tap()
        app.buttons["完了"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))
        let date = app.buttons["日付"]
        let today = date.value as? String
        XCTAssertNotNil(today)
        date.tap()
        let nextMonth = app.buttons["翌月"]
        XCTAssertTrue(nextMonth.waitForExistence(timeout: 5))
        nextMonth.tap()
        app.navigationBars["日付"].buttons["今日"].tap()
        XCTAssertTrue(nextMonth.waitForNonExistence(timeout: 5))
        XCTAssertEqual(date.value as? String, today)
    }

    @MainActor
    func testFirstPriceSheetShowsSavedAmountAndTaxBasis() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // 未入力時の既定値と保存済みの税区分を変え、取り違えを検出する
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-SOKONE_TEST_SAVED_PRICE", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "plus", "-priceKeypadTaxBasis", "税抜"]
        app.launch()

        let coffee = app.buttons["☕️コーヒー粉の価格の推移"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 15))
        coffee.tap()
        XCTAssertTrue(app.navigationBars["価格の推移"].waitForExistence(timeout: 10))

        let savedRecord = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                           "1,234円", "みどりスーパー")).firstMatch
        for _ in 0..<3 where !savedRecord.isHittable { app.swipeUp() }
        XCTAssertTrue(savedRecord.isHittable)
        savedRecord.tap()

        let priceField = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "この日の価格")).firstMatch
        XCTAssertTrue(priceField.waitForExistence(timeout: 10))
        priceField.tap()

        // シートを閉じたり入力を変更したりせず、最初に表示した金額と税区分を確認する
        let amount = app.buttons["表示価格"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10))
        XCTAssertEqual(amount.value as? String, "1,234円")
        let included = app.buttons["税込"]
        XCTAssertTrue(included.waitForExistence(timeout: 5))
        let excluded = app.buttons["税抜"]
        XCTAssertTrue(included.exists && excluded.exists)
        XCTAssertTrue(included.isSelected)
        XCTAssertFalse(excluded.isSelected)
    }

    @MainActor
    func testChangingTaxBasisKeepsAppendingToDisplayedPrice() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "plus", "-priceKeypadTaxBasis", "税抜"]
        app.launch()

        let coffee = app.buttons["☕️コーヒー粉の価格の推移"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 15))
        coffee.tap()
        app.buttons["今日の価格を記録する"].tap()

        let amount = app.buttons["表示価格"]
        XCTAssertTrue(amount.waitForExistence(timeout: 15))
        let included = app.buttons["税込"]
        let excluded = app.buttons["税抜"]
        XCTAssertTrue(excluded.waitForExistence(timeout: 5))
        XCTAssertTrue(excluded.isSelected)

        // 税込に切り替えたあとも、入力済みの整数に数字を続けて入力する
        app.buttons["1"].tap()
        app.buttons["2"].tap()
        included.tap()
        XCTAssertTrue(included.isSelected)
        app.buttons["3"].tap()
        XCTAssertEqual(amount.value as? String, "123円")

        // 税抜に戻したあとも、小数の続きが入力できる
        app.buttons["小数点"].tap()
        app.buttons["4"].tap()
        excluded.tap()
        XCTAssertTrue(excluded.isSelected)
        app.buttons["5"].tap()
        XCTAssertEqual(amount.value as? String, "123.45円")

        // 表示価格の入力だけでも、他の欄を経由せずに閉じられる
        app.buttons["完了"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))

        // 新規記録の購入状態はオフで始まり、タップするたびに切り替わる
        let purchase = app.buttons["買った"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        if !purchase.isHittable { app.swipeUp() }
        XCTAssertEqual(purchase.value as? String, "オフ")
        purchase.tap()
        XCTAssertEqual(purchase.value as? String, "オン")
        purchase.tap()
        XCTAssertEqual(purchase.value as? String, "オフ")
    }

    @MainActor
    func testSettingsShowsActivePlanAndCompressionLimit() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // テスト用の広告なしプランで画面だけを確認し、購入や書き出しは行わない
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "free"]
        app.launch()
        let settings = app.buttons["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let plans = app.buttons["利用プラン・購入の復元"]
        XCTAssertTrue(plans.waitForExistence(timeout: 5))
        XCTAssertEqual(plans.value as? String, "広告なし")
        plans.tap()
        XCTAssertTrue(app.navigationBars["利用プラン"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["件数と上限のヘルプ"].exists)
        app.navigationBars["利用プラン"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))

        // 圧縮を有効にしなくても、残す件数を確認できる
        let limit = app.staticTexts["圧縮後は商品ごとに最新10件"]
        for _ in 0..<4 where !limit.isHittable { app.swipeUp() }
        XCTAssertTrue(limit.isHittable)
    }

    @MainActor
    func testTakeScreenshots() {
        continueAfterFailure = false
        let app = XCUIApplication()
        setupSnapshot(app)
        // 13件のサンプル履歴から新規記録に進めるよう、撮影時だけプレミアムを選ぶ
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "plus",
                                "-catalogSortOrder", "よく見る", "-catalogTagPanelRows", "2"]
        app.launch()

        let coffee = app.buttons["☕️コーヒー粉の価格の推移"]
        let eggs = app.buttons["🥚たまごの価格の推移"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 15))
        XCTAssertTrue(eggs.isHittable)
        snapshot("01Catalog")

        let history = app.navigationBars["価格の推移"]
        coffee.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        // 商品名は編集ボタンになった商品セルの値として公開する
        let productRow = app.buttons["商品を編集"]
        XCTAssertTrue((productRow.value as? String)?.contains("☕️コーヒー粉") == true)
        snapshot("02CoffeePriceHistory")

        // 過去の底値578円と買いどき上限618円の間にある税込価格を入力する
        app.buttons["今日の価格を記録する"].tap()
        let total = app.buttons["実質価格（税込）"]
        XCTAssertTrue(total.waitForExistence(timeout: 15), "新しい記録の価格入力シートが開きませんでした")
        total.tap()
        for digit in ["6", "0", "8"] { app.buttons[digit].tap() }
        // 容量は直接タップで選び、空欄のまま価格だけを確定する
        let capacity = app.buttons["容量"]
        if !capacity.isHittable { total.swipeUp() }
        capacity.tap()
        XCTAssertTrue(capacity.isSelected)
        app.buttons["完了"].tap()

        XCTAssertTrue(app.navigationBars["新しい記録"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["買いどき"].waitForExistence(timeout: 10))
        let comparisonLine = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value == %@", "今日の価格", "608円")).firstMatch
        XCTAssertTrue(comparisonLine.exists)
        snapshot("03NewRecordBuyTime")

        // 店舗シートは開き直さなくても、初回から登録済みの候補を表示する
        app.buttons["店舗"].tap()
        XCTAssertTrue(app.buttons["みどりスーパー"].waitForExistence(timeout: 5))
        // 店舗選択の検索対象と追加ボタンが初回から表示される
        XCTAssertTrue(app.textFields["店舗名・住所で検索"].exists)
        XCTAssertTrue(app.buttons["店舗を追加"].isHittable)
    }
}
