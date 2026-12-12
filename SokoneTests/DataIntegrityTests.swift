// 実データと同じモデルで、バックアップ・保存・削除の境界を確認する

import Foundation
import SwiftData
import XCTest
@testable import Sokone

final class DataIntegrityTests: XCTestCase {
    private enum SimulatedError: Error { case failure }

    func testRecordListPagesRespectBoundariesAndClampAfterDeletion() {
        // 100件で区切り、101件目以降だけ次のページに出す
        XCTAssertEqual(RecordListPage(index: 0, recordCount: 0).range, 0..<0)
        XCTAssertEqual(RecordListPage(index: 0, recordCount: 100).count, 1)
        XCTAssertEqual(RecordListPage(index: 0, recordCount: 101).range, 0..<100)
        XCTAssertEqual(RecordListPage(index: 1, recordCount: 101).range, 100..<101)
        XCTAssertEqual(RecordListPage(index: 1, recordCount: 200).range, 100..<200)
        XCTAssertEqual(RecordListPage(index: 2, recordCount: 201).range, 200..<201)
        let afterDeletion = RecordListPage(index: 2, recordCount: 200)
        XCTAssertEqual(afterDeletion.index, 1)
        XCTAssertEqual(afterDeletion.range, 100..<200)
    }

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
    func testThreeYearCleanupUsesRecordDateAndKeepsBoundary() throws {
        let cutoff = RecordRetention.cutoff(on: RecordDay.date(20261212))
        XCTAssertEqual(cutoff, 20231212)
        XCTAssertEqual(RecordRetention.cutoff(on: RecordDay.date(20280229)), 20250228)
        let context = try makeContext()
        let (product, store, recent) = try seed(context)
        let expired = try makeRecord(for: product, storeID: store.id, day: 20231211)
        expired.createdAt = RecordDay.date(20261212)
        let boundary = try makeRecord(for: product, storeID: store.id, day: cutoff)
        boundary.createdAt = RecordDay.date(20200101)
        context.insert(expired)
        context.insert(boundary)
        try context.save()
        let expiredID = expired.id

        XCTAssertEqual(try context.expiredRecordCount(before: cutoff), 1)
        XCTAssertThrowsError(try context.pruneExpiredRecords(before: cutoff, persist: { _ in throw SimulatedError.failure }))
        XCTAssertEqual(try context.expiredRecordCount(before: cutoff), 1)
        XCTAssertEqual(try context.pruneExpiredRecords(before: cutoff), 1)
        XCTAssertEqual(try context.pruneExpiredRecords(before: cutoff), 0)
        let reopened = ModelContext(context.container)
        let surviving = Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(surviving, Set([recent.id, boundary.id]))
        XCTAssertFalse(surviving.contains(expiredID))
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Product>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Store>()), 1)
    }

    @MainActor
    func testBackupExclusionKeepsExistingOldRecordsAndRestoresBoundary() throws {
        let context = try makeContext()
        let (product, store, recent) = try seed(context)
        let cutoff = 20231212
        let existing = try makeRecord(for: product, storeID: store.id, day: 20231210)
        existing.memo = "端末に残すメモ"
        context.insert(existing)
        try context.save()
        var backup = try SokoneBackup.snapshot(in: context)
        let oldIndex = try XCTUnwrap(backup.records.firstIndex { $0.id == existing.id })
        backup.records[oldIndex].memo = "古いバックアップのメモ"
        let boundary = try makeRecord(for: product, storeID: store.id, day: cutoff)
        let expired = try makeRecord(for: product, storeID: store.id, day: 20231211)
        backup.records.append(.init(boundary))
        backup.records.append(.init(expired))

        let pending = try SokoneBackup.decode(JSONEncoder().encode(backup))
        XCTAssertEqual(pending.expiredRecordCount(before: cutoff), 2)
        let result = try pending.restore(in: context, keepingRecordsFrom: cutoff)
        XCTAssertEqual(result.recordAdded, 1)
        XCTAssertEqual(result.recordUpdated, 1)
        XCTAssertEqual(existing.memo, "端末に残すメモ")
        let saved = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(saved, Set([existing.id, recent.id, boundary.id]))
    }

    @MainActor
    func testRecordLimitsCountAcrossProductsAndOnlyReplaceAfterConfirmation() throws {
        for plan in [RecordPlan.free, .advertising] {
            let limit = try XCTUnwrap(plan.limit)
            let context = try makeContext()
            let product = Product(name: "対象")
            let other = Product(name: "別の商品")
            context.insert(product)
            context.insert(other)
            // 最古の記録は別商品に置き、同じ記録日の場合は登録日時で順序を決める
            let oldest = try makeRecord(for: other, day: 20260101)
            oldest.createdAt = Date(timeIntervalSince1970: 1)
            let next = try makeRecord(for: other, day: 20260101)
            next.createdAt = Date(timeIntervalSince1970: 2)
            context.insert(oldest)
            context.insert(next)
            for _ in 2..<(limit - 1) { context.insert(try makeRecord(for: product)) }
            try context.save()

            let reachesLimit = try makeRecord(for: product)
            let reached = try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(reachesLimit, plan: plan, canReplaceOldest: false)
            }
            XCTAssertEqual(reached, limit)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), limit)

            let oldestID = oldest.id
            let newRecord = try makeRecord(for: product, day: 20250101)
            let newID = newRecord.id
            XCTAssertThrowsError(try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(newRecord, plan: plan, canReplaceOldest: false)
            }) {
                XCTAssertEqual($0 as? RecordCapacityError, .needsChoice(count: limit))
            }
            XCTAssertThrowsError(try context.performCatalogMutation(.records, persist: { _ in throw SimulatedError.failure }) { _ in
                try context.insertPriceRecord(newRecord, plan: plan, canReplaceOldest: true)
            })
            let afterFailure = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
            XCTAssertTrue(afterFailure.contains(oldestID))
            XCTAssertFalse(afterFailure.contains(newID))

            // 過去の日付を追加した場合も、今の入力を保存し、既存の最古の1件だけを整理する
            let retry = try makeRecord(for: product, day: 20250101)
            let repeatPrompt = try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(retry, plan: plan, canReplaceOldest: true)
            }
            XCTAssertNil(repeatPrompt)
            let reopened = ModelContext(context.container)
            let ids = Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
            XCTAssertEqual(ids.count, limit)
            XCTAssertFalse(ids.contains(oldestID))
            XCTAssertTrue(ids.contains(next.id))
            XCTAssertTrue(ids.contains(retry.id))
        }
    }

    @MainActor
    func testBackupOverLimitIsPreservedUntilPlanChangesOrUserOrganizesRecords() throws {
        let source = try makeContext()
        _ = try seed(source)
        var backup = try SokoneBackup.snapshot(in: source)
        let template = try XCTUnwrap(backup.records.first)
        for offset in 1...200 {
            var entry = template
            entry.id = UUID()
            entry.day = RecordDay.offset(template.day, by: -offset)
            backup.records.append(entry)
        }

        let context = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: context)
        let product = try XCTUnwrap(context.fetch(FetchDescriptor<Product>()).first)
        let newRecord = try makeRecord(for: product)
        let originalIDs = Set(backup.records.map(\.id))
        for plan in [RecordPlan.free, .advertising] {
            XCTAssertThrowsError(try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(newRecord, plan: plan, canReplaceOldest: true)
            }) {
                XCTAssertEqual($0 as? RecordCapacityError, .alreadyOverLimit(count: 201))
            }
            XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), originalIDs)
        }
        let reached = try context.performCatalogMutation(.records) { _ in
            try context.insertPriceRecord(newRecord, plan: .plus, canReplaceOldest: false)
        }
        XCTAssertNil(reached)
        let allIDs = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(allIDs, originalIDs.union([newRecord.id]))
    }

    @MainActor
    func testPlanChoiceAndLimitAcknowledgementPersistSeparately() throws {
        let suiteName = "SokoneTests.RecordPlan.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let plans = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(plans.plan, .free)
        XCTAssertFalse(plans.showsAds)
        plans.reachedLimit(count: 50)
        XCTAssertEqual(plans.offer?.plan, .free)
        XCTAssertFalse(plans.canReplaceOldest)

        plans.choose(.advertising)
        plans.offer = nil
        XCTAssertTrue(plans.showsAds)
        XCTAssertFalse(plans.canReplaceOldest)
        plans.reachedLimit(count: 200)
        XCTAssertEqual(plans.offer?.plan, .advertising)
        plans.choose(.advertising, confirmsRolling: true)

        let reopened = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(reopened.plan, .advertising)
        XCTAssertTrue(reopened.canReplaceOldest)
        reopened.reachedLimit(count: 200)
        XCTAssertNil(reopened.offer)
        reopened.choose(.free)
        XCTAssertFalse(reopened.canReplaceOldest)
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
