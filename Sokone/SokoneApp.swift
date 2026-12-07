import SwiftData
import SwiftUI

@main
struct SokoneApp: App {
    // アカウントや同期を使わず端末に保存する
    private let storage: Result<ModelContainer, Error> = Result {
        let schema = Schema([Product.self, Store.self, PriceRecord.self])
        let configuration = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    var body: some Scene {
        WindowGroup {
            switch storage {
            case .success(let container):
                CatalogHome()
                    .modelContainer(container)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .environment(\.calendar, RecordDay.calendar)
            case .failure:
                ContentUnavailableView("記録を開けません", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text("アプリを開き直してください"))
            }
        }
    }
}
