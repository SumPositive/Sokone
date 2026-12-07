//
//  商品・店舗と価格履歴
//  価格の根拠を保存し、記録日を基準に比較する
//

import Foundation
import SwiftData

@Model
final class Product {
    @Attribute(.unique) var id: UUID
    var name: String
    var capacity: String
    var unit: String
    var listPrice: Int?
    var target: Int?
    var archived = false

    init(name: String, capacity: String = "", unit: String = "g", listPrice: Int? = nil, target: Int? = nil) {
        id = UUID()
        self.name = name
        self.capacity = capacity
        self.unit = unit
        self.listPrice = listPrice
        self.target = target
    }

    var packageLabel: String { capacity.isEmpty ? "" : capacity + unit }
}

@Model
final class Store {
    @Attribute(.unique) var id: UUID
    var name: String
    var address: String
    var phone: String
    var archived = false
    var pricingData: Data?

    init(name: String, address: String = "", phone: String = "") {
        id = UUID()
        self.name = name
        self.address = address
        self.phone = phone
    }

    var pricing: StorePricing? {
        pricingData.flatMap { try? JSONDecoder().decode(StorePricing.self, from: $0) }
    }
}

@Model
final class PriceRecord {
    @Attribute(.unique) var id: UUID
    var productID: UUID
    var storeID: UUID
    var day: Int
    var listPrice: Int?
    var inputData: Data
    var resultData: Data
    var quantity: Int
    var total: Int
    var effectiveTotal: Int
    var isDirect: Bool
    var calculationVersion = 1
    var createdAt: Date

    init(productID: UUID, storeID: UUID, day: Int, listPrice: Int?, input: PriceInput, result: PriceResult) throws {
        id = UUID()
        self.productID = productID
        self.storeID = storeID
        self.day = day
        self.listPrice = listPrice
        inputData = try JSONEncoder().encode(input.selectedInput)
        resultData = try JSONEncoder().encode(result)
        quantity = result.quantity
        total = result.total
        effectiveTotal = result.effectiveTotal
        isDirect = input.mode == .direct
        createdAt = Date()
    }

    var input: PriceInput? { try? JSONDecoder().decode(PriceInput.self, from: inputData) }
    var result: PriceResult? { try? JSONDecoder().decode(PriceResult.self, from: resultData) }
    var unitPrice: Decimal { Decimal(effectiveTotal) / Decimal(quantity) }
}

// 日付を暦日の整数として保存し、端末のタイムゾーン変更で記録日がずれないようにする
struct RecordDay {
    static let calendar = Calendar(identifier: .gregorian)
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    static func key(_ date: Date) -> Int {
        key(date, calendar: calendar)
    }

    private static func key(_ date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return (components.year ?? 1) * 10_000 + (components.month ?? 1) * 100 + (components.day ?? 1)
    }

    static func date(_ key: Int, in calendar: Calendar = RecordDay.calendar) -> Date {
        calendar.date(from: DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100)) ?? .distantPast
    }

    static func offset(_ key: Int, by days: Int) -> Int {
        let date = date(key, in: utc)
        return Self.key(utc.date(byAdding: .day, value: days, to: date) ?? date, calendar: utc)
    }

    static func label(_ key: Int) -> String {
        date(key).formatted(.dateTime.year().month().day().locale(.init(identifier: "ja_JP")))
    }
}

struct PriceStats {
    let minimum: Decimal?
    let median: Decimal?

    init(_ records: [PriceRecord]) {
        let prices = records.map(\.unitPrice).sorted()
        minimum = prices.first
        let middle = prices.count / 2
        if prices.count < 3 {
            median = nil
        } else if prices.count.isMultiple(of: 2) {
            median = (prices[middle - 1] + prices[middle]) / 2
        } else {
            median = prices[middle]
        }
    }

    static func before(_ day: Int, in records: [PriceRecord]) -> Self {
        let start = RecordDay.offset(day, by: -90)
        return Self(records.filter { start <= $0.day && $0.day < day })
    }
}
