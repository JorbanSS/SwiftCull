import AppKit
import Foundation

extension Library {
    /// Starts a backup after ensuring a destination has been chosen.
    func requestBackup(_ folder: URL) {
        if backup.destination == nil, !backup.chooseDestination() { return }
        backup.backupFolder(folder)
    }

    /// Flushes pending saves, closes the workspace connection, keeps a local safety copy,
    /// then replaces the durable data with the snapshot. The app must quit afterwards.
    func restoreDataBackup(from snapshot: URL) throws {
        guard !backup.isWorking else { throw FileIssue("正在备份，请等待完成或取消后再恢复。") }
        guard !importing, !exporting else { throw FileIssue("请等待当前扫描或导出完成后再恢复。") }
        guard people.state == .idle else { throw FileIssue("请先停止人物与宠物识别，再恢复备份。") }
        save()
        metadataStore.enqueue(metadataRecords.takeChanges())
        metadataStore.flush()
        workspaceQueue.sync {}
        workspaceDatabase.close()
        let directory = sessionFile.deletingLastPathComponent()
        let backups = WorkspaceBackup.directory(for: sessionFile)
        let fm = FileManager.default
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        if fm.fileExists(atPath: sessionFile.path) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let safety = backups.appending(path: "Edits-pre-restore-\(formatter.string(from: .now)).sqlite",
                                           directoryHint: .notDirectory)
            try WorkspaceBackup.copy(from: sessionFile, to: safety)
        }
        try DataBackup.restore(snapshot: snapshot, directory: directory, database: sessionFile)
        backup.markRestoring()
    }
}
