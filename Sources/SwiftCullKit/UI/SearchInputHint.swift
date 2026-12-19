import Foundation

/// Shows the search syntax hint once per app launch, on the first input activation.
@MainActor
final class SearchInputHint {
    static let shared = SearchInputHint()

    private var shownThisLaunch = false

    /// Returns true only for the first activation in this process.
    func showOnFirstInput() -> Bool {
        guard !shownThisLaunch else { return false }
        shownThisLaunch = true
        return true
    }
}
