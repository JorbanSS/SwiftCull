import Foundation
import Observation

struct JobProgress: Sendable {
    let title: String
    var done = 0
    var total = 0
    var detail = ""
    var progressText: String? = nil
    var fraction: Double? { total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil }

    func displayProgress(unit: String = "") -> String {
        if let progressText { return progressText }
        if total > 0 { return "\(done.formatted()) / \(total.formatted())\(unit)" }
        return detail.isEmpty ? "进行中" : detail
    }
}

/// Unified registry of long-running background tasks shown by the toolbar progress indicator.
/// Any module can report progress through `begin`/`update`/`finish` or the subscript.
@Observable @MainActor
final class BackgroundActivity {
    enum Kind: String, CaseIterable, Sendable {
        case analytics
        case card
        case scan
        case metadata
        case gps
        case cache
        case search
        case duplicates
        case bursts
        case people
        case backup
        case dataBackup
        case shutter
        case creationExport
        case quality
        case semanticModel

        var countUnit: String {
            switch self {
            case .card, .metadata, .cache, .search, .bursts, .people, .quality: " 张"
            case .duplicates, .backup: " 个文件"
            case .analytics: " 步"
            case .shutter: " 台"
            default: ""
            }
        }
    }

    enum Control: String, CaseIterable {
        case cancel, pause

        var title: String { self == .pause ? "暂停" : "取消" }
        var symbol: String { self == .pause ? "pause.fill" : "stop.fill" }
    }

    struct Snapshot: Identifiable, Sendable {
        let kind: Kind
        let progress: JobProgress
        var id: Kind { kind }
    }

    private var jobs: [Kind: JobProgress] = [:]
    private var controls: [Kind: Control] = [:]
    @ObservationIgnored private var cancelHandlers: [Kind: @MainActor () -> Void] = [:]

    /// The highest-priority in-progress task, matching the toolbar indicator order.
    var current: JobProgress? {
        for kind in Kind.allCases {
            if let progress = jobs[kind] { return progress }
        }
        return nil
    }

    var snapshots: [Snapshot] {
        Kind.allCases.compactMap { kind in
            jobs[kind].map { Snapshot(kind: kind, progress: $0) }
        }
    }

    subscript(kind: Kind) -> JobProgress? {
        get { jobs[kind] }
        set { jobs[kind] = newValue }
    }

    func progress(for kind: Kind) -> JobProgress? {
        jobs[kind]
    }

    func begin(_ kind: Kind, _ title: String, total: Int = 0, detail: String = "", progressText: String? = nil) {
        jobs[kind] = JobProgress(title: title, total: total, detail: detail, progressText: progressText)
    }

    func update(_ kind: Kind, done: Int, total: Int? = nil, title: String? = nil, detail: String? = nil,
                progressText: String? = nil) {
        guard let current = jobs[kind] else { return }
        jobs[kind] = JobProgress(title: title ?? current.title,
                                 done: done,
                                 total: total ?? current.total,
                                 detail: detail ?? current.detail,
                                 progressText: progressText ?? current.progressText)
    }

    func finish(_ kind: Kind) {
        jobs[kind] = nil
    }

    func setCancelHandler(_ kind: Kind, control: Control = .cancel, _ handler: (@MainActor () -> Void)?) {
        controls[kind] = handler == nil ? nil : control
        cancelHandlers[kind] = handler
    }

    func control(for kind: Kind) -> Control? {
        jobs[kind] == nil ? nil : controls[kind]
    }

    func canCancel(_ kind: Kind) -> Bool {
        control(for: kind) != nil
    }

    func cancel(_ kind: Kind) {
        guard canCancel(kind) else { return }
        cancelHandlers[kind]?()
    }

    func count(for control: Control) -> Int {
        snapshots.filter { self.control(for: $0.kind) == control }.count
    }

    func cancelAll(_ control: Control) {
        let kinds = snapshots.map(\.kind).filter { self.control(for: $0) == control }
        for kind in kinds where self.control(for: kind) == control {
            cancel(kind)
        }
    }
}
