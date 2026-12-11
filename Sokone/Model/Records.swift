//
//  商品・店舗と価格履歴
//  価格の根拠を保存し、記録日を基準に比較する
//

import Foundation
import SwiftData

@Model
final class Product {
    static let registrationLimit = 30
    static var registrationLimitMessage: String { String(localized: "表示中の商品は\(registrationLimit)件までです") }
    static var paidPlanNote: String { String(localized: "表示できる商品数を増やせる有料プランを検討中です") }

    @Attribute(.unique) var id: UUID
    var name: String
    // 旧商品やバックアップとの互換性のため、容量の保存欄を残す
    var capacity: String
    var unit: String
    var listPrice: Int?
    // 以前の買う目安は保存済みデータとの互換性のために保持する
    var target: Int?
    // 次回の価格入力に使う商品ごとの税率
    var priceTaxRate: Int?
    // 旧版で保存した内容量の入力設定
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

    var tags: [String] {
        get { (tagNames ?? "").split(separator: "\n").map(String.init) }
        set {
            // 空白だけのタグは保存せず、タグ名の途中の空白は残す
            let names = newValue.map(clean).filter { !$0.isEmpty }
            tagNames = names.isEmpty ? nil : names.joined(separator: "\n")
        }
    }

    func preferredStore(in stores: [Store], history: [PriceRecord]) -> Store? {
        // 最後に選んだ店舗を優先し、使えなければ選択できる店舗の最新記録を使う
        if lastSelectedStoreID == Store.unknownID { return nil }
        let activeStores = Dictionary(uniqueKeysWithValues: stores.lazy.filter { !$0.archived }.map { ($0.id, $0) })
        if let lastSelectedStoreID, let store = activeStores[lastSelectedStoreID] { return store }
        let latest = history.lazy.filter { $0.storeID == Store.unknownID || activeStores[$0.storeID] != nil }
            .max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
        return latest.flatMap { activeStores[$0.storeID] }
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
    // 「未選択」は店舗マスターに作らず、旧記録と同じ固定IDを使う
    static let unknownID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    static var unknownName: String { String(localized: "未選択") }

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
    static let memoLimit = 100
    static let retentionLimit = 100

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
    // 既存の価格記録にはメモがないため、任意項目として保存する
    var memo: String?
    // 店舗選択に使う測位結果。書き出す価格記録には含めない
    var storeLocationData: Data?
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
         memo: String? = nil, calculationVersion: Int, createdAt: Date) {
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
        self.memo = Self.normalizedMemo(memo)
        self.calculationVersion = calculationVersion
        self.createdAt = createdAt
    }

    static func normalizedMemo(_ text: String?) -> String? {
        // 文字数は絵文字も1文字として数え、前後の空白や改行だけを除く
        guard let text else { return nil }
        let value = clean(String(text.prefix(memoLimit)))
        return value.isEmpty ? nil : value
    }

    var input: PriceInput? { try? JSONDecoder().decode(PriceInput.self, from: inputData) }
    var result: PriceResult? { try? JSONDecoder().decode(PriceResult.self, from: resultData) }
    // 保存済みの計算結果から端数込みの金額を読み、旧形式の整数額も使えるようにする
    var taxInclusiveTotal: Decimal { result?.total ?? Decimal(total) }
    var taxInclusiveUnitPrice: Decimal { taxInclusiveTotal / Decimal(quantity) }

    // 旧記録に数量がある場合も、商品1点分の税込価格で比較する
    var comparablePrice: Decimal? { 0 < quantity ? taxInclusiveUnitPrice : nil }
}

extension ModelContext {
    // タグや検索にかかわらず、アーカイブしていない商品を上限に数える
    func hasActiveProductSlot() throws -> Bool {
        let active = FetchDescriptor<Product>(predicate: #Predicate { !$0.archived })
        return try fetchCount(active) < Product.registrationLimit
    }

    // 商品と紐づく価格記録を1回の保存で削除し、失敗したら両方を戻す
    func deleteProduct(_ product: Product) throws {
        let productID = product.id
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.productID == productID })
        do {
            for record in try fetch(descriptor) { delete(record) }
            delete(product)
            try save()
        } catch {
            rollback()
            throw error
        }
    }

    // 新規記録を残し、同じ商品の古い記録の削除を呼び出し側の保存に含める
    func insertPriceRecord(_ record: PriceRecord) throws {
        let productID = record.productID
        let descriptor = FetchDescriptor<PriceRecord>(
            predicate: #Predicate { $0.productID == productID },
            sortBy: [SortDescriptor(\PriceRecord.day, order: .reverse),
                     SortDescriptor(\PriceRecord.createdAt, order: .reverse)]
        )
        // 過去の日付で追加しても、いま保存する記録を含めて100件に収める
        let existing = try fetch(descriptor)
        for oldest in existing.dropFirst(PriceRecord.retentionLimit - 1) { delete(oldest) }
        insert(record)
    }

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

    // 表示言語と地域を保ち、ロケールの暦も西暦にそろえる
    static func gregorianLocale(_ locale: Locale) -> Locale {
        var components = Locale.Components(locale: locale)
        components.calendar = .gregorian
        return Locale(components: components)
    }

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

    /// 日付は原則 yyyy/m/d (曜) で表示する（例: 2026/11/12 (木)）
    static func label(_ key: Int) -> String {
        "\(key / 10_000)/\(key / 100 % 100)/\(key % 100) " + weekdayLabel(date(key))
    }

    // Deferin の表示に揃え、西暦・月日・曜日を分ける
    static func displayParts(_ date: Date) -> (year: String, monthDay: String, weekday: String) {
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        return (String(parts.year ?? 1), "\(parts.month ?? 1)/\(parts.day ?? 1)", weekdayText(parts.weekday ?? 1))
    }

    private static func weekdayLabel(_ date: Date) -> String {
        "(\(weekdayText(calendar.component(.weekday, from: date))))"
    }

    private static func weekdayText(_ weekday: Int) -> String {
        let symbols = ["日", "月", "火", "水", "木", "金", "土"]
        return symbols[weekday - 1]
    }
}

// 推移グラフと記録フォームで共通の底値と買いどきの上限
struct PriceTrendReference {
    enum Verdict {
        case bottom, buyTime, expensive
    }

    let chartRecords: [PriceRecord]
    let bottom: Decimal?
    let buyTimeCeiling: Decimal?
    static let comparisonDays = 10
    private static let purchaseLookbackDays = 90
    private static let maximumPurchases = 5

    init(_ records: [PriceRecord], through day: Int) {
        var chartRecords: [PriceRecord] = []
        var dayCount = 0
        var bottom: Decimal?
        var purchases: [Decimal] = []
        let purchaseStart = RecordDay.offset(day, by: 1 - Self.purchaseLookbackDays)
        for record in records.sorted(by: { ($1.day, $1.createdAt) < ($0.day, $0.createdAt) }) where record.day <= day {
            guard let price = record.comparablePrice else { continue }
            // 描画範囲は画面幅で決め、判定の底値は記録がある直近10日分から求める
            if chartRecords.last?.day != record.day { dayCount += 1 }
            chartRecords.append(record)
            if dayCount <= Self.comparisonDays {
                bottom = min(bottom ?? price, price)
            }
            // グラフの範囲とは別に、比較日を含む90日間の購入を新しい順に最大5件拾う
            if purchaseStart <= record.day, purchases.count < Self.maximumPurchases, record.wasPurchased == true {
                purchases.append(price)
            }
        }
        self.chartRecords = chartRecords
        self.bottom = bottom
        // 2件なら平均、3件以上なら中央値。端数は丸めず判定に使う
        buyTimeCeiling = 2 <= purchases.count ? middlePrice(of: purchases.sorted()) : nil
    }

    func verdict(for price: Decimal) -> Verdict? {
        // 底値と同額なら底値を優先し、上限と同額なら買いどきに含める
        if let bottom, price <= bottom { return .bottom }
        guard let buyTimeCeiling else { return nil }
        return price <= buyTimeCeiling ? .buyTime : .expensive
    }
}

// 偶数件の中央値は中央2件の平均にする
private func middlePrice(of sortedPrices: [Decimal]) -> Decimal {
    let middle = sortedPrices.count / 2
    return sortedPrices.count.isMultiple(of: 2)
        ? (sortedPrices[middle - 1] + sortedPrices[middle]) / 2
        : sortedPrices[middle]
}

struct PriceStats {
    let minimum: Decimal?
    let median: Decimal?

    init(_ records: [PriceRecord]) {
        let prices = records.compactMap(\.comparablePrice).sorted()
        minimum = prices.first
        median = 3 <= prices.count ? middlePrice(of: prices) : nil
    }

    static func before(_ day: Int, in records: [PriceRecord]) -> Self {
        let start = RecordDay.offset(day, by: -90)
        return Self(records.filter { start <= $0.day && $0.day < day })
    }

    // 店頭での判断には、その日すでに保存した価格も含める
    // 90日前の同じ日付（12月9日なら9月10日）から当日までを対象にする
    static func through(_ day: Int, in records: [PriceRecord]) -> Self {
        let start = RecordDay.offset(day, by: -90)
        return Self(records.filter { start <= $0.day && $0.day <= day })
    }
}
