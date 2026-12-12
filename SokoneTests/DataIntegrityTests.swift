// 実データと同じモデルで、バックアップ・保存・削除の境界を確認する

import Foundation
import SwiftData
import XCTest
@testable import Sokone

final class DataIntegrityTests: XCTestCase {
    private enum SimulatedError: Error { case failure }

    @MainActor
    func testBackupRoundTripAndRepeatedRestore() throws {
        let original = try makeContext()
        let (product, store, record) = try seed(original)
        let backup = try SokoneBackup.snapshot(in: original)
        let data = try JSONEncoder().encode(backup)
        let restored = try makeContext()

        let first = try SokoneBackup.restore(data, in: restored)
        XCTAssertEqual(first, .init(productCount: 1, storeCount: 1, recordAdded: 1, recordUpdated: 0))
        let second = try SokoneBackup.restore(data, in: restored)
        XCTAssertEqual(second, .init(productCount: 1, storeCount: 1, recordAdded: 0, recordUpdated: 1))

        let reopened = ModelContext(restored.container)
        let saved = try XCTUnwrap(reopened.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PriceRecord>()), 1)
        XCTAssertEqual(saved.id, record.id)
        XCTAssertEqual(saved.productID, product.id)
        XCTAssertEqual(saved.storeID, store.id)
        XCTAssertEqual(saved.taxInclusiveTotal, Decimal(string: "1211.76"))
        XCTAssertEqual(saved.memo, "特売\n残り2個")
        XCTAssertEqual(saved.wasPurchased, true)
        XCTAssertEqual(saved.input, record.input)
        XCTAssertEqual(saved.calculationVersion, record.calculationVersion)
        XCTAssertNil(saved.storeLocationData)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Product>()).first?.tags, ["食品"])
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Product>()).first?.lastSelectedStoreID, store.id)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<ProductTag>()).first?.name, "食品")
    }

    @MainActor
    func testBackupRejectsInvalidDataBeforeApplyingChanges() throws {
        let context = try makeContext()
        let (product, _, record) = try seed(context)
        let backup = try SokoneBackup.snapshot(in: context)
        let malformed: [(SokoneBackup.RestoreError, (inout SokoneBackup) -> Void)] = [
            (.notBackup, { $0.productName = "DifferentApp" }),
            (.newerVersion, { $0.version += 1 }),
            (.duplicateEntries, { $0.products += Array($0.products.prefix(1)) }),
            (.duplicateEntries, { $0.stores += Array($0.stores.prefix(1)) }),
            (.duplicateEntries, { $0.tags += Array($0.tags.prefix(1)) }),
            (.duplicateEntries, { $0.records += Array($0.records.prefix(1)) }),
            (.invalidTag, { $0.tags[0].key = "異なる検索キー" }),
            (.brokenReference, { $0.records[0].productID = UUID() }),
            (.brokenReference, { $0.records[0].storeID = UUID() }),
            (.invalidRecord, { $0.records[0].quantity = 0 }),
            (.invalidRecord, { $0.records[0].quantity = 2 }),
            (.invalidRecord, { $0.records[0].total = 1 }),
            (.invalidRecord, { $0.records[0].isDirect = false }),
            (.invalidRecord, { $0.records[0].day = 20260230 }),
            (.invalidRecord, { $0.records[0].resultData = Data() }),
            (.invalidRecord, { $0.records[0].inputData = Data() })
        ]
        for (expected, change) in malformed {
            var invalid = backup
            invalid.products[0].name = "上書きされてはいけない名前"
            change(&invalid)
            let data = try JSONEncoder().encode(invalid)
            XCTAssertThrowsError(try SokoneBackup.restore(data, in: context)) {
                XCTAssertEqual($0 as? SokoneBackup.RestoreError, expected)
            }
            XCTAssertEqual(product.name, "コーヒー")
            XCTAssertEqual(record.memo, "特売\n残り2個")
            XCTAssertFalse(context.hasChanges)
        }
        XCTAssertThrowsError(try SokoneBackup.restore(Data("{".utf8), in: context))
    }

    @MainActor
    func testBackupRollsBackEveryModelWhenSaveFails() throws {
        let context = try makeContext()
        let (product, store, record) = try seed(context)
        let tag = ProductTag(name: "Sale")
        context.insert(tag)
        try context.save()
        var backup = try SokoneBackup.snapshot(in: context)
        backup.products[0].name = "変更後の商品"
        backup.stores[0].name = "変更後の店舗"
        let saleIndex = try XCTUnwrap(backup.tags.firstIndex { $0.key == tag.key })
        backup.tags[saleIndex].name = "SALE"
        backup.tags.append(.init(key: "特売", name: "特売"))
        backup.records[0].memo = "変更後のメモ"
        backup.records[0].storeID = Store.unknownID
        var extraRecord = backup.records[0]
        extraRecord.id = UUID()
        backup.records.append(extraRecord)
        let data = try JSONEncoder().encode(backup)

        XCTAssertThrowsError(try SokoneBackup.restore(data, in: context, persist: { pending in
            // 変更がすべて適用された状態で保存失敗を再現する
            XCTAssertTrue(pending.hasChanges)
            XCTAssertEqual(product.name, "変更後の商品")
            XCTAssertEqual(store.name, "変更後の店舗")
            XCTAssertEqual(record.memo, "変更後のメモ")
            XCTAssertEqual(tag.name, "SALE")
            XCTAssertNil(record.storeLocationData)
            throw SimulatedError.failure
        }))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(product.name, "コーヒー")
        XCTAssertEqual(store.name, "いつもの店")
        XCTAssertEqual(record.memo, "特売\n残り2個")
        XCTAssertEqual(record.storeID, store.id)
        XCTAssertEqual(record.storeLocationData, Data([1, 2, 3]))
        XCTAssertEqual(tag.name, "Sale")
        let reopened = ModelContext(context.container)
        // 画面が持つモデルだけでなく、新しいコンテキストから読んでも元のままであること
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Product>()).first?.name, "コーヒー")
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Store>()).first?.name, "いつもの店")
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<PriceRecord>()).first?.memo, "特売\n残り2個")
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<ProductTag>()), 2)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PriceRecord>()), 1)
    }

    @MainActor
    func testLegacyBackupKeepsIntegerPriceAndUnselectedStore() throws {
        let source = try makeContext()
        _ = try seed(source)
        var backup = try SokoneBackup.snapshot(in: source)
        backup.stores = []
        backup.records[0].storeID = Store.unknownID
        backup.records[0].calculationVersion = 1
        backup.records[0].inputData = Data()
        backup.records[0].resultData = Data()
        backup.records[0].wasPurchased = nil
        backup.records[0].memo = nil

        let restored = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        let record = try XCTUnwrap(restored.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(record.storeID, Store.unknownID)
        XCTAssertEqual(record.taxInclusiveTotal, 1211)
        XCTAssertNil(record.wasPurchased)
        XCTAssertNil(record.memo)
        XCTAssertNil(try restored.fetch(FetchDescriptor<Product>()).first?.lastSelectedStoreID)
        XCTAssertEqual(try restored.fetchCount(FetchDescriptor<Store>()), 0)
    }

    @MainActor
    func testRecordLimitKeepsNewRecordAndPrunesOnlyItsProduct() throws {
        let context = try makeContext()
        let product = Product(name: "対象")
        let other = Product(name: "別の商品")
        context.insert(product)
        context.insert(other)
        // 同一日付の古い2件は、作成日時で削除順を決める
        let oldest = try makeRecord(for: product, day: 20260101)
        oldest.createdAt = Date(timeIntervalSince1970: 1)
        let next = try makeRecord(for: product, day: 20260101)
        next.createdAt = Date(timeIntervalSince1970: 2)
        context.insert(oldest)
        context.insert(next)
        for _ in 2..<100 { context.insert(try makeRecord(for: product)) }
        let unrelated = try makeRecord(for: other)
        context.insert(unrelated)
        try context.save()

        let newRecord = try makeRecord(for: product, day: 20250101)
        let oldestID = oldest.id
        let newID = newRecord.id
        XCTAssertThrowsError(try context.performCatalogMutation(.records, persist: { _ in throw SimulatedError.failure }) { _ in
            try context.insertPriceRecord(newRecord)
        })
        var ids = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertTrue(ids.contains(oldestID))
        XCTAssertFalse(ids.contains(newID))

        let retry = try makeRecord(for: product, day: 20250101)
        try context.performCatalogMutation(.records) { _ in try context.insertPriceRecord(retry) }
        let reopened = ModelContext(context.container)
        ids = Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(ids.count, 101)
        XCTAssertFalse(ids.contains(oldestID))
        XCTAssertTrue(ids.contains(next.id))
        XCTAssertTrue(ids.contains(retry.id))
        XCTAssertTrue(ids.contains(unrelated.id))
    }

    @MainActor
    func testBackupKeepsFullHistoryUntilNextRecordIsSaved() throws {
        let source = try makeContext()
        _ = try seed(source)
        var backup = try SokoneBackup.snapshot(in: source)
        let template = try XCTUnwrap(backup.records.first)
        for offset in 1...100 {
            var entry = template
            entry.id = UUID()
            entry.day = RecordDay.offset(template.day, by: -offset)
            backup.records.append(entry)
        }

        let context = try makeContext()
        let data = try JSONEncoder().encode(backup)
        _ = try SokoneBackup.restore(data, in: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), 101)
        let product = try XCTUnwrap(context.fetch(FetchDescriptor<Product>()).first)
        let newRecord = try makeRecord(for: product)
        try context.performCatalogMutation(.records) { _ in try context.insertPriceRecord(newRecord) }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), 100)
        let allIDs = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertTrue(allIDs.contains(newRecord.id))
        XCTAssertFalse(allIDs.contains(backup.records[100].id))
        XCTAssertFalse(allIDs.contains(backup.records[99].id))
    }

    @MainActor
    func testProductAndStoreDeletionOnlyRemoveLinkedRecordsAndCanRollBack() throws {
        let context = try makeContext()
        let (product, store, purchased) = try seed(context)
        let otherProduct = Product(name: "別の商品")
        let otherStore = Store(name: "別の店舗")
        product.archived = true
        store.archived = true
        context.insert(otherProduct)
        context.insert(otherStore)
        let sameProduct = try makeRecord(for: product, storeID: otherStore.id)
        let sameStore = try makeRecord(for: otherProduct, storeID: store.id)
        let unrelated = try makeRecord(for: otherProduct, storeID: otherStore.id)
        [sameProduct, sameStore, unrelated].forEach { context.insert($0) }
        try context.save()
        let expected = Set([purchased.id, sameProduct.id, sameStore.id, unrelated.id])

        XCTAssertThrowsError(try context.deleteStore(store, persist: { _ in throw SimulatedError.failure }))
        XCTAssertEqual(product.lastSelectedStoreID, store.id)
        XCTAssertEqual(try ModelContext(context.container).fetch(FetchDescriptor<Product>())
            .first { $0.id == product.id }?.lastSelectedStoreID, store.id)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), expected)
        XCTAssertThrowsError(try context.deleteProduct(product, persist: { _ in throw SimulatedError.failure }))
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), expected)
        XCTAssertFalse(context.hasChanges)

        let sameStoreID = sameStore.id
        let sameProductID = sameProduct.id
        let unrelatedID = unrelated.id
        try context.deleteStore(store)
        XCTAssertNil(product.lastSelectedStoreID)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), Set([sameProductID, unrelatedID]))
        try context.deleteProduct(product)
        let reopened = ModelContext(context.container)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Product>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Store>()), 1)
        let remaining = Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertFalse(remaining.contains(sameStoreID))
        XCTAssertEqual(remaining, Set([unrelatedID]))
    }

    @MainActor
    func testActiveProductLimitForCreationReactivationAndRestore() throws {
        let context = try makeContext()
        let active = (1...30).map { Product(name: "商品 \($0)") }
        active.forEach { context.insert($0) }
        let archived = Product(name: "アーカイブ")
        archived.archived = true
        context.insert(archived)
        try context.save()

        XCTAssertFalse(try context.canSaveProduct(nil, archived: false))
        XCTAssertFalse(try context.canSaveProduct(archived, archived: false))
        XCTAssertTrue(try context.canSaveProduct(active[0], archived: false))
        XCTAssertTrue(try context.canSaveProduct(nil, archived: true))

        var backup = try SokoneBackup.snapshot(in: context)
        let index = try XCTUnwrap(backup.products.firstIndex { $0.id == archived.id })
        backup.products[index].archived = false
        let data = try JSONEncoder().encode(backup)
        XCTAssertThrowsError(try SokoneBackup.restore(data, in: context)) {
            XCTAssertEqual($0 as? SokoneBackup.RestoreError, .productLimit)
        }
        XCTAssertTrue(archived.archived)

        active[0].archived = true
        try context.save()
        XCTAssertTrue(try context.canSaveProduct(nil, archived: false))
        XCTAssertTrue(try context.canSaveProduct(archived, archived: false))
        // 同じ取り込みで別の商品をアーカイブするなら、解除しても30件に収まる
        let freed = try XCTUnwrap(backup.products.firstIndex { $0.id == active[0].id })
        backup.products[freed].archived = true
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: context)
        XCTAssertFalse(archived.archived)
        XCTAssertFalse(try context.hasActiveProductSlot())
    }

    @MainActor
    private func makeContext() throws -> ModelContext {
        let schema = Schema([Product.self, ProductTag.self, Store.self, PriceRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    @MainActor
    private func seed(_ context: ModelContext) throws -> (Product, Store, PriceRecord) {
        let product = Product(name: "コーヒー")
        let store = Store(name: "いつもの店")
        product.lastSelectedStoreID = store.id
        product.tags = ["食品"]
        let record = try makeRecord(for: product, storeID: store.id)
        record.memo = "特売\n残り2個"
        record.wasPurchased = true
        record.storeLocationData = Data([1, 2, 3])
        context.insert(product)
        context.insert(store)
        context.insert(ProductTag(name: "食品"))
        context.insert(record)
        try context.save()
        return (product, store, record)
    }

    @MainActor
    private func makeRecord(for product: Product, storeID: UUID = Store.unknownID, day: Int = 20261212) throws -> PriceRecord {
        var input = PriceInput()
        input.mode = .direct
        input.directPrice = "1211.76"
        return try PriceRecord(productID: product.id, storeID: storeID, day: day, listPrice: nil, input: input,
                               result: PriceCalculator.calculate(input))
    }
}
