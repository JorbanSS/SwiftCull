import SwiftUI

struct DateTimeSheet: View {
    let library: Library
    let targets: [Photo]
    @Environment(\.dismiss) private var dismiss
    @ViewState private var date = Date()
    @ViewState private var timeZone = TimeZone.current
    @ViewState private var loaded = false
    @ViewState private var saving = false
    @ViewState private var error: String?

    private var applyTitle: String {
        targets.count > 1 ? "应用到 \(targets.count) 张照片" : "保存修改"
    }

    private var summary: String {
        if targets.count > 1 {
            return "将把已选的 \(targets.count) 张照片统一设为同一日期、时间与时区。只保存在图库中，不修改原始文件。"
        }
        return "修改只保存在图库中，不修改原始文件或 EXIF。"
    }

    private var hasOverride: Bool {
        targets.contains { library.dateTime(for: $0) != nil }
    }

    private var zones: [TimeZone] {
        PhotoDateTime.zones(including: timeZone)
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = timeZone
        return value
    }

    /// Keep the displayed wall-clock time when changing the selected timezone.
    private var timeZoneBinding: Binding<TimeZone> {
        Binding {
            timeZone
        } set: { newZone in
            guard newZone != timeZone else { return }
            var oldCalendar = Calendar(identifier: .gregorian)
            oldCalendar.timeZone = timeZone
            let parts = oldCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            var newCalendar = Calendar(identifier: .gregorian)
            newCalendar.timeZone = newZone
            if let adjusted = newCalendar.date(from: parts) { date = adjusted }
            timeZone = newZone
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(targets.count > 1 ? "修改 \(targets.count) 张照片的日期与时间" : "修改拍摄日期与时间")
                    .font(.title2.bold())
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }

            Form {
                DatePicker("日期与时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.field)
                    .environment(\.timeZone, timeZone)
                    .environment(\.calendar, calendar)
                Picker("时区", selection: timeZoneBinding) {
                    ForEach(zones, id: \.identifier) { zone in
                        Text(PhotoDateTime.zoneLabel(zone, at: date)).tag(zone)
                    }
                }
                .pickerStyle(.menu)
            }
            .formStyle(.grouped)
            .frame(height: 132)

            VStack(alignment: .leading, spacing: 4) {
                Text("将设置为")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(PhotoDateTime.display(date: date, timeZone: timeZone))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                if hasOverride {
                    Button("恢复原始时间") { restore() }
                        .disabled(saving || targets.isEmpty)
                }
                Spacer(minLength: 8)
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button(saving ? "正在保存…" : applyTitle) { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || targets.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .frame(minHeight: 340, alignment: .topLeading)
        .interactiveDismissDisabled(saving)
        .task {
            guard !loaded else { return }
            loaded = true
            guard let first = targets.first else { return }
            if let iso = library.dateTime(for: first), let parsed = PhotoDateTime.parse(iso) {
                date = parsed.date
                timeZone = parsed.timeZone
            } else if let existing = PhotoDateTime.date(from: library.captures[first.id], timeZone: .current) {
                date = existing
                timeZone = .current
            }
        }
    }

    private func apply() {
        guard !saving, !targets.isEmpty else { return }
        saving = true
        error = nil
        let chosenDate = date
        let chosenZone = timeZone
        Task {
            do {
                try await library.setDateTime(chosenDate, timeZone: chosenZone, for: targets)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }

    private func restore() {
        guard !saving, !targets.isEmpty else { return }
        saving = true
        error = nil
        Task {
            do {
                try await library.setDateTime(nil, timeZone: timeZone, for: targets)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}
