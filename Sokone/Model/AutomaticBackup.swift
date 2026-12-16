// 自動バックアップ
// iCloud Driveの「底値メモ／AutoBackup」か、利用者が選んだフォルダへのJSON保存と、端末ごとの世代管理を行う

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
    private let sourceID: UUID
    private var lastCheckedAt: Date?
    private var lastDigest: Data?

    private(set) var isEnabled: Bool
    // 利用者が選んだ保存先。nilなら既定の「底値メモ／AutoBackup」に保存する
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
        clearSchedule()
        isEnabled = true
        defaults.set(true, forKey: "automaticBackup.enabled")
        destinationVersion = UUID()
    }

    func useDefaultFolder() {
        clearSchedule()
        bookmark = nil
        folderName = nil
        defaults.removeObject(forKey: "automaticBackup.folder")
        defaults.removeObject(forKey: "automaticBackup.folderName")
        destinationVersion = UUID()
    }

    func chooseFolder(_ url: URL) {
        // アプリを開き直した後も、利用者が選んだフォルダに書き込めるようにする
        do {
            guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
            defer { url.stopAccessingSecurityScopedResource() }
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            clearSchedule()
            folderName = url.lastPathComponent
            defaults.set(folderName, forKey: "automaticBackup.folderName")
            defaults.set(data, forKey: "automaticBackup.folder")
            bookmark = data
            destinationVersion = UUID()
        } catch {
            failed = true
            iCloudUnavailable = false
        }
    }

    func stop() {
        // 選んだ保存先は残し、次にオンにしたときも同じ場所に保存する
        clearSchedule()
        isEnabled = false
        defaults.set(false, forKey: "automaticBackup.enabled")
    }

    private func clearSchedule() {
        // 停止や保存先の変更で、すでに書き出したファイルは削除しない
        lastCheckedAt = nil
        lastSavedAt = nil
        lastDigest = nil
        failed = false
        iCloudUnavailable = false
        for key in ["automaticBackup.lastChecked", "automaticBackup.lastSaved", "automaticBackup.digest"] {
            defaults.removeObject(forKey: key)
        }
    }

    func runWhileActive(in context: ModelContext, plans: RecordPlanStore) async {
        // 画面の初期表示を優先し、長時間開いたままでも保存の機会を作る
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled, plans.plan == .plus, isEnabled {
            await saveIfDue(in: context)
            try? await Task.sleep(for: .seconds(60 * 60))
        }
    }

    private func saveIfDue(in context: ModelContext) async {
        guard isEnabled, !context.hasChanges, !isSaving else { return }
        let bookmark = self.bookmark
        let version = destinationVersion
        let now = Date.now
        if let lastCheckedAt, now < lastCheckedAt.addingTimeInterval(Self.interval), lastCheckedAt <= now { return }

        isSaving = true
        defer { isSaving = false }
        do {
            let backup = try SokoneBackup.snapshot(in: context)
            // 初期状態の空データで、機種変更前のバックアップを置き換えない
            guard !backup.products.isEmpty || !backup.stores.isEmpty || !backup.tags.isEmpty || !backup.records.isEmpty else { return }
            let owner = sourceID
            let previousDigest = lastDigest
            let count = Self.generationCount
            let outcome = try await Task.detached(priority: .utility) {
                try AutomaticBackupFiles.save(backup, to: bookmark, owner: owner,
                                              previousDigest: previousDigest, keeping: count)
            }.value
            guard isEnabled, destinationVersion == version else { return }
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
            guard isEnabled, destinationVersion == version else { return }
            failed = true
            iCloudUnavailable = error is AutomaticBackupFiles.ICloudUnavailable
        }
    }
}

// ファイルの処理はメインスレッドを離れ、保存先へのアクセスとファイル協調をまとめて行う
enum AutomaticBackupFiles {
    // 既定の保存先は、iCloud Driveに「底値メモ」と表示されるアプリのフォルダの中に作る
    static let defaultDirectoryName = "AutoBackup"
    // 利用者が選んだフォルダでは、ほかのファイルと混ざらない名前を使う
    static let customDirectoryName = "Sokone_Automatic_Backups"

    struct ICloudUnavailable: Error {}

    struct Outcome: Sendable {
        // 新しい世代を書き出した場合だけ、その内容のダイジェスト
        let digest: Data?
        // 参照が古くなっていた場合に作り直したブックマーク
        let refreshedBookmark: Data?
    }

    static func save(_ backup: SokoneBackup, to bookmark: Data?, owner: UUID,
                     previousDigest: Data?, keeping count: Int) throws -> Outcome {
        guard let bookmark else {
            // コンテナの準備には時間がかかることがあるため、保存処理と同じくメインスレッドの外で呼ぶ
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
                throw ICloudUnavailable()
            }
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            let digest = try save(backup, in: documents, directoryName: defaultDirectoryName, owner: owner,
                                  previousDigest: previousDigest, keeping: count)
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

    static func save(_ backup: SokoneBackup, in folder: URL, directoryName: String = customDirectoryName, owner: UUID,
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

    private static func backupName(date: Date, owner: UUID) -> String {
        // 端末の言語や時差設定が変わっても、ファイル名の順で保存日時を比較する
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmssSSS'Z'"
        return "Sokone_Auto_\(formatter.string(from: date))_\(owner.uuidString)_\(UUID().uuidString).json"
    }

    private static let itemKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey
    ]

    private static func backups(in folder: URL, owner: UUID, manager: FileManager) throws -> [URL] {
        let keys = itemKeys
        let entries = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return try entries.filter { url in
            // 手動ファイルや別端末のバックアップは整理の対象に含めない
            let name = url.deletingPathExtension().lastPathComponent.split(separator: "_")
            guard url.pathExtension == "json", name.count == 6, name[0] == "Sokone", name[1] == "Auto",
                  let ownerID = UUID(uuidString: String(name[4])), ownerID == owner,
                  UUID(uuidString: String(name[5])) != nil else { return false }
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
