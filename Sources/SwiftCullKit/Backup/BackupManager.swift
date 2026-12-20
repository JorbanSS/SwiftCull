import AppKit
import Foundation
import Observation

enum FolderBackupStatus: Equatable, Sendable {
    case notBackedUp
    case running(done: Int, total: Int)
    case synced(date: Date, count: Int)
    case outdated(count: Int)
    case needsBackup
    case failed(String)
}

/// Owns backup state for the sidebar and the Backup preferences tab. All file work runs
/// through `BackupEngine` / `DataBackup` off the main actor and reports progress through
/// `BackgroundActivity`.
@Observable @MainActor
final class BackupManager {
    @ObservationIgnored let store: BackupStore
    @ObservationIgnored let directory: URL
    @ObservationIgnored let activity: BackgroundActivity
    @ObservationIgnored let defaults: UserDefaults

    private(set) var destination: URL?
    private(set) var records: [String: FolderBackupRecord] = [:]
    private(set) var statuses: [String: FolderBackupStatus] = [:]
    private(set) var dataSnapshots: [DataBackup.Snapshot] = []
    private(set) var message: String?
    private(set) var restoring = false
    var cancelCandidate: URL?

    @ObservationIgnored private var queue: [URL] = []
    @ObservationIgnored private(set) var runningFolder: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var dataTask: Task<Void, Never>?
    @ObservationIgnored private var recheckTask: Task<Void, Never>?
    @ObservationIgnored private var cancelledForGood: [String: Bool] = [:]

    init(databaseDirectory: URL, activity: BackgroundActivity, defaults: UserDefaults = .standard,
         store: BackupStore? = nil) {
        self.directory = databaseDirectory
        self.activity = activity
        self.defaults = defaults
        self.store = store ?? BackupStore(file: databaseDirectory.appending(path: "Backup.sqlite", directoryHint: .notDirectory))
    }

    var isWorking: Bool { runningFolder != nil || dataTask != nil }

    var autoBackupData: Bool {
        get { defaults.object(forKey: "autoBackupData") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoBackupData") }
    }

    // MARK: - Destination

    func reload() {
        records = (try? store.records()) ?? [:]
        destination = BackupDestination.load(defaults: defaults)
        rebuildStatuses()
        refreshDataSnapshots()
    }

    func setDestination(_ url: URL) {
        let normalized = url.standardizedFileURL
        let previous = destination
        BackupDestination.save(normalized, defaults: defaults)
        destination = normalized
        if previous?.standardizedFileURL.path != normalized.path {
            removeFinderTags()
        }
        rebuildStatuses()
        refreshDataSnapshots()
    }

    func chooseDestination() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择备份位置，建议在 iCloud Drive 中选择一个文件夹"
        panel.directoryURL = destination ?? BackupDestination.iCloudDrive ?? FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        setDestination(url)
        return true
    }

    func clearDestination() {
        BackupDestination.clear(defaults: defaults)
        destination = nil
        removeFinderTags()
        rebuildStatuses()
        dataSnapshots = []
    }

    /// The Finder tag describes a backup in the current destination; drop it when that changes.
    private func removeFinderTags() {
        for record in records.values {
            let folder = URL(filePath: record.folder, directoryHint: .isDirectory)
            BackupFinderTag.unmark(folder)
        }
    }

    // MARK: - Folder backup

    func status(for folder: URL) -> FolderBackupStatus? {
        statuses[folder.standardizedFileURL.path]
    }

    func backedUpDirectory(for folder: URL) -> URL? {
        records[folder.standardizedFileURL.path].map { URL(filePath: $0.photosDirectory, directoryHint: .isDirectory) }
    }

    func hasBackupRecord(for folder: URL) -> Bool {
        guard let record = records[folder.standardizedFileURL.path] else { return false }
        return !record.keptOnly
    }

    /// All folders with a backup record, for the cloud folders list in Settings.
    var cloudFolders: [FolderBackupRecord] {
        records.values.sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
    }

    func backupFolder(_ folder: URL) {
        enqueue([folder])
    }

    func backupAll(_ folders: [URL]) {
        enqueue(folders)
    }

    private func enqueue(_ folders: [URL]) {
        guard destination != nil else {
            message = "请先选择备份位置。"
            return
        }
        for folder in folders {
            let normalized = normalizedFolder(folder)
            guard FileManager.default.fileExists(atPath: normalized.path) else { continue }
            if runningFolder?.path == normalized.path || queue.contains(where: { $0.path == normalized.path }) { continue }
            queue.append(normalized)
        }
        startNext()
    }

    private func normalizedFolder(_ url: URL) -> URL {
        URL(filePath: url.standardizedFileURL.path, directoryHint: .isDirectory)
    }

    private func startNext() {
        guard runningFolder == nil, !queue.isEmpty, let root = destination else { return }
        let folder = queue.removeFirst()
        runningFolder = folder
        statuses[folder.path] = .running(done: 0, total: 0)
        activity.begin(.backup, "备份到 iCloud", detail: folder.lastPathComponent)
        task = Task { [weak self] in
            await self?.perform(folder: folder, root: root)
        }
    }

    private func perform(folder: URL, root: URL) async {
        let store = self.store
        let folderPath = folder.path
        let destination = BackupEngine.folderDirectory(folder: folder, root: root, records: records)
        let destinationPath = destination.path
        let manifest = (try? await BackgroundTask.run(priority: .utility) { try store.manifest(folder: folderPath) }) ?? [:]
        let progress: @MainActor @Sendable (Int, Int) -> Void = { [weak self] done, total in
            guard let self else { return }
            self.statuses[folderPath] = .running(done: done, total: total)
            self.activity.update(.backup, done: done, total: total, title: "备份 \(folder.lastPathComponent)",
                                 progressText: "\(done.formatted()) / \(total.formatted()) 个文件")
        }
        let outcome = await BackgroundTask.perform(priority: .utility) {
            await BackupEngine.run(folder: folder, destination: destination, manifest: manifest, progress: progress)
        }
        if let deleteRemote = cancelledForGood.removeValue(forKey: folderPath) {
            await finishCancelled(folder: folder, deleteRemote: deleteRemote, photosDirectory: destinationPath)
            return
        }
        let success = outcome.failures.isEmpty && !outcome.cancelled
        let error: String?
        if outcome.cancelled {
            error = "已取消"
        } else if outcome.failures.isEmpty {
            error = nil
        } else {
            error = outcome.failures.prefix(3).joined(separator: "\n")
        }
        let date = Date()
        let saved: [String: FolderBackupRecord]? = try? await BackgroundTask.run(priority: .utility) {
            do {
                try store.save(folder: folderPath, destination: root.standardizedFileURL.path, photosDirectory: destinationPath,
                               manifest: outcome.manifest, successDate: success ? date : nil, error: error,
                               keptOnly: false)
                return try store.records()
            } catch {
                return nil
            }
        }
        if let deleteRemote = cancelledForGood.removeValue(forKey: folderPath) {
            await finishCancelled(folder: folder, deleteRemote: deleteRemote, photosDirectory: destinationPath)
            return
        }
        if let saved { records = saved }
        if outcome.cancelled {
            statuses[folderPath] = .failed("已取消")
            message = "已取消备份 \(folder.lastPathComponent)。"
        } else if let error {
            statuses[folderPath] = .failed(error)
            message = "\(folder.lastPathComponent) 有 \(outcome.failures.count) 个文件未能备份。"
        } else {
            _ = await BackgroundTask.perform(priority: .utility) {
                BackupFinderTag.mark(folder)
            }
            BackupFolderIcon.apply(root: root)
            statuses[folderPath] = .synced(date: date, count: outcome.manifest.count)
            message = "已备份 \(folder.lastPathComponent)：新复制 \(outcome.copied) 个，跳过 \(outcome.skipped) 个。"
        }
        runningFolder = nil
        task = nil
        activity.finish(.backup)
        startNext()
    }

    func cancel(folder: URL? = nil) {
        if let folder, runningFolder?.path != folder.path {
            queue.removeAll { $0.path == folder.path }
            if statuses[folder.path] == .running(done: 0, total: 0) {
                rebuildStatuses()
            }
            return
        }
        queue.removeAll()
        task?.cancel()
    }

    func requestCancelBackup(folder: URL) {
        cancelCandidate = normalizedFolder(folder)
    }

    /// Forgets the backup for this folder: stops a running run, removes the record and the
    /// Finder tag. With `deleteRemote` the folder's copies in the backup destination are removed too.
    func cancelBackup(folder: URL, deleteRemote: Bool) {
        cancelCandidate = nil
        let normalized = normalizedFolder(folder)
        let path = normalized.path
        queue.removeAll { $0.path == path }
        if runningFolder?.path == path {
            cancelledForGood[path] = deleteRemote
            task?.cancel()
            return
        }
        guard let existing = records[path] else {
            statuses.removeValue(forKey: path)
            BackupFinderTag.unmark(normalized)
            return
        }
        let photosDirectory = existing.photosDirectory
        BackupFinderTag.unmark(normalized)
        let store = self.store
        if deleteRemote {
            records.removeValue(forKey: path)
            statuses.removeValue(forKey: path)
            Task {
                await BackgroundTask.perform(priority: .utility) {
                    try? store.remove(folder: path)
                    try? FileManager.default.removeItem(atPath: photosDirectory)
                }
            }
            message = "已取消 \(normalized.lastPathComponent) 的备份并删除云端副本。"
        } else {
            records[path]?.keptOnly = true
            statuses.removeValue(forKey: path)
            Task {
                await BackgroundTask.perform(priority: .utility) {
                    try? store.setKeptOnly(folder: path, keptOnly: true)
                }
            }
            message = "已取消 \(normalized.lastPathComponent) 的备份。云端副本已保留，可在设置「备份 → 云端文件夹」中删除。"
        }
    }

    private func finishCancelled(folder: URL, deleteRemote: Bool, photosDirectory: String) async {
        let store = self.store
        let folderPath = folder.path
        await BackgroundTask.perform(priority: .utility) {
            BackupFinderTag.unmark(folder)
            if deleteRemote {
                try? store.remove(folder: folderPath)
                try? FileManager.default.removeItem(atPath: photosDirectory)
            } else if var existing = try? store.records()[folderPath] {
                existing.keptOnly = true
                try? store.save(folder: existing.folder, destination: existing.destination,
                                photosDirectory: existing.photosDirectory, manifest: nil,
                                successDate: nil, error: existing.lastError, keptOnly: true)
            }
        }
        if deleteRemote {
            records.removeValue(forKey: folderPath)
        } else {
            records[folderPath]?.keptOnly = true
        }
        statuses.removeValue(forKey: folderPath)
        message = deleteRemote
            ? "已取消 \(folder.lastPathComponent) 的备份并删除云端副本。"
            : "已取消 \(folder.lastPathComponent) 的备份。云端副本已保留，可在设置「备份 → 云端文件夹」中删除。"
        runningFolder = nil
        task = nil
        activity.finish(.backup)
        startNext()
    }

    /// Compares recorded manifests with the folders again after a catalog scan, off the main actor.
    func recheck(folders: [URL]) {
        guard let root = destination else { return }
        recheckTask?.cancel()
        let snapshot = records
        let store = self.store
        recheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let changes = await BackgroundTask.perform(priority: .utility) {
                var result: [String: Int] = [:]
                for folder in folders {
                    let normalized = URL(filePath: folder.standardizedFileURL.path, directoryHint: .isDirectory)
                    let path = normalized.path
                    guard let record = snapshot[path], record.lastError == nil, record.lastSuccess != nil,
                          record.destination == root.standardizedFileURL.path else { continue }
                    let manifest = (try? store.manifest(folder: path)) ?? [:]
                    let destination = URL(filePath: record.photosDirectory, directoryHint: .isDirectory)
                    result[path] = BackupEngine.pendingChanges(folder: normalized, destination: destination, manifest: manifest)
                }
                return result
            }
            guard !Task.isCancelled, let self else { return }
            for (path, count) in changes {
                guard self.runningFolder == nil || self.runningFolder?.path != path else { continue }
                guard let record = self.records[path], record.lastError == nil, record.lastSuccess != nil else { continue }
                if count > 0 {
                    self.statuses[path] = .outdated(count: count)
                } else {
                    self.statuses[path] = self.status(for: record)
                }
            }
        }
    }

    // MARK: - Application data backup

    func refreshDataSnapshots() {
        guard let root = destination else {
            dataSnapshots = []
            return
        }
        Task { [weak self] in
            let list = await BackgroundTask.perform(priority: .utility) { DataBackup.snapshots(root: root) }
            guard let self else { return }
            self.dataSnapshots = list
        }
    }

    func backupData() {
        guard destination != nil else {
            message = "请先选择备份位置。"
            return
        }
        guard dataTask == nil else { return }
        guard let root = destination else { return }
        let directory = self.directory
        let database = directory.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
        activity.begin(.dataBackup, "备份应用数据")
        dataTask = Task { [weak self] in
            do {
                _ = try await BackgroundTask.run(priority: .utility) {
                    try DataBackup.backup(database: database, directory: directory, root: root)
                }
                let list = await BackgroundTask.perform(priority: .utility) { DataBackup.snapshots(root: root) }
                guard let self else { return }
                BackupFolderIcon.apply(root: root)
                self.dataSnapshots = list
                self.message = "已备份应用数据。"
            } catch {
                guard let self else { return }
                self.message = "无法备份应用数据。\n\(error.localizedDescription)"
            }
            self?.dataTask = nil
            self?.activity.finish(.dataBackup)
        }
    }

    /// Runs the daily application-data backup once per day when a destination is configured.
    func scheduleAutomaticDataBackup() {
        guard autoBackupData, let root = destination, dataTask == nil else { return }
        let directory = self.directory
        let database = directory.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
        dataTask = Task { [weak self] in
            let needed = await BackgroundTask.perform(priority: .utility) {
                !DataBackup.isBackupToday(root: root)
            }
            if needed, !Task.isCancelled {
                self?.activity.begin(.dataBackup, "备份应用数据")
                do {
                    _ = try await BackgroundTask.run(priority: .utility) {
                        try DataBackup.backup(database: database, directory: directory, root: root)
                    }
                    let list = await BackgroundTask.perform(priority: .utility) { DataBackup.snapshots(root: root) }
                    if let self {
                        BackupFolderIcon.apply(root: root)
                        self.dataSnapshots = list
                        self.activity.finish(.dataBackup)
                    }
                } catch {
                    if let self {
                        self.message = "无法备份应用数据。\n\(error.localizedDescription)"
                        self.activity.finish(.dataBackup)
                    }
                }
            }
            self?.dataTask = nil
        }
    }

    func markRestoring() {
        restoring = true
    }

    func shutdown() {
        queue.removeAll()
        task?.cancel()
        task = nil
        recheckTask?.cancel()
        recheckTask = nil
        dataTask?.cancel()
        dataTask = nil
        activity.finish(.backup)
        activity.finish(.dataBackup)
    }

    // MARK: - Status helpers

    private func rebuildStatuses() {
        var result: [String: FolderBackupStatus] = [:]
        for (path, record) in records where !record.keptOnly {
            result[path] = status(for: record)
        }
        if let runningFolder {
            result[runningFolder.path] = statuses[runningFolder.path] ?? .running(done: 0, total: 0)
        }
        statuses = result
    }

    private func status(for record: FolderBackupRecord) -> FolderBackupStatus {
        if let error = record.lastError, !error.isEmpty { return .failed(error) }
        guard let date = record.lastSuccess else { return .notBackedUp }
        if let destination, record.destination != destination.standardizedFileURL.path { return .needsBackup }
        return .synced(date: date, count: record.fileCount)
    }

    func displayStatus(for record: FolderBackupRecord) -> String {
        if record.keptOnly { return "已取消备份，仅保留云端副本" }
        let folder = URL(filePath: record.folder, directoryHint: .isDirectory)
        return statusText(for: folder)
    }

    func statusText(for folder: URL) -> String {
        guard let status = status(for: folder) else { return "未备份" }
        switch status {
        case .notBackedUp: return "未备份"
        case .running(let done, let total):
            return total > 0 ? "正在备份 \(done) / \(total)" : "正在备份…"
        case .synced(let date, let count):
            let stamp = date.formatted(date: .abbreviated, time: .shortened)
            return "已备份 · \(count) 个文件 · \(stamp)"
        case .outdated(let count): return "有 \(count) 个文件待备份"
        case .needsBackup: return "备份位置已变更，需要重新备份"
        case .failed(let message): return "备份失败：\(message)"
        }
    }

    func symbol(for folder: URL) -> String? {
        guard let status = status(for: folder) else { return nil }
        switch status {
        case .notBackedUp: return nil
        case .running: return "icloud.and.arrow.up"
        case .synced: return "checkmark.icloud"
        case .outdated, .needsBackup: return "exclamationmark.icloud"
        case .failed: return "exclamationmark.triangle"
        }
    }
}
