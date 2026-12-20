import SwiftUI

struct BrowseHistoryMenu: View {
    let library: Library

    var body: some View {
        let history = library.history
        Menu("历史记录", systemImage: "clock.arrow.circlepath") {
            Button("撤销", systemImage: "arrow.uturn.backward", action: library.undoBrowseAction)
                .disabled(!library.canUndoBrowseAction)
            Button("重做", systemImage: "arrow.uturn.forward", action: library.redoBrowseAction)
                .disabled(!library.canRedoBrowseAction)
            if !history.steps.isEmpty {
                Divider()
                Picker("历史记录", selection: Binding(get: { history.cursor }, set: { target in
                    guard history.steps.last?.id == library.history.steps.last?.id else { return }
                    library.moveHistory(to: target)
                })) {
                    ForEach(history.steps.enumerated().reversed(), id: \.element.id) { index, step in
                        Text("\(index + 1). \(step.action.title) · \(step.photo.name)").tag(index + 1)
                    }
                    Text("初始状态").tag(0)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(!library.historyAvailable)
            }
        }
        .help("历史记录")
        .disabled(history.steps.isEmpty)
    }
}
