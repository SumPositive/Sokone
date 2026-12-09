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
    // 以前の買う目安は保存済みデータとの互換性のために保持する
    var target: Int?
    // 次回の価格入力に使う商品ごとの税率
    var priceTaxRate: Int?
    // 価格入力で確定した内容量の数値と単位
    var priceContentData: Data?
    // 次回の記録で選択済みにする店舗
    var lastSelectedStoreID: UUID?
    // 追加前の商品もそのまま読み込めるよう、タグと並び順は任意項目とする
    var tagNames: String?
    var manualOrder: Int?
    // 商品一覧にも表示する商品ごとのメモ
    var memo: String?
    // 旧版で保存した閲覧回数はデータ互換性のために残す
    var viewCount: Int?
    var archived = false

    init(name: String, capacity: String = "", unit: String = "g", listPrice: Int? = nil, target: Int? = nil) {
        id = UUID()
        // 商品の追加経路にかかわらず、名前の前後の空白・改行を除く
        self.name = clean(name)
        self.capacity = capacity
        self.unit = unit
        self.listPrice = listPrice
        self.target = target
    }

    var packageLabel: String { capacity.isEmpty ? "" : capacity + unit }

    var tags: [String] {
        get { (tagNames ?? "").split(separator: "\n").map(String.init) }
        set {
            // 空白だけのタグは保存せず、タグ名の途中の空白は残す
            let names = newValue.map(clean).filter { !$0.isEmpty }
            tagNames = names.isEmpty ? nil : names.joined(separator: "\n")
        }
    }

    var savedPriceContent: PriceContent? {
        priceContentData.flatMap { try? JSONDecoder().decode(PriceContent.self, from: $0) }
    }

    func preferredStore(in stores: [Store], history: [PriceRecord]) -> Store? {
        // 最後に選んだ店舗を優先し、使えなければ選択できる店舗の最新記録を使う
        let activeStores = Dictionary(uniqueKeysWithValues: stores.lazy.filter { !$0.archived }.map { ($0.id, $0) })
        if let lastSelectedStoreID, let store = activeStores[lastSelectedStoreID] { return store }
        let latest = history.lazy.filter { activeStores[$0.storeID] != nil }
            .max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
        return latest.flatMap { activeStores[$0.storeID] }
    }

    var priceContent: PriceContent? {
        // 初回は商品情報の容量を使い、以降は価格入力で確定した内容量を優先する
        if let savedPriceContent { return savedPriceContent }
        guard let unit = ContentUnit(rawValue: unit) else { return nil }
        let content = PriceContent(amount: capacity, unit: unit)
        return content.basisCount == nil ? nil : content
    }
}

@Model
final class ProductTag {
    // 商品への割り当てをすべて外しても、タグ名は候補に残す
    @Attribute(.unique) var key: String
    var name: String

    init(name: String) {
        // マスターに登録するタグ名も前後の空白・改行を除く
        self.name = clean(name)
        self.key = searchKey(name)
    }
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
        // 店舗の追加経路にかかわらず、名前の前後の空白・改行を除く
        self.name = clean(name)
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
    // 旧記録は購入したか分からないため、購入回数に加えない
    var wasPurchased: Bool?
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
        total = NSDecimalNumber(decimal: result.total).intValue
        effectiveTotal = NSDecimalNumber(decimal: result.effectiveTotal).intValue
        isDirect = input.mode == .direct
        createdAt = Date()
        calculationVersion = PriceCalculator.currentVersion
    }

    /// バックアップから復元する。計算し直さず、保存時の内容をそのまま戻す
    init(id: UUID, productID: UUID, storeID: UUID, day: Int, listPrice: Int?, inputData: Data, resultData: Data,
         quantity: Int, total: Int, effectiveTotal: Int, isDirect: Bool, wasPurchased: Bool?,
         calculationVersion: Int, createdAt: Date) {
        self.id = id
        self.productID = productID
        self.storeID = storeID
        self.day = day
        self.listPrice = listPrice
        self.inputData = inputData
        self.resultData = resultData
        self.quantity = quantity
        self.total = total
        self.effectiveTotal = effectiveTotal
        self.isDirect = isDirect
        self.wasPurchased = wasPurchased
        self.calculationVersion = calculationVersion
        self.createdAt = createdAt
    }

    var input: PriceInput? { try? JSONDecoder().decode(PriceInput.self, from: inputData) }
    var result: PriceResult? { try? JSONDecoder().decode(PriceResult.self, from: resultData) }
    // 保存済みの計算結果から端数込みの金額を読み、旧形式の整数額も使えるようにする
    var taxInclusiveTotal: Decimal { result?.total ?? Decimal(total) }
    var taxInclusiveUnitPrice: Decimal { taxInclusiveTotal / Decimal(quantity) }

    func price(for basis: PriceBasis) -> Decimal? {
        // 内容量がない過去の記録も、1点あたりの比較に使う
        if basis == .item { return taxInclusiveUnitPrice }
        return result?.price(for: basis)
    }

    static func removeExpired(in container: ModelContainer) throws {
        guard let cutoff = RecordDay.twoYearsBefore(RecordDay.key(.now)) else { return }
        // 対象レコードを配列に読み込まず、専用のコンテキストで一括削除する
        let context = ModelContext(container)
        context.autosaveEnabled = false
        try context.delete(model: PriceRecord.self, where: #Predicate { $0.day < cutoff })
        try context.save()
    }
}

extension ModelContext {
    // 記録の削除を保存できなければ、一覧と編集画面のどちらでも取り消す
    func deletePriceRecord(_ record: PriceRecord) throws {
        delete(record)
        do {
            try save()
        } catch {
            rollback()
            throw error
        }
    }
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

    // 保存期間は日数ではなく、暦の2年で判定する
    static func twoYearsBefore(_ key: Int) -> Int? {
        utc.date(byAdding: .year, value: -2, to: date(key, in: utc)).map { Self.key($0, calendar: utc) }
    }

    /// 日付は原則 yyyy/m/d (曜) で表示する（例: 2026/11/12 (木)）
    static func label(_ key: Int) -> String {
        "\(key / 10_000)/\(key / 100 % 100)/\(key % 100) " + weekdayLabel(date(key))
    }

    /// 曜日だけの表示（例: (木)）。日付選択の横にも添える
    static func weekdayLabel(_ date: Date) -> String {
        let symbols = ["日", "月", "火", "水", "木", "金", "土"]
        return "(\(symbols[calendar.component(.weekday, from: date) - 1]))"
    }
}

// 推移グラフと記録フォームで共通の底値と買いどきの上限
struct PriceTrendReference {
    enum Verdict {
        case bottom, buyTime, expensive
    }

    let recent: [PriceRecord]
    let bottom: Decimal?
    let buyTimeCeiling: Decimal?

    init(_ records: [PriceRecord], basis: PriceBasis) {
        var recent: [PriceRecord] = []
        var bottom: Decimal?
        var purchases: [Decimal] = []
        for record in records.sorted(by: { ($1.day, $1.createdAt) < ($0.day, $0.createdAt) }) {
            guard 0 < record.quantity, let price = record.price(for: basis) else { continue }
            // 底値は直近10件、上限はグラフの表示範囲外も含めた直近2件の購入価格で求める
            if recent.count < 10 {
                recent.append(record)
                bottom = min(bottom ?? price, price)
            }
            if purchases.count < 2, record.wasPurchased == true { purchases.append(price) }
            if recent.count == 10 && purchases.count == 2 { break }
        }
        self.recent = recent
        self.bottom = bottom
        buyTimeCeiling = purchases.count == 2 ? purchases.reduce(0, +) / 2 : nil
    }

    static func preferredBasis(in records: [PriceRecord]) -> PriceBasis {
        let recorded = Set(records.compactMap { $0.result?.contentBasis })
        return PriceBasis.allCases.last { $0 != .item && recorded.contains($0) } ?? .item
    }

    func verdict(for price: Decimal) -> Verdict? {
        // 底値と同額なら底値を優先し、上限と同額なら買いどきに含める
        if let bottom, price <= bottom { return .bottom }
        guard let buyTimeCeiling else { return nil }
        return price <= buyTimeCeiling ? .buyTime : .expensive
    }
}

struct PriceStats {
    let minimum: Decimal?
    let median: Decimal?

    init(_ records: [PriceRecord], basis: PriceBasis = .item) {
        let prices = records.compactMap { $0.price(for: basis) }.sorted()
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

    static func before(_ day: Int, in records: [PriceRecord], basis: PriceBasis = .item) -> Self {
        let start = RecordDay.offset(day, by: -90)
        return Self(records.filter { start <= $0.day && $0.day < day }, basis: basis)
    }

    // 店頭での判断には、その日すでに保存した価格も含める
    // 90日前の同じ日付（12月9日なら9月10日）から当日までを対象にする
    static func through(_ day: Int, in records: [PriceRecord], basis: PriceBasis = .item) -> Self {
        let start = RecordDay.offset(day, by: -90)
        return Self(records.filter { start <= $0.day && $0.day <= day }, basis: basis)
    }
}
