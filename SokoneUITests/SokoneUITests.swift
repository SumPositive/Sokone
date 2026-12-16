import XCTest

final class SokoneUITests: XCTestCase {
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
        let taxOptions = app.segmentedControls.firstMatch
        XCTAssertTrue(taxOptions.waitForExistence(timeout: 5))
        let included = taxOptions.buttons["税込"]
        let excluded = taxOptions.buttons["税抜"]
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
        let taxOptions = app.segmentedControls.firstMatch
        let included = taxOptions.buttons["税込"]
        let excluded = taxOptions.buttons["税抜"]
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
    }

    @MainActor
    func testTakeScreenshots() {
        continueAfterFailure = false
        let app = XCUIApplication()
        setupSnapshot(app)
        // 13件のサンプル履歴から新規記録に進めるよう、撮影時だけプレミアムを選ぶ
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
                                "-recordPlan.debugPreview", "plus",
                                "-catalogSortOrder", "よく見る", "-catalogTagPanelRows", "3"]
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
        // 実質価格から「次へ」で入力を確定して記録画面に戻る
        app.buttons["次へ"].tap()

        XCTAssertTrue(app.navigationBars["新しい記録"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["買いどき"].waitForExistence(timeout: 10))
        let comparisonLine = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value == %@", "今日の価格", "608円")).firstMatch
        XCTAssertTrue(comparisonLine.exists)
        snapshot("03NewRecordBuyTime")

        // 店舗シートは開き直さなくても、初回から登録済みの候補を表示する
        app.buttons["店舗"].tap()
        XCTAssertTrue(app.buttons["みどりスーパー"].waitForExistence(timeout: 5))
    }
}
