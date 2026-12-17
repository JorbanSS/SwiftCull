import SwiftUI

struct MetadataConflictSheet: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choices: [URL: [MetadataConflictField: MetadataConflictChoice]] = [:]
    @ViewState private var saving = false
    @ViewState private var error: String?

    private var conflicts: [MetadataConflict] { library.metadataConflicts }

    private var allChosen: Bool {
        !conflicts.isEmpty && conflicts.allSatisfy { conflict in
            conflict.fields.allSatisfy { choices[conflict.id]?[$0] != nil }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("元数据冲突").font(.title2.bold())
                Text("以下照片的 XMP 侧车与原件内嵌值不一致。请为每个字段选择要保留的值，未选择的字段不会被修改。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Text("共 \(conflicts.count) 张").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("全部保留侧车值") { selectAll(.sidecar) }
                    .disabled(saving || conflicts.isEmpty)
                Button("全部使用原片内嵌值") { selectAll(.embedded) }
                    .disabled(saving || conflicts.isEmpty)
            }
            Divider()
            if conflicts.isEmpty {
                ContentUnavailableView("没有待处理的冲突", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(conflicts) { conflict in
                            conflictCard(conflict)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 12) {
                Text("选择只写入同名 .xmp 侧车，不修改原始照片。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("稍后处理") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "正在应用…" : "应用选择") { apply() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!allChosen || saving)
            }
        }
        .padding(24)
        .frame(width: 680, height: 470, alignment: .topLeading)
        .interactiveDismissDisabled(saving)
    }

    private func conflictCard(_ conflict: MetadataConflict) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(conflict.photo.name).font(.callout.weight(.semibold)).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(conflict.photo.preview.deletingLastPathComponent().lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            ForEach(conflict.fields, id: \.self) { field in
                fieldRow(conflict, field: field)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))
    }

    private func fieldRow(_ conflict: MetadataConflict, field: MetadataConflictField) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(field.title)
                .font(.callout.weight(.medium))
                .frame(width: 64, alignment: .leading)
            Picker(field.title, selection: binding(conflict, field: field)) {
                Text("侧车：\(title(conflict, field: field, choice: .sidecar))")
                    .tag(Optional(MetadataConflictChoice.sidecar))
                Text("原片内嵌：\(title(conflict, field: field, choice: .embedded))")
                    .tag(Optional(MetadataConflictChoice.embedded))
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(saving)
            .accessibilityLabel("\(conflict.photo.name) \(field.title)")
        }
    }

    private func binding(_ conflict: MetadataConflict, field: MetadataConflictField)
        -> Binding<MetadataConflictChoice?> {
        Binding(get: { choices[conflict.id]?[field] }, set: { value in
            if let value {
                choices[conflict.id, default: [:]][field] = value
            } else {
                choices[conflict.id]?[field] = nil
            }
        })
    }

    private func title(_ conflict: MetadataConflict, field: MetadataConflictField,
                       choice: MetadataConflictChoice) -> String {
        switch field {
        case .rating:
            guard let value = conflict.rating else { return "" }
            return MetadataConflictDetector.valueTitle(.rating,
                                                        rating: choice == .sidecar ? value.sidecar : value.embedded)
        case .label:
            guard let value = conflict.label else { return "" }
            return MetadataConflictDetector.valueTitle(.label,
                                                        label: choice == .sidecar ? value.sidecar : value.embedded)
        case .flag:
            guard let value = conflict.flag else { return "" }
            return MetadataConflictDetector.valueTitle(.flag,
                                                        flag: choice == .sidecar ? value.sidecar : value.embedded)
        }
    }

    private func selectAll(_ choice: MetadataConflictChoice) {
        var updated = choices
        for conflict in conflicts {
            for field in conflict.fields {
                updated[conflict.id, default: [:]][field] = choice
            }
        }
        choices = updated
    }

    private func apply() {
        guard allChosen, !saving else { return }
        saving = true
        error = nil
        let snapshot = choices
        Task {
            do {
                try await library.resolveMetadataConflicts(snapshot)
                saving = false
                if library.metadataConflicts.isEmpty { dismiss() }
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}
