import SwiftUI

struct AIPreferencesView: View {
    let library: Library
    @ViewState private var confirmDownload = false
    @ViewState private var confirmSemanticRemoval = false
    @ViewState private var confirmFaceRemoval = false
    private var people: PeopleLibrary { library.people }
    private var semantic: SemanticSearchManager { library.semantic }

    private var semanticInstalled: Bool {
        semantic.installedBytes > 0 || semantic.state == .installed || semantic.state == .ready
    }

    private var semanticBusy: Bool {
        library.activity.progress(for: .semanticModel) != nil
    }

    var body: some View {
        Form {
            Section {
                ModelInfoRow(name: "SigLIP 2 Base", size: semanticInstalled ? installedSizeText : "约 \(semantic.downloadSizeText)")
                if let job = library.activity.progress(for: .semanticModel) {
                    ActivityJobRow(activity: library.activity, kind: .semanticModel, job: job)
                } else {
                    ModelStatusRow(status: semanticInstalled ? "已下载" : "尚未下载") {
                        if semanticInstalled {
                            Button("移除模型…", role: .destructive) { confirmSemanticRemoval = true }
                        } else {
                            Button("下载模型…") { confirmDownload = true }
                        }
                    }
                }
                if semanticInstalled {
                    Toggle("启用语义搜索", isOn: Binding(
                        get: { semantic.enabled },
                        set: { if $0 { semantic.enable() } else { semantic.disable() } }
                    ))
                    .disabled(semanticBusy)
                }
                if case .failed(let message) = semantic.state {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("AI 语义搜索")
            } footer: {
                Text("理解自然语言搜索，与场景标签、OCR 文字、文件名、地址和日期匹配叠加使用。模型在本机运行，搜索索引可在「存储」页清理。")
            }
            Section {
                ModelInfoRow(name: "SFace", size: "约 18 MB")
                if let job = library.activity.progress(for: .people) {
                    ActivityJobRow(activity: library.activity, kind: .people, job: job)
                } else {
                    ModelStatusRow(status: people.installed ? "已下载" : "尚未下载") {
                        if people.installed {
                            Button("移除模型…", role: .destructive) { confirmFaceRemoval = true }
                        } else {
                            Button("下载模型") { people.download(library) }
                                .disabled(people.state != .idle)
                        }
                    }
                }
                if people.installed {
                    LabeledContent("人物与宠物识别") {
                        Button(people.paused ? "继续识别" : "识别新照片") { people.scan(library) }
                            .disabled(people.state != .idle)
                    }
                }
                if let error = people.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("人物与宠物识别")
            } footer: {
                Text("自动识别人脸，猫狗使用系统视觉特征按外观分组。识别在本机完成，已包含 iCloud 照片时，系统可能下载预览图。")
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
            Button("下载（约 \(semantic.downloadSizeText)）") { semantic.download() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型只需下载一次，保存在本机「应用程序支持」目录，之后完全离线运行。下载不会上传照片、图库记录或搜索内容。")
        }
        .alert("移除 AI 语义搜索模型？", isPresented: $confirmSemanticRemoval) {
            Button("移除", role: .destructive) {
                Task { await semantic.remove() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机约 \(installedSizeText) 的模型文件并关闭 AI 语义搜索，已生成的搜索索引会保留。之后可以随时重新下载。")
        }
        .sheet(isPresented: $confirmFaceRemoval) {
            PeopleDialog(library: library, prompt: .clear)
        }
    }

    private var installedSizeText: String {
        semantic.installedBytes.formatted(.byteCount(style: .file))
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
}

private struct ModelInfoRow: View {
    let name: String
    let size: String

    var body: some View {
        LabeledContent(name) {
            Text(size).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct ModelStatusRow<Action: View>: View {
    let status: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        LabeledContent {
            action()
        } label: {
            Text(status)
        }
    }
}
