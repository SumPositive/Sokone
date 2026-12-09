import OSLog
import SwiftData
import SwiftUI

@main
struct SokoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("lastPriceRecordCleanup") private var lastPriceRecordCleanup = 0.0
    private let logger = Logger(subsystem: "com.azukid.sokone", category: "PriceRecords")
    private let cleanupInterval: TimeInterval = 7 * 24 * 60 * 60
    // アカウントや同期を使わず端末に保存する
    private let storage: Result<ModelContainer, Error> = Result {
        // タグ名を商品への割り当てと別に保存する
        let schema = Schema([Product.self, ProductTag.self, Store.self, PriceRecord.self])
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
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .environment(\.calendar, RecordDay.calendar)
                    .task(id: scenePhase) {
                        if scenePhase == .active { await removeExpiredRecordsIfDue(in: container) }
                    }
            case .failure:
                ContentUnavailableView("記録を開けません", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text("アプリを開き直してください"))
            }
        }
    }

    @MainActor
    private func removeExpiredRecordsIfDue(in container: ModelContainer) async {
        guard lastPriceRecordCleanup + cleanupInterval <= Date.now.timeIntervalSince1970 else { return }
        // 初回表示を優先し、すぐに画面を離れた場合は次の機会に見送る
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        let now = Date.now.timeIntervalSince1970
        guard !Task.isCancelled, lastPriceRecordCleanup + cleanupInterval <= now else { return }
        lastPriceRecordCleanup = now

        // 画面から完了を待たず、削除を低優先度のまま進める
        Task.detached(priority: .background) { [logger] in
            do {
                try PriceRecord.removeExpired(in: container)
            } catch {
                logger.error("期限切れの価格記録を削除できませんでした: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}
