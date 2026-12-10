import XCTest

final class SokoneUITests: XCTestCase {
    @MainActor
    func testTakeScreenshots() {
        continueAfterFailure = false
        let app = XCUIApplication()
        setupSnapshot(app)
        // 保存済みの並べ替えやタグパネルの設定に左右されず撮影する
        app.launchArguments += ["-SOKONE_SCREENSHOTS", "-AppleLocale", "ja_JP",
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
        XCTAssertTrue(app.staticTexts["☕️コーヒー粉"].exists)
        snapshot("02CoffeePriceHistory")

        // 同じ一覧へ戻り、2つ目の商品を実際の操作で開く
        history.buttons.firstMatch.tap()
        XCTAssertTrue(eggs.waitForExistence(timeout: 10))
        eggs.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["🥚たまご"].exists)
        snapshot("03EggPriceHistory")
    }
}
