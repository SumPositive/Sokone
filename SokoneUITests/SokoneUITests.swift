import XCTest

final class SokoneUITests: XCTestCase {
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
    }
}
