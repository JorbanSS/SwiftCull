import SwiftUI

extension AppStoragePart {
    var color: Color {
        switch self {
        case .thumbnails: .blue
        case .previews: .teal
        case .searchIndex: .orange
        case .metadataCache: .green
        case .model: .purple
        case .database: .pink
        case .backups: .indigo
        case .settings: Color(nsColor: .systemBrown)
        case .otherCache: .gray
        }
    }
}

struct StorageOverview: View {
    let library: Library

    @ViewState private var disks: [DiskUsage] = []
    @ViewState private var snapshot: AppStorageSnapshot?
    @ViewState private var searchCount = 0
    @ViewState private var refreshing = false
    @ViewState private var busy = false
    @ViewState private var error: String?
    @ViewState private var appFootprints: [String: Int64] = [:]
    @ViewState private var confirmRemove = false
    @ViewState private var confirmResetLedger = false

    private var actionsDisabled: Bool { busy || refreshing }

    var body: some View {
        Form {
            Section {
                if disks.isEmpty {
                    if refreshing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取磁盘容量…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("没有读取到已挂载的本地磁盘。").foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(disks) { disk in
                        DiskUsageRow(disk: disk,
                                     appBytes: min(disk.usedBytes, appFootprints[disk.id] ?? 0))
                            .padding(.vertical, 3)
                    }
                }
                HStack(spacing: 10) {
                    Button("刷新用量", systemImage: "arrow.clockwise") {
                        Task { await refreshAll() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(refreshing || busy)
                    if refreshing { ProgressView().controlSize(.small) }
                    Spacer()
                }
            } header: {
                Text("磁盘")
            } footer: {
                Text("显示本机已挂载磁盘的总容量、已用和可用空间；可用空间包含系统可清除的缓存。")
            }

            Section {
                if let snapshot {
                    AppStorageCompositionBar(components: snapshot.components)
                        .padding(.vertical, 4)
                    ForEach(snapshot.components) { component in
                        componentRow(component, total: snapshot.totalBytes)
                    }
                    HStack(spacing: 10) {
                        Text("SwiftCull 共占用 \(snapshot.totalBytes.formatted(.byteCount(style: .file)))")
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                        Spacer()
                        Button("打开数据目录", systemImage: "folder") {
                            openDataDirectory()
                        }
                        .controlSize(.small)
                        .help("在访达中打开 Application Support/SwiftCull")
                        Button("清理缩略图与预览") {
                            Task { await clearCaches(Set(DiskCache.Kind.allCases)) }
                        }
                        .controlSize(.small)
                        .disabled(actionsDisabled || (snapshot.bytes(.thumbnails) == 0 && snapshot.bytes(.previews) == 0))
                    }
                    .padding(.top, 2)
                } else if refreshing || snapshot == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在统计 SwiftCull 占用…").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("SwiftCull 占用")
            } footer: {
                Text("只统计 SwiftCull 的缓存、索引、模型和图库数据，不包含导入的照片原片。")
            }

            Section {
                semanticStatus
            } header: {
                Text("AI 语义搜索模型")
            } footer: {
                Text("模型约 \(library.semantic.downloadSizeText)，下载、进度与重试位于「通用」页；已下载的模型可在此移除。")
            }

            Section {
                LabeledContent("累计释放空间") {
                    Text(library.ledger.summary.totalFreedBytes.formatted(.byteCount(style: .file)))
                        .monospacedDigit()
                }
                LabeledContent("废片移入系统回收站") {
                    Text("\(library.ledger.summary.deletedCount) 张 · \(library.ledger.summary.deletedBytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent("导出压缩节省") {
                    Text("\(library.ledger.summary.exportCount) 次 · \(library.ledger.summary.exportSavedBytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent("当前回收站待清理") {
                    Text("\(library.storage.bin.count) 张 · \(library.storage.bin.bytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            } header: {
                Text("已清理空间")
            }

            Section {
                if library.ledger.recentEntries.isEmpty {
                    Text("还没有记录。在回收站将照片移到系统回收站，或导出压缩尺寸后，这里会自动记录。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(library.ledger.recentEntries.prefix(10)) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: entry.kind == .deletion ? "trash.slash" : "arrow.down.right.and.arrow.up.left")
                                .foregroundStyle(entry.kind == .deletion ? .orange : .blue)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.kind == .deletion
                                     ? "移到系统回收站 \(entry.count) 张 · 释放 \(entry.bytes.formatted(.byteCount(style: .file)))"
                                     : "导出 \(entry.count) 张 · 节省 \(entry.bytes.formatted(.byteCount(style: .file)))")
                                    .font(.callout)
                                Text("\(entry.date.formatted(date: .abbreviated, time: .shortened))\(entry.location.isEmpty ? "" : " · \(entry.location)")")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                Button("重置清理记录…", role: .destructive) { confirmResetLedger = true }
            } header: {
                Text("清理记录")
            } footer: {
                Text("会清零已清理空间、废片清理张数和导出压缩节省记录。账本保存在 Application Support/SwiftCull/StatsLedger.json。")
            }

            if let error {
                Section {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .task { await refreshAll() }
        .onChange(of: library.semantic.installedBytes) { _, _ in
            Task { await refreshAll() }
        }
        .alert("移除 AI 语义搜索模型？", isPresented: $confirmRemove) {
            Button("移除", role: .destructive) {
                Task { await library.semantic.remove() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机约 \(installedSizeText) 的模型文件并关闭 AI 语义搜索，已生成的搜索索引会保留。之后可以随时重新下载。")
        }
        .alert("重置清理记录？", isPresented: $confirmResetLedger) {
            Button("重置", role: .destructive) { library.resetStatsLedger() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清零已清理空间、废片清理张数和导出压缩节省记录，无法撤销。已经删除的文件不受影响。")
        }
    }

    private var installedSizeText: String {
        library.semantic.installedBytes.formatted(.byteCount(style: .file))
    }

    @ViewBuilder
    private var semanticStatus: some View {
        switch library.semantic.state {
        case .notInstalled:
            HStack {
                Text("模型尚未下载").foregroundStyle(.secondary)
                Spacer()
                Text("可在「通用」页下载")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .downloading(let fraction):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在下载模型… \(Int((fraction * 100).rounded()))%")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text("进度与取消位于「通用」页")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在准备模型…").foregroundStyle(.secondary)
                Spacer()
                Text("进度与取消位于「通用」页")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .installed, .ready:
            HStack {
                Text("模型")
                Spacer()
                Text(library.semantic.state == .ready
                     ? "已下载并在本机运行 · \(installedSizeText)"
                     : "已下载 · \(installedSizeText)")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button("移除", role: .destructive) { confirmRemove = true }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                HStack {
                    Spacer()
                    if library.semantic.hasInstalledFiles {
                        Button("移除", role: .destructive) { confirmRemove = true }
                    } else {
                        Text("可在「通用」页重新下载模型")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func componentRow(_ component: AppStorageComponent, total: Int64) -> some View {
        let part = component.part
        let share = total > 0 ? Double(component.bytes) / Double(total) : 0
        return HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(part.color)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(part.title)
                Text(componentDetail(part))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(component.bytes.formatted(.byteCount(style: .file)))
                    .monospacedDigit()
                    .foregroundStyle(component.bytes == 0 ? Color.secondary : Color.primary)
                if total > 0, component.bytes > 0 {
                    Text(share, format: .percent.precision(.fractionLength(0)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if part.isClearable {
                Button("清理") {
                    switch part {
                    case .thumbnails:
                        Task { await clearCaches([.thumbnails]) }
                    case .previews:
                        Task { await clearCaches([.previews]) }
                    case .searchIndex:
                        Task { await clearSearch() }
                    default:
                        break
                    }
                }
                .controlSize(.small)
                .disabled(actionsDisabled || component.bytes == 0)
                .help("清理\(part.title)")
                .accessibilityLabel("清理\(part.title)")
            }
        }
        .padding(.vertical, 2)
    }

    private func componentDetail(_ part: AppStoragePart) -> String {
        guard part == .searchIndex, searchCount > 0 else { return part.detail }
        return "\(part.detail) · 已索引 \(searchCount) 个文件"
    }

    private func openDataDirectory() {
        let directory = library.storageLocations.supportDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(directory) {
                error = "无法打开数据存储目录。"
            }
        } catch {
            self.error = "无法打开数据存储目录。\n\(error.localizedDescription)"
        }
    }

    private func refreshAll() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let locations = library.storageLocations
        let result = await BackgroundTask.perform(priority: .utility) {
            let disks = StorageMonitor.disks()
            let snapshot = StorageMonitor.appStorage(locations)
            let usage = SearchIndexStore(root: locations.searchRoot).usage()
            let footprints = StorageMonitor.appFootprint(snapshot: snapshot, locations: locations, disks: disks)
            return (disks, snapshot, usage, footprints)
        }
        guard !Task.isCancelled else { return }
        disks = result.0
        snapshot = result.1
        searchCount = result.2.count
        appFootprints = result.3
    }

    private func clearCaches(_ kinds: Set<DiskCache.Kind>) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await library.cache.clear(kinds)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await refreshAll()
    }

    private func clearSearch() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await library.clearSearchIndex()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await refreshAll()
    }
}

private struct DiskUsageRow: View {
    let disk: DiskUsage
    let appBytes: Int64

    private var appColor: Color { .orange }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: disk.isRoot ? "internaldrive.fill"
                      : (disk.isRemovable ? "sdcard" : "externaldrive"))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(disk.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if disk.isRoot {
                            Text("启动磁盘")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(disk.mountPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(disk.mountPath)
                }
                Spacer(minLength: 8)
                Text("\(disk.usedPercentText) 已用")
                    .font(.callout)
                    .monospacedDigit()
            }
            DiskCapacityBar(disk: disk, appBytes: appBytes, appColor: appColor)
            HStack(spacing: 12) {
                legend(color: .accentColor, text: "已用 \(disk.usedBytes.formatted(.byteCount(style: .file)))")
                if appBytes > 0 {
                    legend(color: appColor, text: "其中 SwiftCull \(appBytes.formatted(.byteCount(style: .file)))")
                }
                legend(color: Color.secondary.opacity(0.25),
                       text: "可用 \(disk.availableBytes.formatted(.byteCount(style: .file)))")
                Spacer(minLength: 4)
                Text("共 \(disk.totalBytes.formatted(.byteCount(style: .file)))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.caption)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var parts = ["\(disk.name)", "已用 \(disk.usedBytes.formatted(.byteCount(style: .file)))"]
        if appBytes > 0 {
            parts.append("其中 SwiftCull 占用 \(appBytes.formatted(.byteCount(style: .file)))")
        }
        parts.append("可用 \(disk.availableBytes.formatted(.byteCount(style: .file)))")
        parts.append("共 \(disk.totalBytes.formatted(.byteCount(style: .file)))")
        return parts.joined(separator: "，")
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

private struct DiskCapacityBar: View {
    let disk: DiskUsage
    let appBytes: Int64
    let appColor: Color

    var body: some View {
        GeometryReader { proxy in
            let usedWidth = proxy.size.width * disk.usedFraction
            let clampedApp = min(max(0, appBytes), disk.usedBytes)
            let appWidth = proxy.size.width * Double(clampedApp) / Double(max(1, disk.totalBytes))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.secondary.opacity(0.18))
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: max(0, usedWidth - appWidth))
                    if appWidth > 0 {
                        Rectangle()
                            .fill(appColor)
                            .frame(width: min(appWidth, usedWidth))
                    }
                }
                .frame(width: usedWidth, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

private struct AppStorageCompositionBar: View {
    let components: [AppStorageComponent]

    private var total: Int64 {
        components.reduce(Int64(0)) { $0 + $1.bytes }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.16))
                if total > 0 {
                    HStack(spacing: 0) {
                        ForEach(components.filter { $0.bytes > 0 }) { component in
                            Rectangle()
                                .fill(component.part.color)
                                .frame(width: proxy.size.width * CGFloat(component.bytes) / CGFloat(total))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SwiftCull 占用组成")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        let parts = components.filter { $0.bytes > 0 }.map {
            "\($0.part.title) \($0.bytes.formatted(.byteCount(style: .file)))"
        }
        return parts.isEmpty ? "暂无占用" : parts.joined(separator: "，")
    }
}
