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
        try? context.fillMissingTotalCents()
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
        return try ModelContainer(for: schema, configurations: [configuration])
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
                    .task(id: automaticBackupDestination) {
                        // プレミアムで保存先が設定済みの間だけ、アプリの使用中に実行する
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

    private var automaticBackupDestination: UUID? {
        guard scenePhase == .active, recordPlans.plan == .plus,
              automaticBackup.bookmark != nil, !Self.isTakingScreenshots else { return nil }
        return automaticBackup.destinationVersion
    }

    @MainActor
    private func removeExpiredLocationsIfDue(in container: ModelContainer) async {
        guard lastLocationCleanup + cleanupInterval <= Date.now.timeIntervalSince1970 else { return }
        // 初回表示を優先し、すぐに画面を離れた場合は次の機会に見送る
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        let now = Date.now.timeIntervalSince1970
        guard !Task.isCancelled, lastLocationCleanup + cleanupInterval <= now else { return }
        lastLocationCleanup = now

        // 画面から完了を待たず、古い位置情報だけを低優先度で整理する
        Task.detached(priority: .background) { [logger] in
            do {
                try StoreLocationHistory.removeExpiredSamples(in: container)
            } catch {
                logger.error("古い位置情報を削除できませんでした: \(error.localizedDescription, privacy: .private)")
            }
        }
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
    for (index, sample) in samples.enumerated() {
        let product = Product(name: sample.name)
        product.memo = sample.memo
        product.tags = sample.tags
        product.manualOrder = index
        context.insert(product)

        for (offset, price) in sample.prices.reversed().enumerated() {
            let input = PriceInput(mode: .direct, directPrice: String(price))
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
