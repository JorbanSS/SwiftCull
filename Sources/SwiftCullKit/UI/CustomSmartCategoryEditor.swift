import SwiftUI

struct CustomSmartCategoryDraft: Identifiable {
    let id = UUID()
    let category: CustomSmartCategory?
}

struct CustomSmartCategoryEditor: View {
    let library: Library
    private let category: CustomSmartCategory?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name: String
    @ViewState private var icon: String
    @ViewState private var includes: [RuleTerm]
    @ViewState private var excludes: [RuleTerm]
    @ViewState private var error: String?
    @ViewState private var showIconPicker = false
    @FocusState private var focused: Field?

    private enum Field: Hashable {
        case name
        case include(UUID)
        case exclude(UUID)
    }

    private struct RuleTerm: Identifiable {
        let id = UUID()
        var text: String
    }

    init(library: Library, draft: CustomSmartCategoryDraft) {
        self.library = library
        self.category = draft.category
        _name = State(initialValue: draft.category?.name ?? "")
        _icon = State(initialValue: draft.category?.icon ?? CustomSmartCategory.defaultIcon)
        let hasRules = !(draft.category?.includes.isEmpty ?? true) || !(draft.category?.excludes.isEmpty ?? true)
        _includes = State(initialValue: hasRules ? (draft.category?.includes ?? []).map { RuleTerm(text: $0) }
                           : [RuleTerm(text: "")])
        _excludes = State(initialValue: (draft.category?.excludes ?? []).map { RuleTerm(text: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(category == nil ? "新增自定义类别" : "编辑自定义类别")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Divider()
            Form {
                Section("名称") {
                    HStack(spacing: 10) {
                        Button {
                            showIconPicker = true
                        } label: {
                            AppIconView(icon: icon, size: 22)
                                .frame(width: 32, height: 32)
                                .background(Color.accentColor.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("选择类别图标")
                        .accessibilityLabel("选择类别图标")
                        TextField("类别名称", text: $name, prompt: Text("类别名称"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.center)
                            .focused($focused, equals: .name)
                    }
                }
                Section {
                    ForEach($includes) { $item in
                        HStack(spacing: 8) {
                            TextField("包含词", text: $item.text, prompt: Text("输入包含词"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .focused($focused, equals: .include(item.id))
                                .onSubmit { addInclude(after: item.id) }
                            Button {
                                let id = item.id
                                includes.removeAll { $0.id == id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("移除包含词")
                            .accessibilityLabel("移除包含词")
                        }
                    }
                    Button {
                        let term = RuleTerm(text: "")
                        includes.append(term)
                        focused = .include(term.id)
                    } label: {
                        Label("添加包含词", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("包含（任一命中）")
                }
                Section {
                    ForEach($excludes) { $item in
                        HStack(spacing: 8) {
                            TextField("排除词", text: $item.text, prompt: Text("输入排除词"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .focused($focused, equals: .exclude(item.id))
                                .onSubmit { addExclude(after: item.id) }
                            Button {
                                let id = item.id
                                excludes.removeAll { $0.id == id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("移除排除词")
                            .accessibilityLabel("移除排除词")
                        }
                    }
                    Button {
                        let term = RuleTerm(text: "")
                        excludes.append(term)
                        focused = .exclude(term.id)
                    } label: {
                        Label("添加排除词", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("排除（优先）")
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 540)
        .sheet(isPresented: $showIconPicker) {
            AppIconPicker(title: "选择类别图标",
                          subtitle: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "自定义类别" : name.trimmingCharacters(in: .whitespacesAndNewlines),
                          initialIcon: icon,
                          defaultIcon: CustomSmartCategory.defaultIcon) { value in
                icon = value
                return nil
            }
        }
    }

    private func addInclude(after id: UUID) {
        let nextID = nextTermID(after: id, in: &includes)
        DispatchQueue.main.async { focused = .include(nextID) }
    }

    private func addExclude(after id: UUID) {
        let nextID = nextTermID(after: id, in: &excludes)
        DispatchQueue.main.async { focused = .exclude(nextID) }
    }

    private func nextTermID(after id: UUID, in terms: inout [RuleTerm]) -> UUID {
        let nextIndex = terms.firstIndex(where: { $0.id == id }).map { $0 + 1 }
        if let nextIndex, nextIndex < terms.count,
           terms[nextIndex].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return terms[nextIndex].id
        }
        let term = RuleTerm(text: "")
        if let nextIndex, nextIndex <= terms.count {
            terms.insert(term, at: nextIndex)
        } else {
            terms.append(term)
        }
        return term.id
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            error = "请输入类别名称。"
            return
        }
        let includeTerms = includes.map(\.text)
        let excludeTerms = excludes.map(\.text)
        guard !CustomSmartCategory.normalized(includeTerms).isEmpty
            || !CustomSmartCategory.normalized(excludeTerms).isEmpty else {
            error = "请至少添加一个包含词或排除词。"
            return
        }
        if let message = library.saveCustomSmartCategory(id: category?.id, name: trimmed,
                                                         includes: includeTerms, excludes: excludeTerms,
                                                         icon: icon) {
            error = message
        } else {
            dismiss()
        }
    }
}
