import SwiftUI

struct CardHistoryView: View {
    let records: [CardRecord]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("拷卡记录", systemImage: "clock.arrow.circlepath").font(.title3.bold())
                Spacer()
                Button("关闭", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Divider()
            if records.isEmpty {
                ContentUnavailableView("暂无拷卡记录", systemImage: "clock.arrow.circlepath",
                                       description: Text("完成一次拷卡后会在这里记录来源、目标、校验与安全推出结果。"))
            } else {
                List(records) { record in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(record.sourceName).font(.headline).lineLimit(1)
                            if record.isRetry {
                                Text("重试").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(record.date.formatted(date: .numeric, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Text("→ \(record.destination.path)")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(record.destination.path)
                        Text(record.summary).font(.callout)
                        if !record.failureMessages.isEmpty {
                            Text(record.failureMessages.prefix(2).joined(separator: "\n"))
                                .font(.caption).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .padding(18)
        .frame(width: 580, height: 440)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
