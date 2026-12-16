import MapKit
import SwiftUI

struct AddressSheet: View {
    let library: Library
    let targets: [Photo]
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = AddressSearch()
    @ViewState private var selected: PhotoAddress?
    @ViewState private var resolving = false
    @ViewState private var saving = false
    @ViewState private var error: String?

    private var existing: Int {
        targets.count(where: { library.address(for: $0) != nil })
    }

    private var typedText: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var applyTitle: String {
        if targets.count > 1 { return "应用到 \(targets.count) 张照片" }
        return existing > 0 ? "替换地址" : "添加地址"
    }

    private var summary: String {
        if targets.count > 1 {
            let base = "将应用到已选的 \(targets.count) 张照片，并写入同名 .xmp 侧车。"
            return existing > 0 ? base + "其中 \(existing) 张已有地址，应用后会替换。" : base
        }
        return existing > 0 ? "应用后会替换这张照片现有的地址，并写入同名 .xmp 侧车。"
            : "地址会添加到当前照片并写入同名 .xmp 侧车。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(targets.count > 1 ? "为 \(targets.count) 张照片添加地址" : "添加照片地址")
                    .font(.title2.bold())
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }

            TextField("搜索地点或地址", text: $search.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await submitSearch() } }
                .onChange(of: search.query) { _, value in
                    if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        selected = nil
                    }
                }

            if resolving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查找地址…").foregroundStyle(.secondary)
                }
            } else if let selected {
                selectedCard(selected)
            } else {
                if !search.suggestions.isEmpty { suggestions }
                if let error = search.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
                if !typedText.isEmpty {
                    HStack {
                        Spacer()
                        Button("直接保存文字地址") {
                            choose(PhotoAddress(formatted: typedText))
                        }
                        .buttonStyle(.link)
                    }
                }
            }

            if let error { Text(error).font(.callout).foregroundStyle(.red) }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Text("地址会写入同名 .xmp 侧车，不修改原始文件。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "正在写入…" : applyTitle) { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || resolving || targets.isEmpty || saving)
            }
        }
        .padding(24)
        .frame(width: 520)
        .frame(minHeight: 320, alignment: .topLeading)
        .interactiveDismissDisabled(saving)
    }

    private func selectedCard(_ address: PhotoAddress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mappin.circle.fill")
                    .font(.title2).foregroundStyle(.tint).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    if !address.name.isEmpty {
                        Text(address.name).font(.callout.weight(.semibold))
                    }
                    Text(address.formatted)
                        .font(.callout)
                        .foregroundStyle(address.name.isEmpty ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Button("清除", systemImage: "xmark.circle.fill") {
                    selected = nil
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("清除所选地址")
            }
            if address.coordinate != nil {
                Label("已包含地图位置", systemImage: "map")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
    }

    private var suggestions: some View {
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(search.suggestions.enumerated()), id: \.offset) { index, address in
                    Button {
                        choose(address)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(address.name.isEmpty ? address.formatted : address.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            if !address.name.isEmpty {
                                Text(address.formatted)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if index < search.suggestions.count - 1 {
                        Divider().padding(.leading, 12)
                    }
                }
            }
        }
        .frame(maxHeight: 220)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
    }

    private func choose(_ address: PhotoAddress) {
        selected = address
        search.query = ""
    }

    private func submitSearch() async {
        guard !resolving, !typedText.isEmpty else { return }
        if let first = search.suggestions.first {
            choose(first)
            return
        }
        resolving = true
        defer { resolving = false }
        if let address = await search.resolve(query: typedText) {
            choose(address)
        }
    }

    private func apply() {
        guard let selected, !targets.isEmpty, !saving else { return }
        saving = true
        error = nil
        Task {
            do {
                try await library.setAddress(selected, for: targets)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}
