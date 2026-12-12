// バックアップの書き出しと、検証済みデータの一括復元

import Foundation
import SwiftData

struct SokoneBackup: Codable {
    static let productName = "Sokone"
    static let currentVersion = 1

    var productName: String
    var version: Int
    var exportedAt: Date
    var products: [ProductBackup]
    var tags: [TagBackup]
    var stores: [StoreBackup]
    var records: [RecordBackup]

    struct ProductBackup: Codable {
        var id: UUID
        var name: String
        var capacity: String
        var unit: String
        var listPrice: Int?
        var target: Int?
        var priceTaxRate: Int?
        var priceContentData: Data?
        var lastSelectedStoreID: UUID?
        var tagNames: String?
        var manualOrder: Int?
        var memo: String?
        var viewCount: Int?
        var archived: Bool
    }

    struct TagBackup: Codable {
        var key: String
        var name: String
    }

    struct StoreBackup: Codable {
        var id: UUID
        var name: String
        var address: String
        var phone: String
        var archived: Bool
        var pricingData: Data?
    }

    struct RecordBackup: Codable {
        var id: UUID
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
        var wasPurchased: Bool?
        var memo: String?
        var calculationVersion: Int
        var createdAt: Date
    }
}

extension SokoneBackup.ProductBackup {
    init(_ p: Product) {
        self.init(id: p.id, name: p.name, capacity: p.capacity, unit: p.unit, listPrice: p.listPrice, target: p.target,
                  priceTaxRate: p.priceTaxRate, priceContentData: p.priceContentData,
                  lastSelectedStoreID: p.lastSelectedStoreID, tagNames: p.tagNames, manualOrder: p.manualOrder,
                  memo: p.memo, viewCount: p.viewCount, archived: p.archived)
    }

    func apply(to p: Product) {
        p.name = name
        p.capacity = capacity
        p.unit = unit
        p.listPrice = listPrice
        p.target = target
        p.priceTaxRate = priceTaxRate
        p.priceContentData = priceContentData
        p.lastSelectedStoreID = lastSelectedStoreID
        p.tagNames = tagNames
        p.manualOrder = manualOrder
        p.memo = memo
        p.viewCount = viewCount
        p.archived = archived
    }
}

extension SokoneBackup.StoreBackup {
    init(_ s: Store) {
        self.init(id: s.id, name: s.name, address: s.address, phone: s.phone, archived: s.archived,
                  pricingData: s.pricingData)
    }

    func apply(to s: Store) {
        s.name = name
        s.address = address
        s.phone = phone
        s.archived = archived
        s.pricingData = pricingData
    }
}

extension SokoneBackup.RecordBackup {
    init(_ r: PriceRecord) {
        self.init(id: r.id, productID: r.productID, storeID: r.storeID, day: r.day, listPrice: r.listPrice,
                  inputData: r.inputData, resultData: r.resultData, quantity: r.quantity, total: r.total,
                  effectiveTotal: r.effectiveTotal, isDirect: r.isDirect, wasPurchased: r.wasPurchased, memo: r.memo,
                  calculationVersion: r.calculationVersion, createdAt: r.createdAt)
    }

    func makeRecord() -> PriceRecord {
        PriceRecord(id: id, productID: productID, storeID: storeID, day: day, listPrice: listPrice,
                    inputData: inputData, resultData: resultData, quantity: quantity, total: total,
                    effectiveTotal: effectiveTotal, isDirect: isDirect, wasPurchased: wasPurchased, memo: memo,
                    calculationVersion: calculationVersion, createdAt: createdAt)
    }

    func apply(to r: PriceRecord) {
        // 取り込みで店舗や保存時刻が変わったら、元の端末内の測位結果を無効にする
        if r.storeID != storeID || r.createdAt != createdAt { r.storeLocationData = nil }
        r.productID = productID
        r.storeID = storeID
        r.day = day
        r.listPrice = listPrice
        r.inputData = inputData
        r.resultData = resultData
        r.quantity = quantity
        r.total = total
        r.effectiveTotal = effectiveTotal
        r.isDirect = isDirect
        r.wasPurchased = wasPurchased
        r.memo = PriceRecord.normalizedMemo(memo)
        r.calculationVersion = calculationVersion
        r.createdAt = createdAt
    }
}

extension CatalogMutation {
    // 記録の書き換えを取り消すときは、書き出し対象外の測位結果も戻す
    mutating func preserve(_ record: PriceRecord) {
        let original = SokoneBackup.RecordBackup(record)
        let location = record.storeLocationData
        preserve {
            original.apply(to: record)
            record.memo = original.memo
            record.storeLocationData = location
        }
    }
}

@MainActor
extension SokoneBackup {
    struct RestoreResult: Equatable {
        let productCount: Int
        let storeCount: Int
        let recordAdded: Int
        let recordUpdated: Int
    }

    enum RestoreError: LocalizedError, Equatable {
        case notBackup, newerVersion, productLimit, duplicateEntries, invalidTag, brokenReference, invalidRecord

        var errorDescription: String? {
            switch self {
            case .notBackup: String(localized: "底値メモのバックアップではありません")
            case .newerVersion: String(localized: "新しいバージョンの底値メモで書き出したファイルです\n\nアプリを更新してから読み込んでください")
            case .productLimit: Product.registrationLimitMessage
            case .duplicateEntries: String(localized: "バックアップに同じIDのデータが複数あります")
            case .invalidTag: String(localized: "タグ名と検索用の名前が一致しないデータがあります")
            case .brokenReference: String(localized: "見つからない商品や店舗を参照する記録があります")
            case .invalidRecord: String(localized: "日付・数量・価格データが正しくない記録があります")
            }
        }
    }

    static func snapshot(in context: ModelContext) throws -> SokoneBackup {
        // 測位結果を含めず、現在の保存形式のまま書き出す
        try SokoneBackup(productName: productName, version: currentVersion, exportedAt: .now,
                         products: context.fetch(FetchDescriptor<Product>()).map(ProductBackup.init),
                         tags: context.fetch(FetchDescriptor<ProductTag>()).map { TagBackup(key: $0.key, name: $0.name) },
                         stores: context.fetch(FetchDescriptor<Store>()).map(StoreBackup.init),
                         records: context.fetch(FetchDescriptor<PriceRecord>()).map(RecordBackup.init))
    }

    static func decode(_ data: Data) throws -> SokoneBackup {
        guard let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.productName == productName, 1 <= backup.version else { throw RestoreError.notBackup }
        guard backup.version <= currentVersion else { throw RestoreError.newerVersion }
        return backup
    }

    func expiredRecordCount(before cutoff: Int) -> Int {
        records.lazy.filter { $0.day < cutoff }.count
    }

    static func restore(_ data: Data, in context: ModelContext,
                        persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> RestoreResult {
        try decode(data).restore(in: context, persist: persist)
    }

    func restore(in context: ModelContext, keepingRecordsFrom cutoff: Int? = nil,
                 persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> RestoreResult {
        let backup = self
        // 一覧の取得や検証を済ませるまで、既存のデータは変更しない
        let products = try Self.index(context.fetch(FetchDescriptor<Product>()), by: \.id)
        let tags = try Self.index(context.fetch(FetchDescriptor<ProductTag>()), by: \.key)
        let stores = try Self.index(context.fetch(FetchDescriptor<Store>()), by: \.id)
        let records = try Self.index(context.fetch(FetchDescriptor<PriceRecord>()), by: \.id)
        let incomingProducts = try Self.index(backup.products, by: \.id)
        let incomingStores = try Self.index(backup.stores, by: \.id)
        _ = try Self.index(backup.tags, by: \.key)
        _ = try Self.index(backup.records, by: \.id)
        // タグ一覧と商品への割り当てが、復元後も同じ検索キーで結び付くようにする
        guard backup.tags.allSatisfy({ !$0.key.isEmpty && $0.key == searchKey($0.name) }) else {
            throw RestoreError.invalidTag
        }

        var archiveStates = products.mapValues(\.archived)
        let activeCount = archiveStates.values.lazy.filter { !$0 }.count
        archiveStates.merge(incomingProducts.mapValues(\.archived)) { _, new in new }
        guard archiveStates.values.lazy.filter({ !$0 }).count <= max(activeCount, Product.registrationLimit) else {
            throw RestoreError.productLimit
        }

        let storeIDs = Set(stores.keys).union(incomingStores.keys).union([Store.unknownID])
        try backup.validateRecords(productIDs: Set(archiveStates.keys), storeIDs: storeIDs)
        // 復元前に案内した日付を基準にし、期限外の記録は上書きや追加の対象にしない
        let recordsToRestore = cutoff.map { cutoff in backup.records.filter { cutoff <= $0.day } } ?? backup.records

        // 取り込み前の変更を確定し、復元に失敗した場合に復元分だけを取り消す
        if context.hasChanges { try context.save() }
        return try context.performCatalogMutation(.all, persist: persist) { mutation in
            for item in backup.products {
                let product: Product
                if let existing = products[item.id] {
                    let original = ProductBackup(existing)
                    mutation.preserve { original.apply(to: existing) }
                    product = existing
                } else {
                    product = Product(name: item.name)
                    product.id = item.id
                    context.insert(product)
                }
                item.apply(to: product)
                // 廃止済みの店舗への前回選択は空欄に戻す
                if let previous = product.lastSelectedStoreID, !storeIDs.contains(previous) {
                    product.lastSelectedStoreID = nil
                }
            }
            for item in backup.tags {
                if let tag = tags[item.key] {
                    mutation.preserve(tag, \.name)
                    tag.name = item.name
                } else {
                    let tag = ProductTag(name: item.name)
                    tag.key = item.key
                    context.insert(tag)
                }
            }
            // 「未選択」の固定IDは店舗マスターとして作らない
            for item in backup.stores where item.id != Store.unknownID {
                let store: Store
                if let existing = stores[item.id] {
                    let original = StoreBackup(existing)
                    mutation.preserve { original.apply(to: existing) }
                    store = existing
                } else {
                    store = Store(name: item.name)
                    store.id = item.id
                    context.insert(store)
                }
                item.apply(to: store)
            }
            var recordAdded = 0
            for item in recordsToRestore {
                if let record = records[item.id] {
                    mutation.preserve(record)
                    item.apply(to: record)
                } else {
                    context.insert(item.makeRecord())
                    recordAdded += 1
                }
            }
            // 復元では利用プランの上限を超える価格履歴も保持する
            return RestoreResult(productCount: backup.products.count,
                                 storeCount: backup.stores.lazy.filter { $0.id != Store.unknownID }.count,
                                 recordAdded: recordAdded, recordUpdated: recordsToRestore.count - recordAdded)
        }
    }

    private static func index<Value, Key: Hashable>(_ values: [Value], by key: KeyPath<Value, Key>) throws -> [Key: Value] {
        var result: [Key: Value] = [:]
        for value in values {
            let id = value[keyPath: key]
            guard result[id] == nil else { throw RestoreError.duplicateEntries }
            result[id] = value
        }
        return result
    }

    private func validateRecords(productIDs: Set<UUID>, storeIDs: Set<UUID>) throws {
        let decoder = JSONDecoder()
        for record in records {
            guard productIDs.contains(record.productID), storeIDs.contains(record.storeID) else {
                throw RestoreError.brokenReference
            }
            guard (10101...99991231).contains(record.day), RecordDay.key(RecordDay.date(record.day)) == record.day,
                  0 < record.quantity, 0 <= record.total, 0 < record.calculationVersion,
                  record.calculationVersion <= PriceCalculator.currentVersion else {
                throw RestoreError.invalidRecord
            }
            // 初期版の計算結果を読めない場合は、現行の表示と同じく保存済みの整数金額を使う
            let result = try? decoder.decode(PriceResult.self, from: record.resultData)
            if let result {
                let storedWholeYen = Decimal(record.total)
                guard result.quantity == record.quantity, storedWholeYen <= result.total,
                      result.total < storedWholeYen + 1 else { throw RestoreError.invalidRecord }
            }
            if 1 < record.calculationVersion {
                // 復元後の表示と再編集で、数量と入力方式が食い違わないようにする
                guard result != nil, let input = try? decoder.decode(PriceInput.self, from: record.inputData),
                      yenInput(input.quantity) == record.quantity, (input.mode == .direct) == record.isDirect else {
                    throw RestoreError.invalidRecord
                }
            }
        }
    }
}
