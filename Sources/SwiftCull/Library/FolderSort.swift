import Foundation

enum FolderSortField: String, CaseIterable, Identifiable, Sendable {
    case name
    case modified

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "名称"
        case .modified: "最后修改时间"
        }
    }
}

struct FolderSortOrder: Equatable, Sendable {
    var field: FolderSortField = .name
    var descending = false

    func sorted(_ urls: [URL], dates: [URL: Date]? = nil) -> [URL] {
        urls.sorted { a, b in
            switch field {
            case .name:
                return byName(a, b)
            case .modified:
                let dateA = dates == nil ? modificationDate(a) : dates?[a]
                let dateB = dates == nil ? modificationDate(b) : dates?[b]
                if let dateA, let dateB, dateA != dateB {
                    return descending ? dateA > dateB : dateA < dateB
                }
                if dateA != nil, dateB == nil { return true }
                if dateA == nil, dateB != nil { return false }
                return byName(a, b)
            }
        }
    }

    private func byName(_ a: URL, _ b: URL) -> Bool {
        let result = a.lastPathComponent.localizedStandardCompare(b.lastPathComponent)
        if result != .orderedSame {
            return descending ? result == .orderedDescending : result == .orderedAscending
        }
        let paths = a.path.localizedStandardCompare(b.path)
        return descending ? paths == .orderedDescending : paths == .orderedAscending
    }

    private func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
