// 実データと同じモデルで、バックアップ・保存・削除の境界を確認する

import CoreLocation
import Foundation
import SwiftData
import XCTest
@testable import Sokone

final class DataIntegrityTests: XCTestCase {
    private enum SimulatedError: Error { case failure }

    @MainActor
    func testCapacityDefaultUsesTheLatestPurchasedRecord() throws {
        let product = Product(name: "天然水")
        func makePrice(day: Int, capacity: String?, purchased: Bool) throws -> PriceRecord {
            var input = PriceInput(mode: .direct, directPrice: "540")
            input.comparisonCapacity = capacity
            let record = try PriceRecord(productID: product.id, storeID: Store.unknownID, day: day,
                                         input: input, result: PriceCalculator.calculate(input))
            record.wasPurchased = purchased
            return record
        }

        let older = try makePrice(day: 20261210, capacity: "6", purchased: true)
        let latest = try makePrice(day: 20261211, capacity: "8", purchased: true)
        let observation = try makePrice(day: 20261212, capacity: "12", purchased: false)
        // 後から価格だけを記録しても、購入時の容量を引き継ぐ
        XCTAssertEqual(PriceRecord.latestPurchasedCapacity(in: [observation, older, latest]), "8")

        let noCapacity = try makePrice(day: 20261213, capacity: nil, purchased: true)
        XCTAssertNil(PriceRecord.latestPurchasedCapacity(in: [noCapacity, observation, latest, older]))
    }

    @MainActor
    func testLocationInferenceSkipsPlacesUsedForTwoStoresOnMultipleDays() {
        let main = UUID()
        let other = UUID()
        var selections: [Int: Set<UUID>] = Dictionary(uniqueKeysWithValues: (1...10).map { ($0, [main]) })

        // 同日に別の店舗も選んだだけなら、残りの日の選択履歴を使う
        selections[1]?.insert(other)
        XCTAssertEqual(StoreLocationHistory.strongestStore(in: selections), main)

        // 最多の店舗が75％以上を占めていても、別の店を2日選んだ場所では推定しない
        selections[2]?.insert(other)
        XCTAssertNil(StoreLocationHistory.strongestStore(in: selections))

        // 固定候補の「未選択」は、繰り返し選んでも実店舗として数えない
        selections[1] = [main, Store.unknownID]
        selections[2] = [main, Store.unknownID]
        XCTAssertEqual(StoreLocationHistory.strongestStore(in: selections), main)
    }

    @MainActor
    func testStoreLocationKeepsTenBranchesAndReplacesTheLeastUsedOldestBranch() throws {
        let context = try makeContext()
        let store = Store(name: "同じ系列")
        context.insert(store)
        try context.save()
        let today = RecordDay.key(.now)
        let branches = (0...10).map { CLLocation(latitude: 34 + Double($0) * 0.01, longitude: 135) }
        let storeIDs: Set<UUID> = [store.id]

        // 同じ系列でも、離れた2か所をそれぞれ自動選択できる
        for site in branches.prefix(2) {
            for offset in -3 ... -1 {
                try StoreLocationHistory.saveVisit(near: site, for: store.id, on: RecordDay.date(RecordDay.offset(today, by: offset)),
                                                   countsAsVote: true, in: context)
            }
            XCTAssertEqual(try StoreLocationHistory.preferredStore(near: site, in: context, including: storeIDs),
                           store.id)
        }

        // 11か所目を追加すると、同じ日に何件保存しても1日と数え、同頻度なら古い方を入れ替える
        for _ in 0..<3 {
            try StoreLocationHistory.saveVisit(near: branches[2], for: store.id, on: RecordDay.date(RecordDay.offset(today, by: -4)),
                                               countsAsVote: true, in: context)
        }
        for site in branches.dropFirst(3) {
            try StoreLocationHistory.saveVisit(near: site, for: store.id, on: RecordDay.date(today),
                                               countsAsVote: true, in: context)
        }
        let data = try XCTUnwrap(store.branchLocationData)
        let places = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let latitudes = Set(places.compactMap { $0["latitude"] as? Double })
        XCTAssertEqual(latitudes, Set(branches.enumerated().filter { $0.offset != 2 }.map { $0.element.coordinate.latitude }))
    }

    @MainActor
    func testLegacyStoreLocationsMoveToTheStoreAndStayOutOfBackups() throws {
        let context = try makeContext()
        let product = Product(name: "天然水")
        let store = Store(name: "同じ系列")
        context.insert(product)
        context.insert(store)
        let today = RecordDay.key(.now)
        let sample = Data(#"{"latitude":34,"longitude":135,"countsAsVote":true}"#.utf8)
        // 旧版の3日分の座標で、移行後も同じ店舗を選べることを確認する
        for offset in -3 ... -1 {
            let day = RecordDay.offset(today, by: offset)
            let record = try makeRecord(for: product, storeID: store.id, day: day)
            record.createdAt = RecordDay.date(day)
            record.storeLocationData = sample
            context.insert(record)
        }
        try context.save()

        let location = CLLocation(latitude: 34, longitude: 135)
        XCTAssertEqual(try StoreLocationHistory.preferredStore(near: location, in: context, including: [store.id]),
                       store.id)
        let migrated = ModelContext(context.container)
        XCTAssertTrue(try migrated.fetch(FetchDescriptor<PriceRecord>()).allSatisfy { $0.storeLocationData == nil })
        let backup = try SokoneBackup.snapshot(in: migrated)
        let restored = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        XCTAssertNil(try XCTUnwrap(restored.fetch(FetchDescriptor<Store>()).first).branchLocationData)
    }

    func testBarcodeLookupPrefersJapaneseNameAndFallsBackToProductName() throws {
        // 日本語名を優先し、未登録なら元の商品名を使う
        let barcode = try XCTUnwrap(ProductBarcode("4901234567894"))
        let japanese = Data(#"{"product":{"code":"04901234567894","product_name_ja":" 青空天然水  2L ","product_name":"Spring Water"}}"#.utf8)
        let fallback = Data(#"{"product":{"code":"4901234567894","product_name_ja":" ","product_name":"Spring Water"}}"#.utf8)

        XCTAssertEqual(try ProductBarcodeLookup.name(in: japanese, matching: barcode), "青空天然水 2L")
        XCTAssertEqual(try ProductBarcodeLookup.name(in: fallback, matching: barcode), "Spring Water")
    }

    func testBarcodeLookupChecksDigitsAndDiscardsMissingOrMismatchedProducts() throws {
        // 全角のJANコードを照合し、未登録や別のコードでは商品名を返さない
        let barcode = try XCTUnwrap(ProductBarcode("４９０１２３４５６７８９４"))
        XCTAssertEqual(barcode.gtin14, "04901234567894")
        XCTAssertNil(ProductBarcode("4901234567895"))
        XCTAssertNotNil(ProductBarcode("12345670"))

        let mismatch = Data(#"{"product":{"code":"12345670","product_name":"別の商品"}}"#.utf8)
        let missing = Data(#"{"status":"failure"}"#.utf8)
        let unnamed = Data(#"{"product":{"code":"4901234567894","product_name":" "}}"#.utf8)
        XCTAssertNil(try ProductBarcodeLookup.name(in: mismatch, matching: barcode))
        XCTAssertNil(try ProductBarcodeLookup.name(in: missing, matching: barcode))
        XCTAssertNil(try ProductBarcodeLookup.name(in: unnamed, matching: barcode))
    }

    @MainActor
    func testStarterCatalogKeepsOneSetOfLinkedSamples() throws {
        let context = try makeContext()
        let today = 20261215
        // 初期登録を再実行しても重複せず、店舗メモもバックアップに含まれる
        try SokoneApp.installStarterCatalog(in: context, on: RecordDay.date(today))
        try SokoneApp.installStarterCatalog(in: context, on: RecordDay.date(today))
        let backup = try SokoneBackup.snapshot(in: context)
        XCTAssertEqual(backup.products.sorted { ($0.manualOrder ?? Int.max) < ($1.manualOrder ?? Int.max) }.map(\.name),
                       ["💧天然水 2L 6本", "🥚たまご 10個", "🥣フルグラ"])
        XCTAssertEqual(Set(backup.tags.map(\.name)), ["お気に入り", "飲み物", "常備品", "食品", "日用品", "冷凍", "菓子"])
        XCTAssertEqual(Set(backup.stores.map(\.name)), ["スーパーA", "コンビニA"])
        let water = try XCTUnwrap(backup.products.first { $0.name == "💧天然水 2L 6本" })
        let eggs = try XCTUnwrap(backup.products.first { $0.name == "🥚たまご 10個" })
        let granola = try XCTUnwrap(backup.products.first { $0.name == "🥣フルグラ" })
        let market = try XCTUnwrap(backup.stores.first { $0.name == "スーパーA" })
        let memo = "サンプルです。修正してお使いください"
        XCTAssertTrue(backup.products.allSatisfy { $0.memo == memo })
        XCTAssertTrue(backup.stores.allSatisfy { $0.memo == memo })
        XCTAssertEqual(backup.records.count, 7)
        XCTAssertTrue(backup.records.allSatisfy { $0.storeID == market.id })
        let purchases = backup.records.filter { $0.wasPurchased == true }
        let purchaseDays = [20261015, 20261124, 20261214]
        XCTAssertEqual(purchases.filter { $0.productID == water.id }.map(\.day).sorted(), purchaseDays)
        XCTAssertEqual(purchases.filter { $0.productID == eggs.id }.map(\.day).sorted(), purchaseDays)
        // 定価は購入に含めず、初回起動日の1か月前の価格として残す
        let regularPrice = try XCTUnwrap(backup.records.first { $0.productID == granola.id })
        XCTAssertEqual(regularPrice.day, 20261115)
        XCTAssertEqual(regularPrice.wasPurchased, false)
        XCTAssertEqual(regularPrice.memo, "定価")
        XCTAssertEqual(water.tagNames, "飲み物\n常備品")

        let restored = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        // 復元後も天然水の3件だけに容量が残ることを確認する
        let records = try restored.fetch(FetchDescriptor<PriceRecord>())
        let waterRecords = records.filter { $0.productID == water.id }
        XCTAssertEqual(waterRecords.count, 3)
        XCTAssertTrue(waterRecords.allSatisfy { $0.input?.comparisonCapacity == "6" })
        XCTAssertTrue(records.filter { $0.productID != water.id }.allSatisfy { $0.input?.comparisonCapacity == nil })
        let stores = try restored.fetch(FetchDescriptor<Store>())
        XCTAssertEqual(stores.count, 2)
        XCTAssertTrue(stores.allSatisfy { $0.memo == memo })
    }

    @MainActor
    func testBuyTimeUsesOneRecentPurchaseAsTheCeiling() throws {
        let product = Product(name: "フルグラ")
        let today = 20261214
        let observed = try makeRecord(for: product, day: 20261208, price: "739.58")
        let pastPurchase = try makeRecord(for: product, day: RecordDay.offset(today, by: -90), price: "800")
        pastPurchase.wasPurchased = true
        let recentPurchase = try makeRecord(for: product, day: 20261208, price: "754")
        recentPurchase.wasPurchased = true

        let onePurchase = PriceHistorySnapshot(records: [observed, pastPurchase, recentPurchase])
        // 購入価格1件を上限に使い、底値は購入の有無にかかわらず判定する
        let reference = PriceTrendReference(onePurchase, through: today)
        XCTAssertEqual(reference.buyTimeCeiling, 754)
        XCTAssertEqual(reference.verdict(for: 750), .buyTime)
        XCTAssertEqual(reference.verdict(for: 755), .expensive)
        XCTAssertEqual(reference.verdict(for: 739), .bottom)

        // 2件目の購入は、直近90日間の最初の日も算出対象にする
        let secondPurchase = try makeRecord(for: product, day: RecordDay.offset(today, by: -89), price: "746")
        secondPurchase.wasPurchased = true
        let twoPurchases = PriceHistorySnapshot(records: [observed, pastPurchase, recentPurchase, secondPurchase])
        let established = PriceTrendReference(twoPurchases, through: today)
        XCTAssertEqual(established.buyTimeCeiling, 750)
    }

    @MainActor
    func testBuyTimeUsesRecentRecordedPricesWhenThereAreNoRecentPurchases() throws {
        let product = Product(name: "フルグラ")
        let today = 20261214
        let old = try makeRecord(for: product, day: RecordDay.offset(today, by: -90), price: "800")
        old.wasPurchased = true
        let future = try makeRecord(for: product, day: RecordDay.offset(today, by: 1), price: "900")
        future.wasPurchased = true

        // 購入がなくても、新しい価格記録5件から中央値を求める
        let prices = ["740", "760", "780", "800", "820", "500"]
        let recorded = try prices.enumerated().map { offset, price in
            try makeRecord(for: product, day: RecordDay.offset(today, by: -offset), price: price)
        }
        let one = PriceHistorySnapshot(records: [recorded[0], old, future])
        XCTAssertEqual(PriceTrendReference(one, through: today).buyTimeCeiling, 740)

        let history = PriceHistorySnapshot(records: recorded + [old, future])
        let reference = PriceTrendReference(history, through: today)
        XCTAssertEqual(reference.buyTimeCeiling, 780)
        XCTAssertEqual(reference.verdict(for: 770), .buyTime)
        XCTAssertEqual(reference.verdict(for: 790), .expensive)
    }

    @MainActor
    func testBuyTimeUsesUpToFiveOlderRecordsWhenThereAreNoRecentRecords() throws {
        let product = Product(name: "比較商品")
        let today = 20261214
        let prices = ["100", "120", "140", "160", "180", "200"]
        let older = try prices.enumerated().map { offset, price in
            try makeRecord(for: product, day: RecordDay.offset(today, by: -90 - offset), price: price)
        }
        older[0].wasPurchased = true
        let future = try makeRecord(for: product, day: RecordDay.offset(today, by: 1), price: "10")

        // 古い購入と未購入を同じ基準で選び、新しい5件から中央値を求める
        let history = PriceHistorySnapshot(records: Array(older.reversed()) + [future])
        XCTAssertEqual(PriceTrendReference(history, through: today).buyTimeCeiling, 140)
        let twoRecords = PriceHistorySnapshot(records: Array(older.prefix(2)))
        XCTAssertEqual(PriceTrendReference(twoRecords, through: today).buyTimeCeiling, 110)
        let futureOnly = PriceHistorySnapshot(records: [future])
        XCTAssertNil(PriceTrendReference(futureOnly, through: today).buyTimeCeiling)
    }

    @MainActor
    func testSingleRecordedPriceIsTheBuyTimeCeiling() throws {
        let product = Product(name: "比較商品")
        let today = 20261214
        // 1件だけなら90日より前の価格も目安に使い、判定では底値を優先する
        for offset in [0, -90] {
            let record = try makeRecord(for: product, day: RecordDay.offset(today, by: offset), price: "754")
            let reference = PriceTrendReference(PriceHistorySnapshot(records: [record]), through: today)
            XCTAssertEqual(reference.buyTimeCeiling, 754)
            XCTAssertEqual(reference.verdict(for: 753), .bottom)
            XCTAssertEqual(reference.verdict(for: 754), .bottom)
            XCTAssertEqual(reference.verdict(for: 755), .expensive)
        }
    }

    func testRecordListBatchesKeepPreviousRowsAndRespectRecordCount() {
        // 100件ずつ追加し、削除があっても表示件数を実在する記録内に収める
        let empty = RecordListBatch(recordCount: 0)
        XCTAssertEqual(empty.visibleCount, 0)
        XCTAssertNil(empty.nextCount)
        XCTAssertNil(RecordListBatch(recordCount: 100).nextCount)
        let initial = RecordListBatch(recordCount: 201)
        XCTAssertEqual(initial.visibleCount, 100)
        XCTAssertEqual(initial.nextCount, 200)
        let expanded = RecordListBatch(requestedCount: initial.nextCount, recordCount: 201)
        XCTAssertEqual(expanded.visibleCount, 200)
        XCTAssertEqual(expanded.nextCount, 201)
        let afterDeletion = RecordListBatch(requestedCount: expanded.nextCount, recordCount: 199)
        XCTAssertEqual(afterDeletion.visibleCount, 199)
        XCTAssertNil(afterDeletion.nextCount)
    }

    #if DEBUG
    func testRecordListBatchesCanShowTenRecordsInDebug() {
        // 11件の記録を、初回10件と残り1件に分けて表示する
        let initial = RecordListBatch(recordCount: 11, size: .compact)
        XCTAssertEqual(initial.visibleCount, 10)
        XCTAssertEqual(initial.nextCount, 11)
        let expanded = RecordListBatch(requestedCount: initial.nextCount, recordCount: 11, size: .compact)
        XCTAssertEqual(expanded.visibleCount, 11)
        XCTAssertNil(expanded.nextCount)
    }
    #endif

    @MainActor
    func testPhotoReferencesRoundTripAndLegacyRestore() throws {
        let source = try makeContext()
        let (_, _, record) = try seed(source)
        let photos = (1...5).map { index in
            RecordPhotoReference(localIdentifier: "photo-local-\(index)", cloudIdentifier: Data([UInt8(index)]))
        }
        XCTAssertEqual(RecordPlan.free.photoLimit, 1)
        XCTAssertEqual(RecordPlan.advertising.photoLimit, 1)
        XCTAssertEqual(RecordPlan.plus.photoLimit, photos.count)
        record.photoReferences = photos
        try source.save()
        XCTAssertEqual(try ModelContext(source.container).fetch(FetchDescriptor<PriceRecord>()).first?.photoReferences, photos)

        let backup = try SokoneBackup.snapshot(in: source)
        let restored = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        let saved = try XCTUnwrap(restored.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(saved.photoReferences, photos)

        // 写真に対応する前のファイルで上書きしても、既存の添付は残す
        var legacy = backup
        legacy.includesPhotoReferences = nil
        legacy.records[0].photos = []
        _ = try legacy.restore(in: restored)
        XCTAssertEqual(saved.photoReferences, photos)

        // 6枚の参照を持つファイルは、既存の添付を変更せずに拒否する
        var invalid = backup
        invalid.records[0].photos.append(RecordPhotoReference(localIdentifier: "photo-extra"))
        XCTAssertThrowsError(try invalid.restore(in: restored))
        XCTAssertEqual(saved.photoReferences, photos)

        // 旧1枚の形式を読み込み、続けて添付を外した状態も復元できる
        var single = backup
        single.records[0].additionalPhotos = nil
        _ = try single.restore(in: restored)
        XCTAssertEqual(saved.photoReferences, Array(photos.prefix(1)))
        single.records[0].photo = nil
        _ = try single.restore(in: restored)
        XCTAssertTrue(saved.photoReferences.isEmpty)
    }

    @MainActor
    func testAutomaticBackupKeepsOnlyLatestGenerationsForItsOwnSource() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }

        let context = try makeContext()
        _ = try seed(context)
        var snapshot = try SokoneBackup.snapshot(in: context)
        let start = snapshot.exportedAt
        let owner = UUID()
        let otherOwner = UUID()
        let directory = folder.appendingPathComponent("Sokone_Automatic_Backups", isDirectory: true)
        let manualFile = directory.appendingPathComponent("Sokone_Backup_manual.json")
        let otherDigest = try AutomaticBackupFiles.save(snapshot, in: folder, owner: otherOwner,
                                                       previousDigest: nil, keeping: 5)
        XCTAssertNotNil(otherDigest)
        try snapshot.exportData().write(to: manualFile)

        // 変更のたびに新しい世代を保存し、最後の5世代とほかのファイルを残す
        var digest: Data?
        for index in 1...7 {
            snapshot.exportedAt = start.addingTimeInterval(Double(index))
            snapshot.records[0].memo = "記録\(index)"
            digest = try AutomaticBackupFiles.save(snapshot, in: folder, owner: owner,
                                                   previousDigest: digest, keeping: 5)
            XCTAssertNotNil(digest)
        }
        snapshot.exportedAt = start.addingTimeInterval(8)
        XCTAssertNil(try AutomaticBackupFiles.save(snapshot, in: folder, owner: owner,
                                                   previousDigest: digest, keeping: 5))
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 7)
        XCTAssertTrue(files.contains { $0.lastPathComponent == manualFile.lastPathComponent })
        XCTAssertEqual(files.filter { $0.lastPathComponent.contains(otherOwner.uuidString) }.count, 1)
        let generations = files.filter { $0.lastPathComponent.contains(owner.uuidString) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let memos = try generations.map { try SokoneBackup.decode(Data(contentsOf: $0)).records[0].memo }
        XCTAssertEqual(memos, (3...7).map { Optional("記録\($0)") })
    }

    func testAutomaticBackupRecognizesItsDefaultFolder() {
        let base = URL(fileURLWithPath: "/tmp/container/Documents", isDirectory: true)
        // 「底値メモ」とその中の保存用フォルダだけを既定の保存先とみなす
        XCTAssertTrue(AutomaticBackupFiles.isDefaultFolder(base, in: base))
        XCTAssertTrue(AutomaticBackupFiles.isDefaultFolder(base.appendingPathComponent("Sokone_Automatic_Backups"), in: base))
        XCTAssertFalse(AutomaticBackupFiles.isDefaultFolder(base.appendingPathComponent("家計"), in: base))
        XCTAssertFalse(AutomaticBackupFiles.isDefaultFolder(base, in: nil))
    }

    func testAutomaticBackupListReadsDateAndOwnerFromFilenames() {
        let folder = URL(fileURLWithPath: "/tmp/Documents/Sokone_Automatic_Backups", isDirectory: true)
        let owner = UUID()
        func file(_ date: String, in folder: URL) -> URL {
            folder.appendingPathComponent("Sokone_Auto_\(date)_\(owner.uuidString)_\(UUID().uuidString).json")
        }
        let older = file("20261215_093000000Z", in: folder)
        let newer = file("20261216_093000000Z", in: folder)
        // 手動のファイルと、保存用フォルダの外にあるファイルは一覧に出さない
        let entries = AutomaticBackupFiles.entries(from: [
            older, folder.appendingPathComponent("Sokone_Backup_manual.json"), newer,
            file("20261217_093000000Z", in: folder.deletingLastPathComponent())
        ])
        XCTAssertEqual(entries.map(\.url), [newer, older])
        XCTAssertEqual(entries.first?.owner, owner)
        // ファイル名の日時は世界標準時として読む
        XCTAssertEqual(entries.first?.date, ISO8601DateFormatter().date(from: "2026-12-16T09:30:00Z"))
    }

    @MainActor
    func testAutomaticBackupKeepsChosenFolderWhileOff() throws {
        let suite = "AutomaticBackup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 初期状態はオフで、保存先を選ばずにオンにできる
        let fresh = AutomaticBackup(defaults: defaults)
        XCTAssertFalse(fresh.isEnabled)
        fresh.start()
        XCTAssertTrue(AutomaticBackup(defaults: defaults).isEnabled)
        XCTAssertNil(AutomaticBackup(defaults: defaults).bookmark)

        // 以前の版で選んだ保存先は、オンのまま引き継ぐ
        defaults.removeObject(forKey: "automaticBackup.enabled")
        defaults.set(Data([1]), forKey: "automaticBackup.folder")
        defaults.set("家計", forKey: "automaticBackup.folderName")
        let migrated = AutomaticBackup(defaults: defaults)
        XCTAssertTrue(migrated.isEnabled)

        // オフにしても選んだ保存先を残し、既定に戻したときだけ消す
        defaults.set(Data([2]), forKey: "automaticBackup.digest")
        migrated.stop()
        let stopped = AutomaticBackup(defaults: defaults)
        XCTAssertFalse(stopped.isEnabled)
        XCTAssertEqual(stopped.folderName, "家計")
        stopped.start()
        // オンにし直しても前回の内容を覚えておき、同じ世代を増やさない
        XCTAssertEqual(defaults.data(forKey: "automaticBackup.digest"), Data([2]))
        stopped.useDefaultFolder()
        XCTAssertNil(defaults.data(forKey: "automaticBackup.digest"))
        XCTAssertTrue(stopped.isEnabled)
        XCTAssertNil(AutomaticBackup(defaults: defaults).bookmark)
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
        // 比較用の金額はバックアップに含めず、復元時に計算結果から作り直す
        XCTAssertEqual(saved.totalCents, 121176)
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
    func testBackupCompressionKeepsLatestPerProductAndRollsBackOnFailure() throws {
        let context = try makeContext()
        let (product, store, recent) = try seed(context)
        let other = Product(name: "年に一度買う商品")
        context.insert(other)
        let otherRecord = try makeRecord(for: other, day: 20100101)
        context.insert(otherRecord)

        // 同じ記録日のうち、登録が早い1件だけが圧縮の対象になる
        let sameDay = try (0..<10).map { offset in
            let record = try makeRecord(for: product, storeID: store.id, day: 20200101)
            record.createdAt = Date(timeIntervalSince1970: TimeInterval(offset))
            context.insert(record)
            return record
        }
        let changed = try makeRecord(for: product, day: 20190101)
        context.insert(changed)
        try context.save()
        let backup = try SokoneBackup.snapshot(in: context)

        // 書き出し中に変更・追加された記録は、古くても削除しない
        changed.memo = "書き出し後に追記"
        let newOldRecord = try makeRecord(for: product, day: 20180101)
        context.insert(newOldRecord)
        try context.save()
        let keptIDs = Set([recent.id, otherRecord.id, changed.id, newOldRecord.id] + sameDay.dropFirst().map(\.id))

        XCTAssertThrowsError(try backup.compressRecords(in: context, keeping: 9))
        XCTAssertThrowsError(try backup.compressRecords(in: context, keeping: 1001))
        XCTAssertThrowsError(try backup.compressRecords(in: context, keeping: 10, persist: { _ in
            throw SimulatedError.failure
        }))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), 14)

        XCTAssertEqual(try backup.compressRecords(in: context, keeping: 10), 1)
        XCTAssertEqual(try backup.compressRecords(in: context, keeping: 10), 0)
        let reopened = ModelContext(context.container)
        XCTAssertEqual(Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), keptIDs)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Product>()), 2)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Store>()), 1)

        // 圧縮した古い記録も、圧縮前のファイルから復元できる
        let restored = try makeContext()
        let result = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        XCTAssertEqual(result.recordAdded, backup.records.count)
        XCTAssertEqual(Set(try restored.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), Set(backup.records.map(\.id)))
    }

    @MainActor
    func testOverLimitBackupCompressesOnlyTheSelectedProductBeforeRolling() throws {
        let context = try makeContext()
        let first = Product(name: "対象商品")
        let second = Product(name: "別の商品")
        context.insert(first)
        context.insert(second)
        let day = 20261212
        let limit = try XCTUnwrap(RecordPlan.free.recordLimitPerProduct)
        let records = try (0..<(limit + 2)).map { index in
            let record = try makeRecord(for: first, day: RecordDay.offset(day, by: -index))
            context.insert(record)
            return record
        }
        let other = try (0..<(limit + 2)).map { index in
            let record = try makeRecord(for: second, day: RecordDay.offset(day, by: -index - 30))
            context.insert(record)
            return record
        }
        try context.save()

        // 書き出し後に変更された削除対象があれば、一部も削除しない
        let stale = try SokoneBackup.snapshot(in: context)
        records[limit + 1].memo = "追記"
        try context.save()
        XCTAssertThrowsError(try stale.compressRecords(in: context, keeping: limit, productID: first.id)) {
            XCTAssertEqual($0 as? SokoneBackup.CompressionError, .recordsChanged)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), records.count + other.count)

        let backup = try SokoneBackup.snapshot(in: context)
        let retained = Set(records.prefix(limit).map(\.id) + other.map(\.id))
        let oldestRetained = records[limit - 1].id
        XCTAssertEqual(try backup.compressRecords(in: context, keeping: limit, productID: first.id), 2)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), retained)
        XCTAssertEqual(backup.records.count, records.count + other.count)

        // 圧縮後は、対象商品の記録だけを入れ替えて新規保存できる
        let added = try makeRecord(for: first, day: day)
        _ = try context.performCatalogMutation(.records) { _ in
            try context.insertPriceRecord(added, plan: .free, canReplaceOldest: true)
        }
        let remaining = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(remaining, retained.subtracting([oldestRetained]).union([added.id]))
    }

    @MainActor
    func testRecordLimitsApplyPerProductAndOnlyReplaceAfterConfirmation() throws {
        for (plan, limit) in [(RecordPlan.free, 10), (.advertising, 30)] {
            XCTAssertEqual(plan.recordLimitPerProduct, limit)
            let context = try makeContext()
            let product = Product(name: "対象")
            let other = Product(name: "別の商品")
            context.insert(product)
            context.insert(other)
            // 他商品のほうが古くても、対象商品の記録だけを登録日時順に入れ替える
            let otherRecord = try makeRecord(for: other, day: 20250101)
            context.insert(otherRecord)
            let oldest = try makeRecord(for: product, day: 20260101)
            oldest.createdAt = Date(timeIntervalSince1970: 1)
            let next = try makeRecord(for: product, day: 20260101)
            next.createdAt = Date(timeIntervalSince1970: 2)
            context.insert(oldest)
            context.insert(next)
            for _ in 2..<(limit - 1) { context.insert(try makeRecord(for: product)) }
            try context.save()

            let reachesLimit = try makeRecord(for: product)
            try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(reachesLimit, plan: plan, canReplaceOldest: false)
            }
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), limit + 1)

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
            try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(retry, plan: plan, canReplaceOldest: true)
            }
            let reopened = ModelContext(context.container)
            let ids = Set(try reopened.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
            XCTAssertEqual(ids.count, limit + 1)
            XCTAssertTrue(ids.contains(otherRecord.id))
            XCTAssertFalse(ids.contains(oldestID))
            XCTAssertTrue(ids.contains(next.id))
            XCTAssertTrue(ids.contains(retry.id))
        }
    }

    @MainActor
    func testRestoredOverLimitHistoryIsPreservedAndOtherProductsCanSave() throws {
        let source = try makeContext()
        _ = try seed(source)
        var backup = try SokoneBackup.snapshot(in: source)
        let template = try XCTUnwrap(backup.records.first)
        for offset in 1...35 {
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

        // 広告付きへ変更しても上限を超える場合は、入力を開かず新しい上限を案内する
        let suiteName = "SokoneTests.OverLimitRecordStart.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plans = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        plans.requestRecordStart(for: product, in: context, onReady: { XCTFail() }, onFailure: { XCTFail() })
        XCTAssertEqual(plans.offer?.count, backup.records.count)
        plans.choose(.advertising)
        plans.offer = nil
        plans.resumePendingRecordStart()
        XCTAssertEqual(plans.offer?.plan, .advertising)
        XCTAssertEqual(plans.offer?.count, backup.records.count)
        plans.cancelRecordOffer()

        for plan in [RecordPlan.free, .advertising] {
            XCTAssertThrowsError(try context.performCatalogMutation(.records) { _ in
                try context.insertPriceRecord(newRecord, plan: plan, canReplaceOldest: true)
            }) {
                XCTAssertEqual($0 as? RecordCapacityError, .alreadyOverLimit(count: backup.records.count))
            }
            XCTAssertEqual(Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id)), originalIDs)
        }
        let other = Product(name: "別の商品")
        context.insert(other)
        try context.save()
        let otherRecord = try makeRecord(for: other)
        _ = try context.performCatalogMutation(.records) { _ in
            try context.insertPriceRecord(otherRecord, plan: .free, canReplaceOldest: false)
        }
        try context.performCatalogMutation(.records) { _ in
            try context.insertPriceRecord(newRecord, plan: .plus, canReplaceOldest: false)
        }
        let allIDs = Set(try context.fetch(FetchDescriptor<PriceRecord>()).map(\.id))
        XCTAssertEqual(allIDs, originalIDs.union([newRecord.id, otherRecord.id]))
    }

    @MainActor
    func testPlanChoiceAndLimitAcknowledgementPersistSeparately() throws {
        let suiteName = "SokoneTests.RecordPlan.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let plans = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(plans.plan, .free)
        XCTAssertFalse(plans.showsAds)
        let context = try makeContext()
        let product = Product(name: "対象商品")
        let otherProduct = Product(name: "別の商品")
        context.insert(product)
        context.insert(otherProduct)
        for _ in 0..<10 {
            context.insert(try makeRecord(for: product))
            context.insert(try makeRecord(for: otherProduct))
        }
        try context.save()

        // 上限の案内が閉じるまで入力を始めず、キャンセルしたら再開しない
        var started = false
        plans.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertEqual(plans.offer?.productID, product.id)
        XCTAssertEqual(plans.offer?.plan, .free)
        XCTAssertFalse(started)
        XCTAssertFalse(plans.canReplaceOldest(for: product.id))
        plans.cancelRecordOffer()
        plans.resumePendingRecordStart()
        XCTAssertFalse(started)

        // 同意済みの商品はそのまま開き、別の商品では上限シートを表示する
        plans.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        plans.choose(.free, allowingReplacementFor: product.id)
        plans.offer = nil
        plans.resumePendingRecordStart()
        XCTAssertTrue(started)
        started = false
        plans.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertTrue(started)
        XCTAssertNil(plans.offer)
        started = false
        plans.requestRecordStart(for: otherProduct, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertEqual(plans.offer?.productID, otherProduct.id)
        XCTAssertEqual(plans.offer?.plan, .free)
        XCTAssertFalse(started)
        plans.choose(.advertising)
        plans.offer = nil
        plans.resumePendingRecordStart()
        XCTAssertTrue(started)
        XCTAssertTrue(plans.showsAds)
        XCTAssertFalse(plans.canReplaceOldest(for: product.id))

        for _ in 10..<30 { context.insert(try makeRecord(for: product)) }
        try context.save()
        started = false
        plans.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertEqual(plans.offer?.plan, .advertising)
        XCTAssertFalse(started)
        plans.choose(.advertising, allowingReplacementFor: product.id)
        plans.offer = nil
        plans.resumePendingRecordStart()
        XCTAssertTrue(started)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceRecord>()), 40)

        let reopened = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(reopened.plan, .advertising)
        XCTAssertTrue(reopened.canReplaceOldest(for: product.id))
        started = false
        reopened.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertNil(reopened.offer)
        XCTAssertTrue(started)

        // プランを切り替えて元に戻しても以前の同意は再利用しない
        reopened.chooseInSettings(.free)
        XCTAssertFalse(reopened.canReplaceOldest(for: product.id))
        reopened.chooseInSettings(.advertising)
        started = false
        reopened.requestRecordStart(for: product, in: context, onReady: { started = true }, onFailure: { XCTFail() })
        XCTAssertEqual(reopened.offer?.plan, .advertising)
        XCTAssertFalse(started)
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
    func testCatalogLimitsExcludeArchivedItemsAndReservedStore() throws {
        for (plan, limit) in [(RecordPlan.free, 5), (.advertising, 20)] {
            let context = try makeContext()
            let products = (1...limit).map { Product(name: "商品 \($0)") }
            let stores = (1...limit).map { Store(name: "店舗 \($0)") }
            products.forEach { context.insert($0) }
            stores.forEach { context.insert($0) }

            // アーカイブ済みと旧データの固定候補は、表示中の件数に含めない
            let archivedProduct = Product(name: "非表示の商品")
            archivedProduct.archived = true
            context.insert(archivedProduct)
            let archivedStore = Store(name: "非表示の店舗")
            archivedStore.archived = true
            context.insert(archivedStore)
            let reserved = Store(name: "未選択")
            reserved.id = Store.unknownID
            context.insert(reserved)
            try context.save()

            for kind in [CatalogRegistrationKind.product, .store] {
                XCTAssertEqual(try kind.activeCount(in: context), limit)
                XCTAssertThrowsError(try kind.requireSlot(in: context, plan: plan)) {
                    XCTAssertEqual($0 as? CatalogRegistrationLimit, .init(kind: kind, limit: limit, count: limit))
                }
                XCTAssertNoThrow(try kind.requireSlot(in: context, plan: .plus))
            }

        }
    }

    @MainActor
    func testRestoreKeepsEverythingAndLimitsOnlyNewAdditions() throws {
        // 広告付きの上限も超える件数を用意し、どの無料プランでも復元後の追加だけを制限する
        let original = try makeContext()
        let products = (1...21).map { Product(name: "商品 \($0)") }
        let stores = (1...21).map { Store(name: "店舗 \($0)") }
        products.forEach { original.insert($0) }
        stores.forEach { original.insert($0) }
        let input = PriceInput(mode: .direct, directPrice: "100")
        let recordCount = 31
        for index in 0..<recordCount {
            original.insert(try PriceRecord(productID: products[0].id, storeID: stores[0].id,
                                            day: RecordDay.offset(20261216, by: -index),
                                            input: input, result: PriceCalculator.calculate(input)))
        }
        try original.save()

        let restored = try makeContext()
        let result = try SokoneBackup.snapshot(in: original).restore(in: restored)
        XCTAssertEqual(result, .init(productCount: 21, storeCount: 21, recordAdded: recordCount, recordUpdated: 0))
        XCTAssertEqual(try CatalogRegistrationKind.product.activeCount(in: restored), 21)
        XCTAssertEqual(try CatalogRegistrationKind.store.activeCount(in: restored), 21)
        XCTAssertEqual(try restored.fetchCount(FetchDescriptor<PriceRecord>()), recordCount)

        for (plan, limit) in [(RecordPlan.free, 5), (.advertising, 20)] {
            for kind in [CatalogRegistrationKind.product, .store] {
                XCTAssertThrowsError(try kind.requireSlot(in: restored, plan: plan)) {
                    XCTAssertEqual($0 as? CatalogRegistrationLimit, .init(kind: kind, limit: limit, count: 21))
                }
            }
            XCTAssertThrowsError(try restored.requiresPriceRecordReplacement(for: products[0].id, plan: plan,
                                                                             canReplaceOldest: true)) {
                XCTAssertEqual($0 as? RecordCapacityError, .alreadyOverLimit(count: recordCount))
            }
        }
    }

    #if DEBUG
    @MainActor
    func testDebugPlanAppliesLimitsAndPersistsWithoutChangingPurchasedPlan() throws {
        let suiteName = "SokoneTests.DebugPlan.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plans = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        plans.chooseInSettings(.advertising)
        plans.debugPlan = .plus
        XCTAssertNil(plans.plan.recordLimitPerProduct)
        XCTAssertNil(plans.plan.catalogLimit)
        XCTAssertEqual(plans.photoLimit, 5)
        XCTAssertFalse(plans.showsAds)

        let reopened = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(reopened.plan, .plus)
        reopened.chooseInSettings(.advertising)
        XCTAssertTrue(reopened.showsAds)
        reopened.chooseInSettings(.free)
        XCTAssertEqual(reopened.plan.recordLimitPerProduct, 10)
        XCTAssertEqual(reopened.plan.catalogLimit, 5)
        XCTAssertEqual(reopened.photoLimit, 1)
        let context = try makeContext()
        let product = Product(name: "対象商品")
        context.insert(product)
        for _ in 0..<10 { context.insert(try makeRecord(for: product)) }
        try context.save()
        reopened.requestRecordStart(for: product, in: context, onReady: { XCTFail() }, onFailure: { XCTFail() })
        XCTAssertEqual(reopened.offer?.plan, .free)
        reopened.choose(.free, allowingReplacementFor: product.id)
        XCTAssertTrue(reopened.canReplaceOldest(for: product.id))

        // デバッグの選択と入れ替え同意を保持し、解除後は実際の設定に戻る
        let restored = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertEqual(restored.debugPlan, .free)
        XCTAssertTrue(restored.canReplaceOldest(for: product.id))
        restored.chooseInSettings(.advertising)
        restored.chooseInSettings(.free)
        XCTAssertFalse(restored.canReplaceOldest(for: product.id))
        restored.debugPlan = nil
        XCTAssertEqual(restored.plan, .advertising)
        XCTAssertFalse(restored.canReplaceOldest(for: product.id))
        XCTAssertNil(RecordPlanStore(defaults: defaults, usesStoreKit: false).debugPlan)
    }
    #endif

    @MainActor
    func testFreePlanCanBeChangedWhilePurchaseStatusIsChecking() throws {
        let suiteName = "SokoneTests.CheckingPlan.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plans = RecordPlanStore(defaults: defaults)
        XCTAssertTrue(plans.isCheckingPurchase)

        // 購入の確認中でも無料プランの選択だけを保存できる
        plans.chooseInSettings(.advertising)
        XCTAssertEqual(plans.plan, .advertising)
        plans.chooseInSettings(.free)
        XCTAssertEqual(RecordPlanStore(defaults: defaults, usesStoreKit: false).plan, .free)
        XCTAssertFalse(plans.canReplaceOldest(for: UUID()))
    }

    @MainActor
    func testTotalCentsFollowsSavedResult() throws {
        let context = try makeContext()
        let product = Product(name: "比較用の金額")
        let record = try makeRecord(for: product, price: "333.33")
        context.insert(product)
        context.insert(record)
        XCTAssertEqual(record.totalCents, 33333)
        XCTAssertEqual(record.taxInclusiveTotal, record.result?.total)

        // 再計算した結果を保存すると、比較用の金額も同時に変わる
        var input = PriceInput()
        input.mode = .direct
        input.directPrice = "298"
        input.quantity = "3"
        try record.setResult(PriceCalculator.calculate(input))
        XCTAssertEqual(record.totalCents, 29800)
        XCTAssertEqual(record.quantity, 3)
        XCTAssertEqual(record.comparablePrice, record.result.map { $0.total / 3 })

        // 補完前の記録は、保存済みの計算結果から値を補う
        record.totalCents = nil
        try context.save()
        XCTAssertEqual(try context.fillMissingTotalCents(), 1)
        XCTAssertEqual(record.totalCents, 29800)
        XCTAssertEqual(try context.fillMissingTotalCents(), 0)
    }

    @MainActor
    func testFailedMutationKeepsEarlierUnsavedChanges() throws {
        let context = try makeContext()
        let (product, store, _) = try seed(context)
        // この操作より前の未保存の変更は、操作が失敗しても失われない
        product.memo = "先に変更したメモ"
        XCTAssertThrowsError(try context.performCatalogMutation(.stores, persist: { _ in throw SimulatedError.failure }) { mutation in
            mutation.preserve(store, \.name)
            store.name = "失敗する変更"
        })
        XCTAssertEqual(store.name, "いつもの店")
        XCTAssertEqual(product.memo, "先に変更したメモ")
        let reopened = ModelContext(context.container)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Product>()).first?.memo, "先に変更したメモ")
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<Store>()).first?.name, "いつもの店")
    }

    @MainActor
    func testProductTagsAlwaysHaveMasters() throws {
        let context = try makeContext()
        let (product, _, _) = try seed(context)
        // タグ一覧に無い商品タグ（表記ゆれの重複を含む）を、1件ずつ登録する
        product.tags = ["食品", "特売", "ﾄｸﾊﾞｲ", "Sale", "sale"]
        try context.save()
        XCTAssertEqual(try context.insertMissingTagMasters(), 3)
        try context.save()
        XCTAssertEqual(try context.insertMissingTagMasters(), 0)
        XCTAssertEqual(try ProductTagLimit.savedKeys(in: context),
                       Set(["食品", "特売", "ﾄｸﾊﾞｲ", "Sale"].map(searchKey)))

        // 商品だけにタグが残るバックアップを読み込んでも、タグ一覧に登録される
        var backup = try SokoneBackup.snapshot(in: context)
        backup.tags = []
        backup.products[0].tagNames = "まとめ買い"
        let restored = try makeContext()
        _ = try SokoneBackup.restore(JSONEncoder().encode(backup), in: restored)
        XCTAssertEqual(try restored.fetch(FetchDescriptor<ProductTag>()).map(\.name), ["まとめ買い"])
    }

    @MainActor
    func testDeletedProductForgetsReplacementAcknowledgement() throws {
        let suiteName = "SokoneTests.Forget.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plans = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        let deleted = UUID()
        let kept = UUID()
        plans.choose(.advertising, allowingReplacementFor: deleted)
        plans.choose(.advertising, allowingReplacementFor: kept)
        plans.forgetProduct(deleted)
        XCTAssertFalse(plans.canReplaceOldest(for: deleted))
        XCTAssertTrue(plans.canReplaceOldest(for: kept))
        // 開き直しても、削除した商品の同意は戻らない
        let reopened = RecordPlanStore(defaults: defaults, usesStoreKit: false)
        XCTAssertFalse(reopened.canReplaceOldest(for: deleted))
        XCTAssertTrue(reopened.canReplaceOldest(for: kept))
    }

    func testCentsRejectsFractionsBelowOneSen() {
        XCTAssertEqual(PriceRecord.cents(Decimal(string: "1211.76")!), 121176)
        XCTAssertNil(PriceRecord.cents(Decimal(1000) / 3))
        XCTAssertNil(PriceRecord.cents(-1))
        XCTAssertEqual(wholeYen(Decimal(string: "1211.76")!), 1211)
        XCTAssertEqual(wholeYen(Decimal(string: "-10.5")!), -10)
    }

    @MainActor
    private func makeContext() throws -> ModelContext {
        let schema = Schema(versionedSchema: SokoneSchemaV1.self)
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
    private func makeRecord(for product: Product, storeID: UUID = Store.unknownID, day: Int = 20261212,
                            price: String = "1211.76") throws -> PriceRecord {
        var input = PriceInput()
        input.mode = .direct
        input.directPrice = price
        return try PriceRecord(productID: product.id, storeID: storeID, day: day, input: input,
                               result: PriceCalculator.calculate(input))
    }
}
