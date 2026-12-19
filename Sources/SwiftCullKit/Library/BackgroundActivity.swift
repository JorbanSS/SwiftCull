import Observation

struct JobProgress: Sendable {
    let title: String
    var done = 0
    var total = 0
    var detail = ""
    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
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
        case quality
    }

    struct Snapshot: Identifiable, Sendable {
        let kind: Kind
        let progress: JobProgress
        var id: Kind { kind }
    }

    private var jobs: [Kind: JobProgress] = [:]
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

    func begin(_ kind: Kind, _ title: String, total: Int = 0, detail: String = "") {
        jobs[kind] = JobProgress(title: title, total: total, detail: detail)
    }

    func update(_ kind: Kind, done: Int, total: Int? = nil, title: String? = nil, detail: String? = nil) {
        guard let current = jobs[kind] else { return }
        jobs[kind] = JobProgress(title: title ?? current.title,
                                 done: done,
                                 total: total ?? current.total,
                                 detail: detail ?? current.detail)
    }

    func finish(_ kind: Kind) {
        jobs[kind] = nil
    }

    func setCancelHandler(_ kind: Kind, _ handler: (@MainActor () -> Void)?) {
        cancelHandlers[kind] = handler
    }

    func canCancel(_ kind: Kind) -> Bool {
        cancelHandlers[kind] != nil
    }

    func cancel(_ kind: Kind) {
        cancelHandlers[kind]?()
    }
}
