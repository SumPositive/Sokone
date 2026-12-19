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
    // 次回の価格入力に使う商品ごとの税率
    var priceTaxRate: Int?
    // 次回の記録で選択済みにする店舗
    var lastSelectedStoreID: UUID?
    // 追加前の商品もそのまま読み込めるよう、タグと並び順は任意項目とする
    var tagNames: String?
    var manualOrder: Int?
    // 商品一覧にも表示する商品ごとのメモ
    var memo: String?
    var archived = false

    init(name: String) {
        id = UUID()
        // 商品の追加経路にかかわらず、名前の前後の空白・改行を除く
        self.name = clean(name)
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
    // 既存店舗にはメモがないため、任意項目として保存する
    var memo: String?
    var archived = false
    var pricingData: Data?
    // 自動選択に使う支店の位置と利用日。端末内に保存し、バックアップには含めない
    var branchLocationData: Data?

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

// 写真本体は写真ライブラリに置き、参照に必要な識別子だけを保存する
struct RecordPhotoReference: Codable, Hashable, Identifiable, Sendable {
    let localIdentifier: String
    var cloudIdentifier: Data?
    var id: String { localIdentifier }
}

@Model
final class PriceRecord {
    // 商品ごとの履歴（記録日・登録日時の順）と、店舗の削除・集計で使う検索を速くする
    #Index<PriceRecord>([\.productID, \.day, \.createdAt], [\.storeID])

    static let memoLimit = 100

    @Attribute(.unique) var id: UUID
    var productID: UUID
    var storeID: UUID
    var day: Int
    var inputData: Data
    var resultData: Data
    var quantity: Int
    var total: Int
    var effectiveTotal: Int
    var isDirect: Bool
    // 比較に使う税込合計を1銭単位で持ち、一覧や集計で計算結果のJSONを読まずに済ませる
    // 追加前の記録では空のため、起動時に保存済みの計算結果から補う
    var totalCents: Int?
    // 旧記録は購入したか分からないため、購入回数に加えない
    var wasPurchased: Bool?
    // 既存の価格記録にはメモがないため、任意項目として保存する
    var memo: String?
    var photoLocalIdentifier: String?
    var photoCloudIdentifier: Data?
    var additionalPhotoReferencesData: Data?
    // 「未選択」の測位結果と、店舗側に移す前の旧版の測位結果
    var storeLocationData: Data?
    var calculationVersion = 1
    var createdAt: Date

    var photoReferences: [RecordPhotoReference] {
        get {
            // 以前の記録も最初の1枚として読み込み、添付順を保つ
            guard let photoLocalIdentifier else { return [] }
            let first = RecordPhotoReference(localIdentifier: photoLocalIdentifier, cloudIdentifier: photoCloudIdentifier)
            let rest = additionalPhotoReferencesData.flatMap {
                try? JSONDecoder().decode([RecordPhotoReference].self, from: $0)
            } ?? []
            return [first] + rest
        }
        set {
            photoLocalIdentifier = newValue.first?.localIdentifier
            photoCloudIdentifier = newValue.first?.cloudIdentifier
            let rest = Array(newValue.dropFirst())
            additionalPhotoReferencesData = rest.isEmpty ? nil : try? JSONEncoder().encode(rest)
        }
    }

    init(productID: UUID, storeID: UUID, day: Int, input: PriceInput, result: PriceResult) throws {
        id = UUID()
        self.productID = productID
        self.storeID = storeID
        self.day = day
        inputData = try JSONEncoder().encode(input.selectedInput)
        resultData = try JSONEncoder().encode(result)
        quantity = result.quantity
        total = wholeYen(result.total)
        effectiveTotal = wholeYen(result.effectiveTotal)
        totalCents = PriceRecord.cents(result.total)
        isDirect = input.mode == .direct
        createdAt = Date()
        calculationVersion = PriceCalculator.currentVersion
    }

    /// バックアップから復元する。計算し直さず、保存時の内容をそのまま戻す
    init(id: UUID, productID: UUID, storeID: UUID, day: Int, inputData: Data, resultData: Data,
         quantity: Int, total: Int, effectiveTotal: Int, isDirect: Bool, wasPurchased: Bool?,
         memo: String? = nil, calculationVersion: Int, createdAt: Date) {
        self.id = id
        self.productID = productID
        self.storeID = storeID
        self.day = day
        self.inputData = inputData
        self.resultData = resultData
        self.quantity = quantity
        self.total = total
        totalCents = PriceRecord.cents(fromResultData: resultData, total: total)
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

    // 計算結果の保存と、比較用の金額を常に同時に更新する
    func setResult(_ result: PriceResult) throws {
        resultData = try JSONEncoder().encode(result)
        quantity = result.quantity
        total = wholeYen(result.total)
        effectiveTotal = wholeYen(result.effectiveTotal)
        totalCents = Self.cents(result.total)
    }

    // 税込合計は円未満2桁までなので、100倍して整数になる場合だけ保存する
    static func cents(_ total: Decimal) -> Int? {
        var scaled = total * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded == scaled, 0 <= rounded, rounded <= Decimal(Int32.max) else { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }

    // 初期版の計算結果を読めない記録は、表示と同じく保存済みの整数金額を使う
    static func cents(fromResultData data: Data, total: Int) -> Int? {
        let result = try? JSONDecoder().decode(PriceResult.self, from: data)
        return cents(result?.total ?? Decimal(total))
    }

    var input: PriceInput? { try? JSONDecoder().decode(PriceInput.self, from: inputData) }
    var result: PriceResult? { try? JSONDecoder().decode(PriceResult.self, from: resultData) }
    // 比較用の金額を優先し、補完前の記録は保存済みの計算結果から読む
    var taxInclusiveTotal: Decimal {
        if let totalCents { return Decimal(totalCents) / 100 }
        return result?.total ?? Decimal(total)
    }
    var taxInclusiveUnitPrice: Decimal { taxInclusiveTotal / Decimal(quantity) }

    // 容量換算は記録した容量と税込支払総額から求める
    var capacityBreakdown: String? { input?.capacityBreakdown(paymentTotal: taxInclusiveTotal) }

    // 旧記録に数量がある場合も、商品1点分の税込価格で比較する
    var comparablePrice: Decimal? { 0 < quantity ? taxInclusiveUnitPrice : nil }

    // 商品一覧と価格の推移で、買い値に使える購入記録の条件を揃える
    var hasComparablePurchase: Bool { wasPurchased == true && 0 < quantity }

    // 同じ商品の履歴から、最後に購入した記録の容量だけを引き継ぐ
    static func latestPurchasedCapacity(in records: [PriceRecord]) -> String? {
        let purchase = records.lazy.filter(\.hasComparablePurchase)
            .max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
        guard let capacity = purchase?.input?.comparisonCapacity,
              let amount = unsignedDecimal(capacity), 0 < amount else { return nil }
        return capacity
    }
}

// 保存形式の版。初回リリースの形を V1 とし、以後の変更は新しい版と移行計画で行う
// 次に保存形式を変えるときは、現在のモデルを V1 の中に写してから V2 を作り、
// SokoneMigrationPlan（schemas: [V1, V2]）を ModelContainer に渡す
enum SokoneSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [Product.self, ProductTag.self, Store.self, PriceRecord.self]
    }
}

extension ModelContext {
    // 商品に付いたタグは必ずタグ一覧にも登録し、タグ一覧を件数・候補の唯一の基準にする
    // 未保存の追加分も含めて調べるため、復元の途中でも使える
    @discardableResult
    func insertMissingTagMasters() throws -> Int {
        var known = Set(try fetch(FetchDescriptor<ProductTag>()).map(\.key))
        var added = 0
        for product in try fetch(FetchDescriptor<Product>()) {
            for name in product.tags {
                let key = searchKey(name)
                guard !key.isEmpty, known.insert(key).inserted else { continue }
                insert(ProductTag(name: name))
                added += 1
            }
        }
        return added
    }

    // 比較用の金額を持たない記録に、保存済みの計算結果から値を補う
    @discardableResult
    func fillMissingTotalCents() throws -> Int {
        let records = try fetch(FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.totalCents == nil }))
        var filled = 0
        for record in records {
            guard let cents = PriceRecord.cents(fromResultData: record.resultData, total: record.total) else { continue }
            record.totalCents = cents
            filled += 1
        }
        if hasChanges { try save() }
        return filled
    }
}

// プランごとに商品1件あたりの記録上限と、商品・店舗の登録上限を定める
enum RecordPlan: String, Identifiable {
    case free, advertising, plus

    var id: Self { self }

    var recordLimitPerProduct: Int? {
        switch self {
        case .free: 10
        case .advertising: 30
        case .plus: nil
        }
    }

    var catalogLimit: Int? {
        switch self {
        case .free: 5
        case .advertising: 20
        case .plus: nil
        }
    }

    // プラン変更後も保存済みの添付は残し、この上限で新規追加だけを制限する
    var photoLimit: Int { self == .plus ? 5 : 1 }

    var showsAds: Bool { self == .advertising }
}

enum CatalogRegistrationKind: Equatable {
    case product, store

    func activeCount(in context: ModelContext) throws -> Int {
        switch self {
        case .product:
            return try context.fetchCount(FetchDescriptor<Product>(predicate: #Predicate { !$0.archived }))
        case .store:
            // 固定候補の「未選択」は、旧データに存在していても上限に数えない
            let unknownID = Store.unknownID
            return try context.fetchCount(FetchDescriptor<Store>(predicate: #Predicate {
                !$0.archived && $0.id != unknownID
            }))
        }
    }

    func requireSlot(in context: ModelContext, plan: RecordPlan) throws {
        guard let limit = plan.catalogLimit else { return }
        let count = try activeCount(in: context)
        if limit <= count {
            throw CatalogRegistrationLimit(kind: self, limit: limit, count: count)
        }
    }
}

struct CatalogRegistrationLimit: LocalizedError, Equatable {
    let kind: CatalogRegistrationKind
    let limit: Int
    let count: Int

    var errorDescription: String? { message() }

    func message(forUnarchiving: Bool = false) -> String {
        // 先頭行に件数をまとめ、操作に合った案内を次の行に置く
        let summary = String(localized: "現在\(count)件／上限\(limit)件")
        let required = count - limit + 1
        let detail: String
        switch kind {
        case .product:
            detail = forUnarchiving
                ? String(localized: "商品を\(required)件アーカイブすると、1件分の空きができます。")
                : String(localized: "商品を\(required)件アーカイブすると、1件追加できます。")
        case .store:
            detail = forUnarchiving
                ? String(localized: "店舗を\(required)件アーカイブすると、1件分の空きができます。")
                : String(localized: "店舗を\(required)件アーカイブすると、1件追加できます。")
        }
        return summary + "\n" + detail
    }
}

enum RecordCapacityError: Error, Equatable {
    case needsChoice(count: Int)
    case alreadyOverLimit(count: Int)
    case missingOldestRecord
}

// 並べ替え済みの記録を先頭から表示し、続きを指定件数ずつ追加する
struct RecordListBatch {
    enum Size: Int {
        case standard = 100
        #if DEBUG
        case compact = 10
        static let debugPreferenceKey = "debug.recordListPageSize"
        #endif
    }

    let visibleCount: Int
    let nextCount: Int?

    init(requestedCount: Int? = nil, recordCount: Int, size: Size = .standard) {
        visibleCount = min(requestedCount ?? size.rawValue, recordCount)
        let remaining = recordCount - visibleCount
        nextCount = 0 < remaining ? visibleCount + min(size.rawValue, remaining) : nil
    }
}

// 一覧に影響する保存だけ、変更したデータの種類を画面に伝える
struct CatalogChanges: OptionSet {
    let rawValue: Int
    static let products = Self(rawValue: 1)
    static let tags = Self(rawValue: 2)
    static let stores = Self(rawValue: 4)
    static let records = Self(rawValue: 8)
    static let all: Self = [.products, .tags, .stores, .records]
    static let didSave = Notification.Name("catalogDidSave")

    static func inNotification(_ notification: Notification) -> Self {
        notification.userInfo?["changes"] as? Self ?? []
    }
}

// 変更前の値を保持し、保存失敗時に画面が参照中のモデルにも書き戻す
struct CatalogMutation {
    private var restorations: [() -> Void] = []

    mutating func preserve(_ restore: @escaping () -> Void) {
        restorations.append(restore)
    }

    mutating func preserve<Model: AnyObject, Value>(_ model: Model, _ keyPath: ReferenceWritableKeyPath<Model, Value>) {
        let previousValue = model[keyPath: keyPath]
        preserve { model[keyPath: keyPath] = previousValue }
    }

    fileprivate func restoreValues() {
        for restore in restorations.reversed() { restore() }
    }
}

extension ModelContext {
    func saveCatalogChanges(_ changes: CatalogChanges,
                            persist: (ModelContext) throws -> Void = { try $0.save() }) throws {
        // 保存に成功した変更だけを一覧へ通知する
        try persist(self)
        if !changes.isEmpty {
            NotificationCenter.default.post(name: CatalogChanges.didSave, object: self, userInfo: ["changes": changes])
        }
    }

    // 複数の変更を一度に保存し、処理の途中で失敗した場合もまとめて戻す
    func performCatalogMutation<T>(_ changes: CatalogChanges,
                                   persist: (ModelContext) throws -> Void = { try $0.save() },
                                   _ mutate: (inout CatalogMutation) throws -> T) throws -> T {
        // 失敗時の rollback は未保存の変更をすべて捨てるため、
        // この操作より前の変更は先に確定し、取り消す範囲をこの操作だけにする
        if hasChanges { try save() }
        var mutation = CatalogMutation()
        do {
            let value = try mutate(&mutation)
            try saveCatalogChanges(changes, persist: persist)
            return value
        } catch {
            // 値を先に戻し、SwiftDataには追加と削除の取り消しを任せる
            mutation.restoreValues()
            rollback()
            throw error
        }
    }

    // 商品と紐づく価格記録を1回の保存で削除し、失敗したら両方を戻す
    func deleteProduct(_ product: Product, persist: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let productID = product.id
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.productID == productID })
        try performCatalogMutation([.products, .records], persist: persist) { _ in
            for record in try fetch(descriptor) { delete(record) }
            delete(product)
        }
    }

    // 店舗・価格記録・前回店舗の参照をまとめて保存し、失敗したらすべて戻す
    func deleteStore(_ store: Store, persist: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let storeID = store.id
        let lastSelectedStoreID: UUID? = storeID
        let records = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.storeID == storeID })
        let products = FetchDescriptor<Product>(predicate: #Predicate { $0.lastSelectedStoreID == lastSelectedStoreID })
        try performCatalogMutation([.stores, .records], persist: persist) { mutation in
            for record in try fetch(records) { delete(record) }
            for product in try fetch(products) {
                mutation.preserve(product, \.lastSelectedStoreID)
                product.lastSelectedStoreID = nil
            }
            delete(store)
        }
    }

    // 入力前と保存前の両方で、対象商品の枠と入れ替えの同意を確認する
    func requiresPriceRecordReplacement(for productID: UUID, plan: RecordPlan, canReplaceOldest: Bool) throws -> Bool {
        guard let limit = plan.recordLimitPerProduct else { return false }
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.productID == productID })
        let count = try fetchCount(descriptor)
        guard count <= limit else { throw RecordCapacityError.alreadyOverLimit(count: count) }
        guard count == limit else { return false }
        guard canReplaceOldest else { throw RecordCapacityError.needsChoice(count: count) }
        return true
    }

    // 入れ替えは新規記録と同じ保存で確定する
    func insertPriceRecord(_ record: PriceRecord, plan: RecordPlan, canReplaceOldest: Bool) throws {
        let productID = record.productID
        if try requiresPriceRecordReplacement(for: productID, plan: plan, canReplaceOldest: canReplaceOldest) {
            // 同じ商品の記録から、記録日と登録日時が最も古い1件を選ぶ
            var oldest = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.productID == productID },
                                                       sortBy: [SortDescriptor(\PriceRecord.day),
                                                                SortDescriptor(\PriceRecord.createdAt)])
            oldest.fetchLimit = 1
            guard let recordToReplace = try fetch(oldest).first else { throw RecordCapacityError.missingOldestRecord }
            delete(recordToReplace)
        }
        insert(record)
    }

    // 記録の削除を保存できなければ、一覧と編集画面のどちらでも取り消す
    func deletePriceRecord(_ record: PriceRecord) throws {
        try performCatalogMutation(.records) { _ in
            delete(record)
        }
    }
}

// 日付を暦日の整数として保存し、端末のタイムゾーン変更で記録日がずれないようにする
struct RecordDay {
    // 旅行先などで端末の時差が変わっても、再起動を待たずに現在地の暦日で記録する
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()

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

// 入力が同じ間は、直前の計算結果を画面内で再利用する
final class LastComputedValue<Key: Equatable, Value> {
    private var entry: (key: Key, value: Value)?

    func value(for key: Key, compute: () -> Value) -> Value {
        if let entry, entry.key == key { return entry.value }
        let result = compute()
        entry = (key, result)
        return result
    }
}

struct PriceHistorySnapshot {
    let id = UUID()
    let records: [PriceRecord]
    let prices: [UUID: Decimal]
    let recordsByDay: [Int: [PriceRecord]]

    init(records: [PriceRecord]) {
        // JSONの展開は履歴が変わったときに1件につき一度だけ行う
        let sorted = records.sorted { ($1.day, $1.createdAt) < ($0.day, $0.createdAt) }
        let prices: [UUID: Decimal] = Dictionary(uniqueKeysWithValues: sorted.compactMap { record in
            record.comparablePrice.map { (record.id, $0) }
        })
        self.records = sorted
        self.prices = prices
        self.recordsByDay = Dictionary(grouping: sorted, by: \.day).mapValues { records in
            records.sorted { left, right in
                switch (prices[left.id], prices[right.id]) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return right.createdAt < left.createdAt
                }
            }
        }
    }
}

final class PriceHistoryCache {
    private struct RecordKey: Equatable {
        let id: UUID
        let modelID: PersistentIdentifier
        let storeID: UUID
        let day: Int
        let createdAt: Date
        let quantity: Int
        let total: Int
        let result: Data
        let purchased: Bool?
    }

    private struct ReferenceKey: Equatable {
        let snapshotID: UUID
        let day: Int
    }

    private let snapshots = LastComputedValue<[RecordKey], PriceHistorySnapshot>()
    private let references = LastComputedValue<ReferenceKey, PriceTrendReference>()
    private let throughStats = LastComputedValue<ReferenceKey, PriceStats>()
    private let beforeStats = LastComputedValue<ReferenceKey, PriceStats>()

    func snapshot(for records: [PriceRecord]) -> PriceHistorySnapshot {
        // 店舗名やメモだけの変更では価格を再展開しない
        let key = records.map {
            RecordKey(id: $0.id, modelID: $0.persistentModelID, storeID: $0.storeID,
                      day: $0.day, createdAt: $0.createdAt, quantity: $0.quantity,
                      total: $0.total, result: $0.resultData, purchased: $0.wasPurchased)
        }
        return snapshots.value(for: key) { PriceHistorySnapshot(records: records) }
    }

    func reference(for snapshot: PriceHistorySnapshot, through day: Int) -> PriceTrendReference {
        references.value(for: ReferenceKey(snapshotID: snapshot.id, day: day)) {
            PriceTrendReference(snapshot, through: day)
        }
    }

    func stats(for snapshot: PriceHistorySnapshot, endingOn day: Int, includingDay: Bool) -> PriceStats {
        // 当日を含む比較と当日前の比較で、それぞれ直前の集計結果を使う
        let cache = includingDay ? throughStats : beforeStats
        return cache.value(for: ReferenceKey(snapshotID: snapshot.id, day: day)) {
            let start = RecordDay.offset(day, by: -90)
            let prices = snapshot.records.compactMap { entry -> Decimal? in
                let withinEnd = includingDay ? entry.day <= day : entry.day < day
                return start <= entry.day && withinEnd ? snapshot.prices[entry.id] : nil
            }
            return PriceStats(prices: prices)
        }
    }
}

// 推移グラフと記録フォームで共通の底値と買いどきの上限
struct PriceTrendReference {
    enum Verdict {
        case bottom, buyTime, expensive
    }

    let id = UUID()
    let chartRecords: [PriceRecord]
    let bottom: Decimal?
    let buyTimeCeiling: Decimal?
    static let comparisonDays = 10
    private static let buyTimeLookbackDays = 90
    private static let buyTimeSampleLimit = 5

    init(_ history: PriceHistorySnapshot, through day: Int) {
        var chartRecords: [PriceRecord] = []
        var dayCount = 0
        var bottom: Decimal?
        var purchases: [Decimal] = []
        var recentPrices: [Decimal] = []
        let referenceStart = RecordDay.offset(day, by: 1 - Self.buyTimeLookbackDays)
        for record in history.records where record.day <= day {
            guard let price = history.prices[record.id] else { continue }
            // 描画範囲は画面幅で決め、判定の底値は記録がある直近10日分から求める
            if chartRecords.last?.day != record.day { dayCount += 1 }
            chartRecords.append(record)
            if dayCount <= Self.comparisonDays {
                bottom = min(bottom ?? price, price)
            }
            // 比較日を含む90日間から、購入価格と代わりに使える記録価格を新しい順に集める
            guard referenceStart <= record.day else { continue }
            if purchases.count < Self.buyTimeSampleLimit, record.wasPurchased == true {
                purchases.append(price)
            }
            if recentPrices.count < Self.buyTimeSampleLimit {
                recentPrices.append(price)
            }
        }
        self.chartRecords = chartRecords
        self.bottom = bottom
        // 期間内は購入価格を優先し、記録がなければ期間外の新しい記録を使う
        let sample: [Decimal] = if !purchases.isEmpty {
            purchases
        } else if !recentPrices.isEmpty {
            recentPrices
        } else {
            chartRecords.prefix(Self.buyTimeSampleLimit).compactMap { history.prices[$0.id] }
        }
        buyTimeCeiling = sample.isEmpty ? nil : middlePrice(of: sample.sorted())
    }

    func verdict(for price: Decimal) -> Verdict? {
        // 買いどきの範囲内でも、底値以下なら底値判定を優先する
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
        self.init(prices: records.compactMap(\.comparablePrice))
    }

    init(prices: [Decimal]) {
        let prices = prices.sorted()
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
