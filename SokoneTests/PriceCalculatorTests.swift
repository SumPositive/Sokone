import Foundation
import XCTest
@testable import Sokone

final class PriceCalculatorTests: XCTestCase {
    func testComparisonCapacityIsOptionalAndDoesNotChangeThePaymentTotal() throws {
        var input = PriceInput(mode: .direct, directPrice: "540")
        let payment = try PriceCalculator.calculate(input).total
        XCTAssertNil(input.pricePerCapacity(paymentTotal: payment))
        input.comparisonCapacity = "0"
        XCTAssertNil(input.pricePerCapacity(paymentTotal: payment))

        // 容量は価格と一緒に保存され、価格そのものは変わらない
        input.comparisonCapacity = "2.5"
        let encoded = try JSONEncoder().encode(input.selectedInput)
        let saved = try JSONDecoder().decode(PriceInput.self, from: encoded)
        XCTAssertEqual(saved.comparisonCapacity, "2.5")
        XCTAssertEqual(saved.pricePerCapacity(paymentTotal: payment), 216)
        XCTAssertEqual(try PriceCalculator.calculate(saved).total, payment)
    }

    func testStoredVersionsKeepTheirTaxAndDiscountRounding() throws {
        var input = PriceInput()
        input.price = "101"
        input.tax = .excluding
        input.rate = 8
        var discount = Adjustment(.percentage, tax: .excluding)
        discount.input = "7.5"
        input.adjustments = [discount]

        // 旧版は整数まで、新しい版は小数第2位まで切り捨てる
        let original = try PriceCalculator.calculate(input, version: 1)
        XCTAssertEqual(original.total, 101)
        XCTAssertEqual(original.taxAmount, 7)
        for version in [2, 3] {
            let result = try PriceCalculator.calculate(input, version: version)
            XCTAssertEqual(result.total, Decimal(string: "100.90"))
            XCTAssertEqual(result.taxAmount, Decimal(string: "7.47"))
        }
    }

    func testIncludedTaxAndDirectPricePreserveDecimals() throws {
        var input = PriceInput()
        input.price = "108"
        input.tax = .including
        var discount = Adjustment(.amount, tax: .excluding)
        discount.input = "10"
        input.adjustments = [discount]
        XCTAssertThrowsError(try PriceCalculator.calculate(input, version: 2))
        XCTAssertEqual(try PriceCalculator.calculate(input, version: 3).total, Decimal(string: "97.20"))

        // 値引きのない税込入力と直接入力は、入力した端数を保持する
        input.price = "1198.8"
        input.adjustments = []
        XCTAssertEqual(try PriceCalculator.calculate(input).total, Decimal(string: "1198.8"))
        input.mode = .direct
        input.quantity = "2"
        input.directPrice = "1211.76"
        XCTAssertEqual(try PriceCalculator.calculate(input).taxInclusiveUnitPrice, Decimal(string: "605.88"))
    }

    func testInvalidQuantityTaxDiscountAndPaymentAreRejected() throws {
        var input = PriceInput()
        input.price = "100"
        input.quantity = "0"
        XCTAssertThrowsError(try PriceCalculator.calculate(input))
        input.quantity = "1"
        input.rate = 101
        XCTAssertThrowsError(try PriceCalculator.calculate(input))
        input.rate = 8
        var discount = Adjustment(.amount, tax: .excluding)
        discount.input = "101"
        input.adjustments = [discount]
        XCTAssertThrowsError(try PriceCalculator.calculate(input))
        input.mode = .direct
        input.directPrice = "100"
        input.directRedeemed = "101"
        XCTAssertThrowsError(try PriceCalculator.calculate(input))
    }
}
