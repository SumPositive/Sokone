// 自動バックアップ
// iCloud Driveの「底値メモ／Sokone_Automatic_Backups」か、利用者が選んだフォルダへのJSON保存と、端末ごとの世代管理を行う

import CryptoKit
import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class AutomaticBackup {
    // 保存処理とプラン説明で共通の世代数を使う
    nonisolated static let generationCount = 5
    private static let interval: TimeInterval = 24 * 60 * 60

    private let defaults: UserDefaults
    let sourceID: UUID
    private var lastCheckedAt: Date?
    private var lastDigest: Data?

    private(set) var isEnabled: Bool
    // 利用者が選んだ保存先。nilなら既定の「底値メモ／Sokone_Automatic_Backups」に保存する
    private(set) var bookmark: Data?
    private(set) var destinationVersion = UUID()
    private(set) var folderName: String?
    private(set) var lastSavedAt: Date?
    private(set) var isSaving = false
    private(set) var failed = false
    private(set) var iCloudUnavailable = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let id = defaults.string(forKey: "automaticBackup.sourceID").flatMap(UUID.init(uuidString:)) ?? UUID()
        sourceID = id
        defaults.set(id.uuidString, forKey: "automaticBackup.sourceID")
        let savedBookmark = defaults.data(forKey: "automaticBackup.folder")
        bookmark = savedBookmark
        // オン・オフを別に保存する前の版では、保存先があることをオンとして扱っていた
        isEnabled = defaults.object(forKey: "automaticBackup.enabled") as? Bool ?? (savedBookmark != nil)
        folderName = defaults.string(forKey: "automaticBackup.folderName")
        lastSavedAt = defaults.object(forKey: "automaticBackup.lastSaved") as? Date
        lastCheckedAt = defaults.object(forKey: "automaticBackup.lastChecked") as? Date
        lastDigest = defaults.data(forKey: "automaticBackup.digest")
    }

    func start() {
        // 保存先が変わらなければ前回の内容を覚えておき、オンにし直すだけでは新しい世代を作らない
        restartSchedule()
        isEnabled = true
        defaults.set(true, forKey: "automaticBackup.enabled")
    }

    func useDefaultFolder() {
        guard bookmark != nil else { return restartSchedule() }
        bookmark = nil
        folderName = nil
        defaults.removeObject(forKey: "automaticBackup.folder")
        defaults.removeObject(forKey: "automaticBackup.folderName")
        forgetSavedContent()
        restartSchedule()
    }

    func chooseFolder(_ url: URL) async {
        // 「底値メモ」かその中の保存用フォルダを選んだ場合は、既定の保存先として扱う
        let isDefault = await Task.detached(priority: .userInitiated) {
            AutomaticBackupFiles.isDefaultFolder(url, in: AutomaticBackupFiles.defaultFolder())
        }.value
        if isDefault { return useDefaultFolder() }
        // アプリを開き直した後も、利用者が選んだフォルダに書き込めるようにする
        do {
            guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
            defer { url.stopAccessingSecurityScopedResource() }
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            folderName = url.lastPathComponent
            defaults.set(folderName, forKey: "automaticBackup.folderName")
            defaults.set(data, forKey: "automaticBackup.folder")
            bookmark = data
            forgetSavedContent()
            restartSchedule()
        } catch {
            failed = true
            iCloudUnavailable = false
        }
    }

    func stop() {
        // 選んだ保存先は残し、次にオンにしたときも同じ場所に保存する
        isEnabled = false
        failed = false
        iCloudUnavailable = false
        defaults.set(false, forKey: "automaticBackup.enabled")
    }

    private func restartSchedule() {
        // 次の定期確認を待たずに、現在の保存先への保存を試す
        lastCheckedAt = nil
        failed = false
        iCloudUnavailable = false
        defaults.removeObject(forKey: "automaticBackup.lastChecked")
        destinationVersion = UUID()
    }

    private func forgetSavedContent() {
        // 保存先を変えたときは、同じ内容でも新しい保存先に書き出す。書き出し済みのファイルは削除しない
        lastSavedAt = nil
        lastDigest = nil
        defaults.removeObject(forKey: "automaticBackup.lastSaved")
        defaults.removeObject(forKey: "automaticBackup.digest")
    }

    func runWhileActive(in context: ModelContext, plans: RecordPlanStore) async {
        // 画面の初期表示を優先し、長時間開いたままでも保存の機会を作る
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled, plans.plan == .plus, isEnabled {
            // 前の保存先への書き込みや編集と重なって見送ったときは、短い間隔で試し直す
            let postponed = await saveIfDue(in: context, since: lastCheckedAt)
            try? await Task.sleep(for: .seconds(postponed ? 5 : 60 * 60))
        }
    }

    // アプリを離れるときに、起動時の確認より後に入力した記録を保存する
    func saveWhenLeaving(in context: ModelContext) async {
        _ = await saveIfDue(in: context, since: lastSavedAt)
    }

    // ほかの処理と重なって保存を見送った場合だけtrueを返す
    private func saveIfDue(in context: ModelContext, since last: Date?) async -> Bool {
        guard isEnabled else { return false }
        let bookmark = self.bookmark
        let version = destinationVersion
        let now = Date.now
        if let last, now < last.addingTimeInterval(Self.interval), last <= now { return false }
        guard !context.hasChanges, !isSaving else { return true }

        isSaving = true
        defer { isSaving = false }
        do {
            let backup = try SokoneBackup.snapshot(in: context)
            // 初期状態の空データで、機種変更前のバックアップを置き換えない
            guard !backup.products.isEmpty || !backup.stores.isEmpty || !backup.tags.isEmpty || !backup.records.isEmpty else { return false }
            let owner = sourceID
            let previousDigest = lastDigest
            let count = Self.generationCount
            let outcome = try await Task.detached(priority: .utility) {
                try AutomaticBackupFiles.save(backup, to: bookmark, owner: owner,
                                              previousDigest: previousDigest, keeping: count)
            }.value
            guard isEnabled, destinationVersion == version else { return false }
            if let refreshed = outcome.refreshedBookmark {
                // フォルダの移動などで古くなった参照を作り直し、次回からはそれを使う
                // 保存先は変わらないため、実行中の自動保存は続ける
                self.bookmark = refreshed
                defaults.set(refreshed, forKey: "automaticBackup.folder")
            }
            if let result = outcome.digest {
                lastSavedAt = backup.exportedAt
                defaults.set(lastSavedAt, forKey: "automaticBackup.lastSaved")
                lastDigest = result
                defaults.set(result, forKey: "automaticBackup.digest")
            }
            lastCheckedAt = now
            defaults.set(now, forKey: "automaticBackup.lastChecked")
            failed = false
            iCloudUnavailable = false
        } catch {
            guard isEnabled, destinationVersion == version else { return false }
            failed = true
            iCloudUnavailable = error is AutomaticBackupFiles.ICloudUnavailable
        }
        return false
    }
}

// 既定の保存先にある自動バックアップの一覧
// 機種変更の直後など、まだ端末に届いていないファイルも出せるようiCloudに問い合わせる
@MainActor
@Observable
final class AutomaticBackupList {
    enum State {
        case loading
        case unavailable
        case loaded([AutomaticBackupFiles.Entry])
    }

    private(set) var state = State.loading

    // 画面の表示中だけ監視し、呼び出し元のタスクが取り消されたら終える
    func observe() async {
        state = .loading
        let folder = await Task.detached(priority: .userInitiated) { AutomaticBackupFiles.defaultFolder() }.value
        guard !Task.isCancelled else { return }
        guard folder != nil else {
            state = .unavailable
            return
        }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "Sokone_Auto_*.json")
        // 検索を始める前に通知を受け取れるようにし、最初の結果を取りこぼさない
        let updates = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let center = NotificationCenter.default
            let names: [Notification.Name] = [.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate]
            let observers = names.map { name in
                center.addObserver(forName: name, object: query, queue: .main) { _ in continuation.yield() }
            }
            continuation.onTermination = { _ in observers.forEach { center.removeObserver($0) } }
        }
        guard query.start() else {
            state = .unavailable
            return
        }
        defer { query.stop() }
        for await _ in updates {
            query.disableUpdates()
            let urls = query.results.compactMap {
                ($0 as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL
            }
            query.enableUpdates()
            state = .loaded(AutomaticBackupFiles.entries(from: urls))
        }
    }
}

// ファイルの処理はメインスレッドを離れ、保存先へのアクセスとファイル協調をまとめて行う
enum AutomaticBackupFiles {
    // 既定の保存先でも利用者が選んだフォルダでも、ほかのファイルと混ざらないよう同じ名前のフォルダを作る
    static let directoryName = "Sokone_Automatic_Backups"

    struct ICloudUnavailable: Error {}

    // ファイル名から読み取った保存日時と、保存した端末の識別子
    struct Entry: Identifiable, Sendable {
        let url: URL
        let date: Date
        let owner: UUID
        var id: URL { url }
    }

    // iCloud Driveに「底値メモ」と表示されるフォルダ。iCloudを使えなければnil
    // 準備に時間がかかることがあるため、メインスレッドの外で呼ぶ
    static func defaultFolder() -> URL? {
        FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true)
    }

    static func isDefaultFolder(_ url: URL, in defaultFolder: URL?) -> Bool {
        guard let defaultFolder else { return false }
        let path = url.resolvingSymlinksInPath().path
        let base = defaultFolder.resolvingSymlinksInPath()
        return path == base.path || path == base.appendingPathComponent(directoryName).path
    }

    struct Outcome: Sendable {
        // 新しい世代を書き出した場合だけ、その内容のダイジェスト
        let digest: Data?
        // 参照が古くなっていた場合に作り直したブックマーク
        let refreshedBookmark: Data?
    }

    static func save(_ backup: SokoneBackup, to bookmark: Data?, owner: UUID,
                     previousDigest: Data?, keeping count: Int) throws -> Outcome {
        guard let bookmark else {
            guard let folder = defaultFolder() else { throw ICloudUnavailable() }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let digest = try save(backup, in: folder, owner: owner, previousDigest: previousDigest, keeping: count)
            return Outcome(digest: digest, refreshedBookmark: nil)
        }
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
        defer { folder.stopAccessingSecurityScopedResource() }
        // 古い参照でも解決できたフォルダには書き込み、アクセス中に参照を作り直す
        // 作り直せなくても、今回の保存は続ける
        let refreshed = stale
            ? try? folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            : nil
        let digest = try save(backup, in: folder, owner: owner, previousDigest: previousDigest, keeping: count)
        return Outcome(digest: digest, refreshedBookmark: refreshed)
    }

    static func save(_ backup: SokoneBackup, in folder: URL, owner: UUID,
                     previousDigest: Data?, keeping count: Int) throws -> Data? {
        let digest = try contentDigest(backup)
        let data = try digest == previousDigest ? nil : backup.exportData()
        var coordinationError: NSError?
        var fileError: Error?
        var wroteBackup = false
        let manager = FileManager.default
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { base in
            do {
                // 保存先の中に自動保存専用のフォルダを作る
                let directory = base.appendingPathComponent(directoryName, isDirectory: true)
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let generations = try backups(in: directory, owner: owner, manager: manager)
                if data != nil || generations.isEmpty {
                    let filename = backupName(date: backup.exportedAt, owner: owner)
                    let url = directory.appendingPathComponent(filename)
                    try (data ?? backup.exportData()).write(to: url, options: .atomic)
                    wroteBackup = true
                }
                // 書き出しが失敗した場合は、既存の世代をそのまま残す
                try? prune(in: directory, owner: owner, keeping: count, manager: manager)
            } catch {
                fileError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let fileError { throw fileError }
        return wroteBackup ? digest : nil
    }

    private static func contentDigest(_ backup: SokoneBackup) throws -> Data {
        // 書き出し日時と取得順の違いだけで新しい世代を作らない
        var content = backup
        content.exportedAt = .distantPast
        content.products.sort { $0.id.uuidString < $1.id.uuidString }
        content.stores.sort { $0.id.uuidString < $1.id.uuidString }
        content.tags.sort { $0.key < $1.key }
        content.records.sort { $0.id.uuidString < $1.id.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(content)))
    }

    // 保存用フォルダの直下にある自動バックアップだけを、新しい順に返す
    static func entries(from urls: [URL]) -> [Entry] {
        let formatter = nameDateFormatter()
        return urls.compactMap { url -> Entry? in
            guard url.deletingLastPathComponent().lastPathComponent == directoryName,
                  let name = nameParts(of: url), let date = formatter.date(from: name.date) else { return nil }
            return Entry(url: url, date: date, owner: name.owner)
        }.sorted { ($1.date, $1.url.lastPathComponent) < ($0.date, $0.url.lastPathComponent) }
    }

    private static func nameParts(of url: URL) -> (date: String, owner: UUID)? {
        let name = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard url.pathExtension == "json", name.count == 6, name[0] == "Sokone", name[1] == "Auto",
              let owner = UUID(uuidString: String(name[4])), UUID(uuidString: String(name[5])) != nil else { return nil }
        return ("\(name[2])_\(name[3])", owner)
    }

    private static func backupName(date: Date, owner: UUID) -> String {
        "Sokone_Auto_\(nameDateFormatter().string(from: date))_\(owner.uuidString)_\(UUID().uuidString).json"
    }

    private static func nameDateFormatter() -> DateFormatter {
        // 端末の言語や時差設定が変わっても、ファイル名の順で保存日時を比較する
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmssSSS'Z'"
        return formatter
    }

    private static let itemKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey
    ]

    private static func backups(in folder: URL, owner: UUID, manager: FileManager) throws -> [URL] {
        let keys = itemKeys
        let entries = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return try entries.filter { url in
            // 手動ファイルや別端末のバックアップは整理の対象に含めない
            guard nameParts(of: url)?.owner == owner else { return false }
            let values = try url.resourceValues(forKeys: keys)
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $1.lastPathComponent < $0.lastPathComponent }
    }

    private static func prune(in folder: URL, owner: UUID, keeping count: Int, manager: FileManager) throws {
        let generations = try backups(in: folder, owner: owner, manager: manager)
        guard count < generations.count else { return }
        // iCloudへの送信待ちがあれば、以前の世代を残して次回に整理する
        for url in generations.prefix(count) {
            let values = try url.resourceValues(forKeys: itemKeys)
            if values.isUbiquitousItem == true, values.ubiquitousItemIsUploaded != true { return }
        }
        for url in generations.dropFirst(count) { try manager.removeItem(at: url) }
    }
}
