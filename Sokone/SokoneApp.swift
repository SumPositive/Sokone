import Combine
import OSLog
import SwiftData
import SwiftUI

@main
struct SokoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("lastPriceRecordCleanup") private var lastLocationCleanup = 0.0
    @State private var recordPlans = RecordPlanStore(usesStoreKit: !SokoneApp.isTakingScreenshots)
    @State private var automaticBackup = AutomaticBackup()
    // 画面を開いたまま日付や時差が変わっても、比較の基準日を今日に保つ
    @State private var today = RecordDay.key(.now)
    private let logger = Logger(subsystem: "com.azukid.sokone", category: "PriceRecords")
    private let cleanupInterval: TimeInterval = 7 * 24 * 60 * 60
    // 撮影時だけサンプルデータを使い、OSの許可ダイアログを出さない
    static var isTakingScreenshots: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SOKONE_SCREENSHOTS")
        #else
        false
        #endif
    }

    // アカウントや同期を使わず端末に保存する
    private let storage: Result<ModelContainer, Error> = Result {
        let container = try makeContainer()
        let context = container.mainContext
        // 比較用の金額を追加する前の記録に、一度だけ値を補う（補完済みなら対象は0件）
        _ = try? context.fillMissingTotalCents()
        // タグ一覧に無い商品タグがあれば登録し、タグ一覧と割り当てを一致させる
        if ((try? context.insertMissingTagMasters()) ?? 0) > 0 { try? context.save() }
        return container
    }

    @MainActor
    private static func makeContainer() throws -> ModelContainer {
        // 保存形式の版を明示し、将来の移行計画で現在の形を識別できるようにする
        let schema = Schema(versionedSchema: SokoneSchemaV1.self)
        #if DEBUG
        if isTakingScreenshots {
            return try screenshotContainer(for: schema)
        }
        if NSClassFromString("XCTestCase") != nil {
            // アプリ内で単体テストを実行しても端末のDBを開かない
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [configuration])
        }
        #endif
        let configuration = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        let defaults = UserDefaults.standard
        let presetKey = "catalog.shouldInstallStarterPreset"
        // DBを作る前に新規インストールか判定し、保存に失敗した場合は次回に再試行する
        if defaults.object(forKey: presetKey) == nil {
            defaults.set(!FileManager.default.fileExists(atPath: configuration.url.path), forKey: presetKey)
        }
        let container = try ModelContainer(for: schema, configurations: [configuration])
        if defaults.bool(forKey: presetKey) {
            try installStarterCatalog(in: container.mainContext, on: .now)
            defaults.set(false, forKey: presetKey)
        }
        return container
    }

    @MainActor
    static func installStarterCatalog(in context: ModelContext, on date: Date) throws {
        // 初期登録の直後に起動が中断されても、保存済みのサンプルを重複させない
        guard try context.fetchCount(FetchDescriptor<Product>()) == 0,
              try context.fetchCount(FetchDescriptor<ProductTag>()) == 0,
              try context.fetchCount(FetchDescriptor<Store>()) == 0,
              try context.fetchCount(FetchDescriptor<PriceRecord>()) == 0 else { return }

        // 商品と店舗には、サンプルの使い方を案内する共通のメモを入れる
        let memo = String(localized: "サンプルです。修正してお使いください")
        let market = Store(name: "スーパーA")
        let convenienceStore = Store(name: "コンビニA")
        market.memo = memo
        convenienceStore.memo = memo
        let tags = ["お気に入り", "飲み物", "常備品", "食品", "日用品", "冷凍", "菓子"]
        let today = RecordDay.key(date)
        // 天然水とたまごに同じ3日分の購入記録を入れ、フルグラには定価を1件入れる
        let yesterday = RecordDay.offset(today, by: -1)
        let threeWeeksAgo = RecordDay.offset(today, by: -21)
        let oneMonthAgo = RecordDay.calendar.date(byAdding: .month, value: -1, to: date)
            .map(RecordDay.key) ?? RecordDay.offset(today, by: -30)
        let twoMonthsAgo = RecordDay.calendar.date(byAdding: .month, value: -2, to: date)
            .map(RecordDay.key) ?? RecordDay.offset(today, by: -60)
        // 天然水は6本入りのため、各記録で1本あたりの価格を表示する
        let samples: [(name: String, tags: [String], capacity: String?, records: [(day: Int, price: Int, purchased: Bool)])] = [
            ("💧天然水 2L 6本", ["飲み物", "常備品"], "6", [(yesterday, 398, true), (threeWeeksAgo, 428, true), (twoMonthsAgo, 458, true)]),
            ("🥚たまご 10個", ["食品", "常備品"], nil, [(yesterday, 258, true), (threeWeeksAgo, 248, true), (twoMonthsAgo, 278, true)]),
            ("🥣フルグラ", ["食品", "常備品"], nil, [(oneMonthAgo, 898, false)])
        ]
        try context.performCatalogMutation(.all) { _ in
            for tag in tags { context.insert(ProductTag(name: tag)) }
            context.insert(market)
            context.insert(convenienceStore)
            for (index, sample) in samples.enumerated() {
                let product = Product(name: sample.name)
                product.memo = memo
                product.tags = sample.tags
                product.manualOrder = index
                product.lastSelectedStoreID = market.id
                context.insert(product)
                for entry in sample.records {
                    let input = PriceInput(mode: .direct, directPrice: String(entry.price),
                                           comparisonCapacity: sample.capacity)
                    let record = try PriceRecord(productID: product.id, storeID: market.id, day: entry.day,
                                                 input: input, result: PriceCalculator.calculate(input))
                    record.wasPurchased = entry.purchased
                    if !entry.purchased { record.memo = String(localized: "定価") }
                    context.insert(record)
                }
            }
        }
    }

    init() {
        // ナビゲーションタイトルは内容より目立たないよう、少し薄くする（ライト・ダークとも追従する）
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: UIColor.label.withAlphaComponent(0.6)]
    }

    var body: some Scene {
        WindowGroup {
            switch storage {
            case .success(let container):
                CatalogHome()
                    .appliesAppearanceMode()
                    // シートも含め、見出しと値の行が大きな文字で2行になったときは値を右端にそろえる
                    .labeledContentStyle(AdaptiveLabeledContentStyle())
                    .modelContainer(container)
                    .environment(recordPlans)
                    .environment(automaticBackup)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .environment(\.calendar, RecordDay.calendar)
                    .environment(\.recordToday, today)
                    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                        refreshToday()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in
                        refreshToday()
                    }
                    .onChange(of: scenePhase) { if scenePhase == .active { refreshToday() } }
                    .task { await recordPlans.observePurchases() }
                    .task(id: scenePhase) {
                        if scenePhase == .active { await recordPlans.refreshEntitlement() }
                    }
                    .task(id: scenePhase) {
                        if scenePhase == .active { await removeExpiredLocationsIfDue(in: container) }
                    }
                    .onChange(of: scenePhase) {
                        if scenePhase == .background { saveBackupWhenLeaving(in: container) }
                    }
                    .task(id: automaticBackupDestination) {
                        // プレミアムで自動バックアップがオンの間だけ、アプリの使用中に実行する
                        if automaticBackupDestination != nil {
                            await automaticBackup.runWhileActive(in: container.mainContext, plans: recordPlans)
                        }
                    }
            case .failure:
                ContentUnavailableView("記録を開けません", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text("アプリを開き直してください"))
            }
        }
    }

    private func refreshToday() {
        let current = RecordDay.key(.now)
        if today != current { today = current }
    }

    // 店頭で入力してすぐ閉じても保存できるよう、iOSに短い実行時間を求めて書き出す
    @MainActor
    private func saveBackupWhenLeaving(in container: ModelContainer) {
        guard recordPlans.plan == .plus, automaticBackup.isEnabled, !Self.isTakingScreenshots else { return }
        let time = BackgroundTime()
        Task {
            await automaticBackup.saveWhenLeaving(in: container.mainContext)
            time.end()
        }
    }

    private var automaticBackupDestination: UUID? {
        guard scenePhase == .active, recordPlans.plan == .plus,
              automaticBackup.isEnabled, !Self.isTakingScreenshots else { return nil }
        return automaticBackup.destinationVersion
    }

    @MainActor
    private func removeExpiredLocationsIfDue(in container: ModelContainer) async {
        guard lastLocationCleanup + cleanupInterval <= Date.now.timeIntervalSince1970 else { return }
        // 初回表示を優先し、すぐに画面を離れた場合は次の機会に見送る
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        let now = Date.now.timeIntervalSince1970
        guard !Task.isCancelled, lastLocationCleanup + cleanupInterval <= now else { return }
        // 記録保存時の位置更新と順番に処理し、失敗したら次回に再試行する
        do {
            try StoreLocationHistory.removeExpiredSamples(in: container)
            lastLocationCleanup = now
        } catch {
            logger.error("古い位置情報を削除できませんでした: \(error.localizedDescription, privacy: .private)")
        }
    }
}

// アプリを離れた後の実行時間を、完了か期限切れのどちらかで一度だけ返す
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

extension EnvironmentValues {
    // 端末の暦日で表した今日。日付の変更や時差の変更で更新される
    @Entry var recordToday: Int = RecordDay.key(.now)
}

#if DEBUG
// 撮影用データはメモリ内だけに保存し、起動日からの相対日付で履歴を用意する
@MainActor
private func screenshotContainer(for schema: Schema) throws -> ModelContainer {
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: schema, configurations: [configuration])
    let context = container.mainContext
    let markets = [Store(name: "みどりスーパー"), Store(name: "まちの食品館"), Store(name: "ひだまりマート")]
    for market in markets { context.insert(market) }

    // コーヒーは13日分用意し、連続する記録が同額にならないようにする
    let samples: [(name: String, memo: String, tags: [String], prices: [Int])] = [
        ("☕️コーヒー粉", "深煎りブレンド 240g", ["お気に入り", "飲み物"],
         [718, 668, 698, 638, 678, 698, 648, 598, 698, 578, 648, 618, 598]),
        ("🥚たまご", "10個入り", ["食品", "常備品"], [298, 278, 258, 298, 238, 278, 248, 268]),
        ("🥛牛乳", "成分無調整 1L", ["飲み物", "常備品"], [228, 218, 208, 228, 218]),
        ("🍞食パン", "6枚切り", ["食品", "常備品"], [198, 178, 188, 168]),
        ("🧻ティッシュ", "5箱パック", ["日用品"], [428, 398, 378]),
        ("🥟冷凍餃子", "12個入り", ["食品", "冷凍"], [298, 278, 248])
    ]
    let today = RecordDay.key(.now)
    let testsSavedPrice = ProcessInfo.processInfo.arguments.contains("-SOKONE_TEST_SAVED_PRICE")
    for (index, sample) in samples.enumerated() {
        let product = Product(name: sample.name)
        product.memo = sample.memo
        product.tags = sample.tags
        product.manualOrder = index
        context.insert(product)

        for (offset, price) in sample.prices.reversed().enumerated() {
            // 初回の価格シートを検証するときだけ、最新の記録に税込の表示価格を用意する
            let input = testsSavedPrice && index == 0 && offset == 0
                ? PriceInput(price: "1234", tax: .including)
                : PriceInput(mode: .direct, directPrice: String(price))
            let record = try PriceRecord(productID: product.id, storeID: markets[offset % markets.count].id,
                                         day: RecordDay.offset(today, by: -(offset * 4)),
                                         input: input, result: PriceCalculator.calculate(input))
            record.wasPurchased = offset % 3 != 2
            context.insert(record)
        }
    }
    try context.save()
    return container
}
#endif
