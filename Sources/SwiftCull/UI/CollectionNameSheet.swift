import SwiftUI

struct CollectionNameSheet: View {
    let library: Library
    let prompt: CollectionPrompt
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name: String
    @FocusState private var focused: Bool

    init(library: Library, prompt: CollectionPrompt) {
        self.library = library
        self.prompt = prompt
        _name = State(initialValue: prompt.initialName)
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.headline)
            TextField("名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(submit)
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
        .frame(width: 340)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        library.completeCollectionPrompt(prompt, name: trimmed)
        dismiss()
    }
}
