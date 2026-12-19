import SwiftUI

struct EmptyResults: View {
    let library: Library
    @AppStorage(QualityCheck.enabledKey) private var qualityEnabled = true
    @AppStorage(QualityCheck.selectionKey) private var qualitySelection = QualityCheck.all

    private var loading: Bool {
        library.matching || (library.searchActive && (library.searchIndexing || library.visualSearching || library.semanticQueryEncoding))
    }

    var body: some View {
        VStack(spacing: 10) {
            if library.currentSource == .photoLibrary && !library.searchActive && !library.filter.active {
                photoLibraryEmpty
            } else if library.isQualitySource && !library.searchActive && !library.filter.active {
                qualityEmpty
            } else if loading {
                ProgressView().controlSize(.small)
                Text(library.visualSearchActive ? "正在查找视觉相似照片…" : "正在分析照片…")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(library.visualSearchActive
                     ? "没有找到视觉相似的照片"
                     : (library.searchActive ? "没有找到照片" : "没有符合条件的照片"))
                    .font(.headline)
                if library.searchActive && !library.searchIndexing && !library.visualSearching {
                    if library.visualSearchActive {
                        Text("本机索引中的 SigLIP 2 向量尚未覆盖全部照片时，可等待后台索引完成后再试。")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text(library.semantic.isReady
                             ? "试试「穿红衣服在雨中撑伞的人」或「去年秋天 厦门 海边」这样的描述。"
                             : "试试「去年秋天 厦门 海边」或「五星 日落」这样的描述。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if library.filter.active {
                Button("清除筛选") { library.filter = PhotoFilter() }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var qualityEmpty: some View {
        if !qualityEnabled || qualitySelection == 0 {
            Text("质量检查已关闭").font(.headline)
            Button("开启质量检查") {
                if qualitySelection == 0 { qualitySelection = QualityCheck.all }
                qualityEnabled = true
            }
        } else if case .smartFolder(let id) = library.currentSource, let check = id.qualityCheck,
                  qualitySelection & check.rawValue == 0 {
            Text("(check.title)已关闭").font(.headline)
            Button("开启(check.title)") { qualitySelection |= check.rawValue }
        } else if let progress = library.activity.progress(for: .quality) {
            ProgressView(value: progress.fraction).progressViewStyle(.circular).controlSize(.small)
            Text("正在检查照片质量…").font(.headline)
            Text(progress.detail).font(.callout).foregroundStyle(.secondary)
        } else if library.qualityPaused {
            Text("质量检查已暂停").font(.headline)
            Button("继续检查") { library.resumeQualityScan() }
        } else {
            Text("暂未发现疑似问题").font(.headline)
            if library.includeICloudPhotos {
                Text("iCloud 照片在浏览时检查。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var photoLibraryEmpty: some View {
        if !library.includeICloudPhotos {
            Text("未开启 iCloud 照片").font(.headline)
            Text("开启「包含 iCloud 照片」后，系统照片图库会并入全部照片，并可在这里浏览。")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("包含 iCloud 照片") { library.includeICloudPhotos = true }
        } else {
            switch library.photoLibraryStatus {
            case .loading, .off:
                ProgressView().controlSize(.small)
                Text("正在读取照片图库…").font(.callout).foregroundStyle(.secondary)
            case .denied, .restricted:
                Text(library.photoLibraryStatus.title).font(.headline)
                Text("请在系统设置中允许 SwiftCull 访问照片，然后重新读取照片图库。")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("打开系统设置") { library.openPhotoLibrarySettings() }
                    Button("重新读取") { library.loadPhotoLibrary() }
                }
            case .failed(let message):
                Text("无法读取照片图库").font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
                Button("重新读取") { library.loadPhotoLibrary() }
            case .ready:
                Text("照片图库中没有照片").font(.headline)
                Text("在系统「照片」应用中添加照片后会显示在这里。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
