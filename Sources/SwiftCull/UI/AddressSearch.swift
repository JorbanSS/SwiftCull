import Foundation
import MapKit
import Observation

@MainActor @Observable
final class AddressSearch {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            updateQuery()
        }
    }
    private(set) var suggestions: [PhotoAddress] = []
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateQuery() {
        error = nil
        suggestions = []
        task?.cancel()
        let text = trimmedQuery
        guard !text.isEmpty else {
            task = nil
            return
        }
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self else { return }
            let items = await self.search(text)
            guard !Task.isCancelled, self.trimmedQuery == text else { return }
            self.suggestions = Array(items.prefix(6))
        }
    }

    func resolve(query: String) async -> PhotoAddress? {
        error = nil
        task?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let items = await search(text)
        return items.first ?? PhotoAddress(formatted: text)
    }

    private func search(_ text: String) async -> [PhotoAddress] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.address, .pointOfInterest]
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.compactMap { PhotoAddressFactory.mapItem($0) }
        } catch {
            if !Task.isCancelled {
                self.error = "未能搜索地图，可直接保存文字地址。"
            }
            return []
        }
    }
}
