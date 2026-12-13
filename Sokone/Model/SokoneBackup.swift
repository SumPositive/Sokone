// バックアップの書き出しと、検証済みデータの一括復元

import Foundation
import SwiftData

struct SokoneBackup: Codable, Sendable {
    static let productName = "Sokone"
    static let currentVersion = 1
    static let compressionRange = 10...1000

    var productName: String
    var version: Int
    var exportedAt: Date
    // 写真に対応する前のバックアップを読み込んでも、端末にある添付は保持する
    var includesPhotoReferences: Bool?
    var products: [ProductBackup]
    var tags: [TagBackup]
    var stores: [StoreBackup]
    var records: [RecordBackup]

    struct ProductBackup: Codable, Sendable {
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

    struct TagBackup: Codable, Sendable {
        var key: String
        var name: String
    }

    struct StoreBackup: Codable, Sendable {
        var id: UUID
        var name: String
        var address: String
        var phone: String
        var archived: Bool
        var pricingData: Data?
    }

    struct RecordBackup: Codable, Sendable, Equatable {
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
        // 旧バックアップでは写真参照を省略できる
        var photo: RecordPhotoReference?
        var additionalPhotos: [RecordPhotoReference]?

        // 旧形式と同じ場所に先頭の写真を残し、追加分を別に保持する
        var photos: [RecordPhotoReference] {
            get { (photo.map { [$0] } ?? []) + (additionalPhotos ?? []) }
            set {
                photo = newValue.first
                let rest = Array(newValue.dropFirst())
                additionalPhotos = rest.isEmpty ? nil : rest
            }
        }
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
        let photos = r.photoReferences
        self.init(id: r.id, productID: r.productID, storeID: r.storeID, day: r.day, listPrice: r.listPrice,
                  inputData: r.inputData, resultData: r.resultData, quantity: r.quantity, total: r.total,
                  effectiveTotal: r.effectiveTotal, isDirect: r.isDirect, wasPurchased: r.wasPurchased,
                  memo: r.memo, photo: photos.first, additionalPhotos: 1 < photos.count ? Array(photos.dropFirst()) : nil,
                  calculationVersion: r.calculationVersion, createdAt: r.createdAt)
    }

    func makeRecord() -> PriceRecord {
        let record = PriceRecord(id: id, productID: productID, storeID: storeID, day: day, listPrice: listPrice,
                                 inputData: inputData, resultData: resultData, quantity: quantity, total: total,
                                 effectiveTotal: effectiveTotal, isDirect: isDirect, wasPurchased: wasPurchased,
                                 memo: memo, calculationVersion: calculationVersion, createdAt: createdAt)
        record.photoReferences = photos
        return record
    }

    func apply(to r: PriceRecord, restoringPhoto: Bool = true) {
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
        if restoringPhoto { r.photoReferences = photos }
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
        case notBackup, newerVersion, duplicateEntries, invalidTag, brokenReference, invalidRecord

        var errorDescription: String? {
            switch self {
            case .notBackup: String(localized: "底値メモのバックアップではありません")
            case .newerVersion: String(localized: "新しいバージョンの底値メモで書き出したファイルです\n\nアプリを更新してから読み込んでください")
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
                         includesPhotoReferences: true,
                         products: context.fetch(FetchDescriptor<Product>()).map(ProductBackup.init),
                         tags: context.fetch(FetchDescriptor<ProductTag>()).map { TagBackup(key: $0.key, name: $0.name) },
                         stores: context.fetch(FetchDescriptor<Store>()).map(StoreBackup.init),
                         records: context.fetch(FetchDescriptor<PriceRecord>()).map(RecordBackup.init))
    }

    // 保存済みの値だけを使い、手動・自動ともメインアクターの外でJSONに変換する
    nonisolated func exportData() throws -> Data {
        var export = self
        let localIDs = Set(export.records.flatMap(\.photos)
            .filter { $0.cloudIdentifier == nil }.map(\.localIdentifier))
        let cloudIDs = RecordPhotoLibrary.cloudIdentifiers(for: Array(localIDs))
        if !cloudIDs.isEmpty {
            for index in export.records.indices {
                export.records[index].photos = export.records[index].photos.map { photo in
                    var updated = photo
                    if updated.cloudIdentifier == nil {
                        updated.cloudIdentifier = cloudIDs[photo.localIdentifier]
                    }
                    return updated
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(export)
    }

    static func decode(_ data: Data) throws -> SokoneBackup {
        guard let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.productName == productName, 1 <= backup.version else { throw RestoreError.notBackup }
        guard backup.version <= currentVersion else { throw RestoreError.newerVersion }
        return backup
    }

    enum CompressionError: Error, Equatable {
        case invalidCount, pendingChanges, recordsChanged
    }

    func compressRecords(in context: ModelContext, keeping count: Int, productID: UUID? = nil,
                         persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> Int {
        guard Self.compressionRange.contains(count) else { throw CompressionError.invalidCount }
        // 圧縮が失敗しても、別の操作の変更を巻き戻さない
        guard !context.hasChanges else { throw CompressionError.pendingChanges }
        let backedUp = try Self.index(records, by: \.id)
        var descriptor = FetchDescriptor<PriceRecord>(sortBy: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                                              SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
        if let productID { descriptor.predicate = #Predicate { $0.productID == productID } }
        let current = try context.fetch(descriptor)
        var counts: [UUID: Int] = [:]
        let candidates = current.filter { record in
            counts[record.productID, default: 0] += 1
            return count < counts[record.productID, default: 0]
        }
        let removable: [PriceRecord]
        if productID != nil {
            // 対象商品を上限まで減らすときは、削除候補がすべてファイルに含まれることを確認する
            guard candidates.allSatisfy({ backedUp[$0.id] == RecordBackup($0) }) else {
                throw CompressionError.recordsChanged
            }
            removable = candidates
        } else {
            // まとめて圧縮するときは、書き出し中に追加・変更された記録を残す
            removable = candidates.filter { backedUp[$0.id] == RecordBackup($0) }
        }
        guard !removable.isEmpty else { return 0 }
        return try context.performCatalogMutation(.records, persist: persist) { _ in
            for record in removable { context.delete(record) }
            return removable.count
        }
    }

    static func restore(_ data: Data, in context: ModelContext, plan: RecordPlan,
                        persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> RestoreResult {
        try decode(data).restore(in: context, plan: plan, persist: persist)
    }

    func restore(in context: ModelContext, plan: RecordPlan,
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

        if let limit = plan.catalogLimit {
            try Self.validateCatalogLimit(.product, limit: limit, existing: products.mapValues(\.archived),
                                          incoming: incomingProducts.mapValues(\.archived))
            try Self.validateCatalogLimit(.store, limit: limit, existing: stores.mapValues(\.archived),
                                          incoming: incomingStores.mapValues(\.archived))
        }
        let productIDs = Set(products.keys).union(incomingProducts.keys)
        let storeIDs = Set(stores.keys).union(incomingStores.keys).union([Store.unknownID])
        try backup.validateRecords(productIDs: productIDs, storeIDs: storeIDs)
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
            for item in backup.records {
                if let record = records[item.id] {
                    mutation.preserve(record)
                    item.apply(to: record, restoringPhoto: backup.includesPhotoReferences == true || !item.photos.isEmpty)
                } else {
                    context.insert(item.makeRecord())
                    recordAdded += 1
                }
            }
            // 復元では利用プランの上限を超える価格履歴も保持する
            return RestoreResult(productCount: backup.products.count,
                                 storeCount: backup.stores.lazy.filter { $0.id != Store.unknownID }.count,
                                 recordAdded: recordAdded, recordUpdated: backup.records.count - recordAdded)
        }
    }

    private static func validateCatalogLimit(_ kind: CatalogRegistrationKind, limit: Int,
                                             existing: [UUID: Bool], incoming: [UUID: Bool]) throws {
        // 上限を超えた既存データの更新は許可し、新規登録・解除で表示枠が増える場合だけ検証する
        guard incoming.contains(where: { id, archived in
            !archived && existing[id] != false && (kind != .store || id != Store.unknownID)
        }) else { return }
        let merged = existing.merging(incoming) { _, new in new }
        let activeCount = merged.lazy.filter { id, archived in
            !archived && (kind != .store || id != Store.unknownID)
        }.count
        if limit < activeCount {
            throw CatalogRegistrationLimit(kind: kind, limit: limit, count: activeCount, isRestoring: true)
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
            let photos = record.photos
            guard photos.count <= RecordPlan.plus.photoLimit,
                  Set(photos.map(\.id)).count == photos.count,
                  photos.allSatisfy({ !$0.id.isEmpty }) else { throw RestoreError.invalidRecord }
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
