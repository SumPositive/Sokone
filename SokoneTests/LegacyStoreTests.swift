// 位置情報保存を追加する前のモデルでDBを作り、現行の版（SokoneSchemaV1）で開き直す

import Foundation
import SwiftData
import XCTest
@testable import Sokone

final class LegacyStoreTests: XCTestCase {
    @MainActor
    func testDatabaseFromBeforeLocationStorageOpensWithExistingRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.store")
        let ids = try writeLegacyDatabase(at: url)
        // 旧版の属性を外し比較用の金額を加えた現行の版で、同じDBを開き直す
        let schema = Schema(versionedSchema: SokoneSchemaV1.self)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let record = try XCTUnwrap(context.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertNil(record.totalCents)
        XCTAssertEqual(try context.fillMissingTotalCents(), 1)
        XCTAssertEqual(record.totalCents, 121176)
        XCTAssertEqual(record.productID, ids.product)
        XCTAssertEqual(record.storeID, ids.store)
        XCTAssertEqual(record.taxInclusiveTotal, Decimal(string: "1211.76"))
        XCTAssertEqual(record.memo, "改行を含む\n旧データ")
        XCTAssertEqual(record.wasPurchased, true)
        XCTAssertNil(record.storeLocationData)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Product>()).first?.lastSelectedStoreID, ids.store)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ProductTag>()).first?.name, "食品")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Store>()).first?.name, "旧店舗")
    }

    @MainActor
    private func writeLegacyDatabase(at url: URL) throws -> (product: UUID, store: UUID) {
        let schema = Schema([Legacy.Product.self, Legacy.ProductTag.self, Legacy.Store.self, Legacy.PriceRecord.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let product = Legacy.Product(name: "旧商品")
        let store = Legacy.Store(name: "旧店舗")
        product.lastSelectedStoreID = store.id
        product.tagNames = "食品"
        var input = PriceInput()
        input.mode = .direct
        input.directPrice = "1211.76"
        let record = try Legacy.PriceRecord(productID: product.id, storeID: store.id, input: input)
        context.insert(product)
        context.insert(store)
        context.insert(Legacy.ProductTag(name: "食品"))
        context.insert(record)
        try context.save()
        return (product.id, store.id)
    }
}

// 保持していた全属性と既定値は、測位機能導入直前のモデル（0118eee）に合わせる
// 容量・定価・閲覧回数などの旧属性は、現行の版で外したことを確かめるために残す
private enum Legacy {
    @Model
    final class Product {
        @Attribute(.unique) var id: UUID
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
        var archived = false

        init(name: String) {
            id = UUID()
            self.name = name
            capacity = ""
            unit = "g"
        }
    }

    @Model
    final class ProductTag {
        @Attribute(.unique) var key: String
        var name: String

        init(name: String) {
            key = name
            self.name = name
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

        init(name: String) {
            id = UUID()
            self.name = name
            address = ""
            phone = ""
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
        var wasPurchased: Bool?
        var memo: String?
        var calculationVersion = 1
        var createdAt: Date

        init(productID: UUID, storeID: UUID, input: PriceInput) throws {
            id = UUID()
            self.productID = productID
            self.storeID = storeID
            day = 20261212
            inputData = try JSONEncoder().encode(input)
            resultData = try JSONEncoder().encode(PriceCalculator.calculate(input, version: 2))
            quantity = 1
            total = 1211
            effectiveTotal = 1211
            isDirect = true
            wasPurchased = true
            memo = "改行を含む\n旧データ"
            calculationVersion = 2
            createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        }
    }
}
