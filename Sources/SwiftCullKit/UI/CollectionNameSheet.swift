import SwiftUI

struct CollectionNameSheet: View {
    let library: Library
    let prompt: CollectionPrompt
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name: String
    @ViewState private var icon: String
    @ViewState private var showIconPicker = false
    @FocusState private var focused: Bool

    init(library: Library, prompt: CollectionPrompt) {
        self.library = library
        self.prompt = prompt
        _name = State(initialValue: prompt.initialName)
        let initialIcon: String
        switch prompt.kind {
        case .create:
            initialIcon = PhotoCollection.defaultIcon
        case .rename(let id):
            initialIcon = library.collections.first(where: { $0.id == id })?.icon ?? PhotoCollection.defaultIcon
        }
        _icon = State(initialValue: initialIcon)
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title)
                .font(.headline)
            HStack(spacing: 10) {
                Button {
                    showIconPicker = true
                } label: {
                    AppIconView(icon: icon, size: 22)
                        .frame(width: 34, height: 34)
                        .background(Color.accentColor.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("选择收藏夹图标")
                .accessibilityLabel("选择收藏夹图标")
                TextField("名称", text: $name, prompt: Text("收藏夹名称"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(submit)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(prompt.actionTitle, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focused = true }
        .sheet(isPresented: $showIconPicker) {
            AppIconPicker(title: "选择收藏夹图标",
                          subtitle: trimmed.isEmpty ? prompt.title : trimmed,
                          initialIcon: icon,
                          defaultIcon: PhotoCollection.defaultIcon) { value in
                icon = value
                return nil
            }
        }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        library.completeCollectionPrompt(prompt, name: trimmed, icon: icon)
        dismiss()
    }
}
