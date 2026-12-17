import SwiftUI

/// Reference sheet listing every active keyboard shortcut, grouped by task.
struct ShortcutReferenceSheet: View {
    let creating: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("键盘快捷键")
                .font(.title2.bold())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            Form {
                ForEach(ShortcutCatalog.groups(creating: creating)) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            ShortcutRow(title: item.title, keys: item.keys)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 500, height: 460)
    }
}
