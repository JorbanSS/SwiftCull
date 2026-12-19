import SwiftUI

struct AIPreferencesView: View {
    let library: Library
    @ViewState private var confirmDownload = false
    @ViewState private var confirmSemanticRemoval = false
    @ViewState private var confirmFaceRemoval = false
    @ViewState private var removingSemantic = false
    private var people: PeopleLibrary { library.people }

    var body: some View {
        Form {
            Section {
                Toggle("AI 语义搜索", isOn: Binding(
                    get: { library.semantic.enabled },
                    set: { value in
                        if value {
                            if library.semantic.hasInstalledFiles {
                                library.semantic.enable()
                            } else {
                                confirmDownload = true
                            }
                        } else {
                            library.semantic.disable()
                        }
                    }
                ))
                .disabled(semanticBusy)
                semanticDownloadStatus
                    .disabled(removingSemantic)
                if library.semantic.hasInstalledFiles && !semanticBusy {
                    Button("移除模型…", role: .destructive) { confirmSemanticRemoval = true }
                }
            } header: {
                Text("AI 语义搜索")
            } footer: {
                Text("使用 SigLIP 2 Base 多语言模型理解任意中文长句，与场景标签、OCR 文字、文件名、地址和日期匹配叠加使用。模型约 \(library.semantic.downloadSizeText)，仅在本机运行；搜索索引可在「存储」页清理。")
            }
            Section {
                peopleModelStatus
                if people.installed {
                    Button("移除模型并清除识别数据…", role: .destructive) { confirmFaceRemoval = true }
                        .disabled(people.state != .idle && people.state != .scanning)
                }
            } header: {
                Text("人物与宠物识别")
            } footer: {
                Text("SFace 人脸模型约 18 MB，按需下载。猫狗使用系统视觉特征按外观分组。识别在本机完成；已包含 iCloud 照片时，系统可能下载预览图。")
            }
            Section {
                thresholdRow("人物与宠物相册", value: Binding(
                    get: { people.albumThresholds.individual },
                    set: { people.setAlbumThresholds(individual: $0, group: people.albumThresholds.group) }
                ))
                thresholdRow("合照组合", value: Binding(
                    get: { people.albumThresholds.group },
                    set: { people.setAlbumThresholds(individual: people.albumThresholds.individual, group: $0) }
                ))
                if people.albumThresholds != PeopleAlbumThresholds() {
                    Button("恢复默认值（均为 3 张）") {
                        people.setAlbumThresholds(individual: PeopleAlbumThresholds.defaultMinimum,
                                                  group: PeopleAlbumThresholds.defaultMinimum)
                    }
                }
            } header: {
                Text("相册最少照片数")
            } footer: {
                Text("相册在总览中达到对应张数后才显示。调整会立即生效，识别记录、照片头像和全部合照仍可使用。")
            }
        }
        .formStyle(.grouped)
        .alert("下载 AI 语义搜索模型？", isPresented: $confirmDownload) {
            Button("下载（约 \(library.semantic.downloadSizeText)）") { library.semantic.download() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型只需下载一次，保存在本机「应用程序支持」目录，之后完全离线运行。下载不会上传照片、图库记录或搜索内容。")
        }
        .alert("移除 AI 语义搜索模型？", isPresented: $confirmSemanticRemoval) {
            Button("移除", role: .destructive) {
                removingSemantic = true
                Task {
                    await library.semantic.remove()
                    removingSemantic = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机约 \(installedSizeText) 的模型文件并关闭 AI 语义搜索，已生成的搜索索引会保留。之后可以随时重新下载。")
        }
        .sheet(isPresented: $confirmFaceRemoval) {
            PeopleDialog(library: library, prompt: .clear)
        }
    }

    private func thresholdRow(_ title: String, value: Binding<Int>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Text("张").foregroundStyle(.secondary)
                Stepper(title, value: value, in: PeopleAlbumThresholds.range)
                    .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private var peopleModelStatus: some View {
        if let job = library.activity.progress(for: .people) {
            JobStatus(job: job)
            if library.activity.canCancel(.people) {
                Button(people.state == .downloading ? "取消下载" : "停止识别") {
                    people.cancel(library)
                }
            }
        } else if people.installed {
            LabeledContent("模型状态", value: people.paused ? "已下载 · 识别已暂停" : "已下载")
            Button(people.paused ? "继续识别" : "识别新照片") { people.scan(library) }
                .disabled(people.state != .idle)
        } else {
            LabeledContent("模型状态", value: "尚未下载")
            Button("下载并识别（18 MB）") { people.download(library) }
                .disabled(people.state != .idle)
        }
        if let error = people.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
    }

    private var semanticBusy: Bool {
        if removingSemantic { return true }
        switch library.semantic.state {
        case .downloading, .preparing: return true
        default: return false
        }
    }

    private var installedSizeText: String {
        library.semantic.installedBytes.formatted(.byteCount(style: .file))
    }

    @ViewBuilder
    private var semanticDownloadStatus: some View {
        switch library.semantic.state {
        case .notInstalled:
            HStack {
                Text("模型尚未下载").foregroundStyle(.secondary)
                Spacer()
                Button("下载模型…") { confirmDownload = true }
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在下载 SigLIP 2 模型")
                    Spacer()
                    Text("\(Int((fraction * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: min(max(fraction, 0), 1))
                HStack {
                    Text("共约 \(library.semantic.downloadSizeText)")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消下载") { library.semantic.cancelDownload() }
                }
            }
        case .preparing:
            HStack {
                ProgressView().controlSize(.small)
                Text("正在准备模型…").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { library.semantic.cancelDownload() }
            }
        case .installed, .ready:
            HStack {
                Text(library.semantic.state == .ready
                     ? "模型已下载并在本机运行"
                     : "模型已下载")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(installedSizeText)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                HStack {
                    Spacer()
                    if library.semantic.hasInstalledFiles {
                        Button("重试") { library.semantic.enable() }
                    } else {
                        Button("重新下载…") { confirmDownload = true }
                    }
                }
            }
        }
    }

}
