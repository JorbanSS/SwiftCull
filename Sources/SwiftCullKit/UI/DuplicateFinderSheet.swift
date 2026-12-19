import AppKit
import SwiftUI

struct DuplicateFinderSheet: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss

    private var actionsDisabled: Bool {
        library.duplicateScanning || library.duplicateRemoving || library.importing || library.busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("查找重复照片")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("按 SHA-256 比对文件内容，只列出字节完全一致的文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            content
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 720, height: 640, alignment: .topLeading)
        .task {
            if library.duplicateResult == nil && !library.duplicateScanning && !library.duplicateRemoving {
                library.startDuplicateScan()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let job = library.duplicateProgress {
            VStack(alignment: .leading, spacing: 12) {
                JobStatus(job: job)
                Text("先按文件大小筛出候选，再读取内容计算 SHA-256；文件较多时需要一些时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("取消检测", action: library.cancelDuplicateScan)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let result = library.duplicateResult {
            if result.groups.isEmpty {
                emptyView(result)
            } else {
                groupsView(result)
            }
        } else if library.duplicateScanCancelled {
            VStack(spacing: 10) {
                Image(systemName: "xmark.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("已取消检测").font(.headline)
                Text("重新检测会重新读取所有图库文件并计算 SHA-256。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func emptyView(_ result: DuplicateScanResult) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("没有发现重复照片").font(.headline)
            Text(emptyDetail(result))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
    }

    private func emptyDetail(_ result: DuplicateScanResult) -> String {
        if result.hashedFiles == 0 {
            return "已扫描 \(result.scannedFiles) 个文件，没有大小相同的候选文件。"
        }
        return "已扫描 \(result.scannedFiles) 个文件，其中 \(result.hashedFiles) 个大小相同的候选经 SHA-256 校验后均不重复。"
    }

    private func groupsView(_ result: DuplicateScanResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("找到 \(result.groups.count) 组 · \(result.duplicateFileCount) 个多余文件")
                    .font(.headline)
                Spacer()
                Text("可释放 \(result.reclaimableBytes.formatted(.byteCount(style: .file)))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(result.groups) { group in
                        groupCard(group)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func groupCard(_ group: DuplicateFileGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("\(group.files.count) 个相同文件", systemImage: "doc.on.doc")
                    .font(.callout.weight(.medium))
                Text(group.byteCount.formatted(.byteCount(style: .file)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Text("SHA-256 \(group.sha256.prefix(12))…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .help(group.sha256)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ForEach(Array(group.files.enumerated()), id: \.element) { index, url in
                fileRow(url, kept: index == 0)
                if index < group.files.count - 1 {
                    Divider().padding(.leading, 40)
                }
            }
            if group.files.count > 1 {
                Divider()
                HStack {
                    Spacer()
                    Button("其余 \(group.files.count - 1) 个移入回收站", role: .destructive) {
                        library.removeDuplicateFiles(Array(group.files.dropFirst()))
                    }
                    .controlSize(.small)
                    .disabled(actionsDisabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        }
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }

    private func fileRow(_ url: URL, kept: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: kept ? "checkmark.circle.fill" : "doc.on.doc")
                .foregroundStyle(kept ? Color.green : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.callout.weight(kept ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.path)
            }
            Spacer(minLength: 8)
            if kept {
                Text("保留")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "folder")
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("在访达中显示")
            .accessibilityLabel("在访达中显示 \(url.lastPathComponent)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if library.duplicateRemoving {
                ProgressView().controlSize(.small)
                Text("正在移入回收站并重新检测…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let result = library.duplicateResult, !result.groups.isEmpty {
                Text("移入 SwiftCull 回收站后可随时恢复，不直接删除磁盘文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("重新检测", systemImage: "arrow.clockwise") {
                library.startDuplicateScan()
            }
            .disabled(actionsDisabled)
            if let result = library.duplicateResult, !result.groups.isEmpty {
                Button("全部保留一份，其余移入回收站（\(result.duplicateFileCount) 个）", role: .destructive) {
                    library.removeDuplicateFiles(result.groups.flatMap { $0.files.dropFirst() })
                }
                .buttonStyle(.borderedProminent)
                .disabled(actionsDisabled)
            }
            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
}
