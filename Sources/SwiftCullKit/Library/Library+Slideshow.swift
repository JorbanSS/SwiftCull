import Foundation

struct SlideshowRequest: Identifiable {
    let id = UUID()
    let photos: [Photo]
    let scopeTitle: String
    let currentID: URL?
    let currentName: String?
    /// False for multi-selection: those always play from the beginning.
    let allowsCurrentStart: Bool
}

extension Library {
    /// Multi-selection restricts the slideshow to the marked photos; otherwise it covers the whole current scope.
    var slideshowSelection: [Photo] {
        guard selecting, !marked.isEmpty else { return [] }
        let results = currentResults
        return results.filter { marked.contains($0.id) }
    }

    var slideshowScope: [Photo] {
        let selected = slideshowSelection
        return selected.isEmpty ? currentResults : selected
    }

    var slideshowUnavailableReason: String? {
        if inBin { return "回收站中的照片不能播放幻灯片。" }
        if !browsing || mode == .export { return "返回预览后再播放幻灯片。" }
        if showsFootprintMap { return "足迹地图中不能播放幻灯片。" }
        if comparing { return "退出多图对比后再播放幻灯片。" }
        if busy || exporting || importing { return "当前有任务正在进行，完成后再播放幻灯片。" }
        if currentResults.isEmpty { return "当前范围内没有照片。" }
        return nil
    }

    var canStartSlideshow: Bool {
        slideshow == nil && slideshowPrompt == nil && slideshowUnavailableReason == nil
    }

    var slideshowActive: Bool { slideshow != nil }

    /// Opens the start sheet: choose 从头/从当前照片 and 顺序/随机.
    func requestSlideshow() {
        guard slideshow == nil, slideshowPrompt == nil, slideshowUnavailableReason == nil else { return }
        let selection = slideshowSelection
        let photos = selection.isEmpty ? currentResults : selection
        guard !photos.isEmpty else { return }
        let usesSelection = !selection.isEmpty
        let scopeTitle: String
        if usesSelection {
            scopeTitle = "从头播放所选的 \(photos.count) 张照片"
        } else if filter.active || searchActive {
            scopeTitle = "播放当前筛选结果中的 \(photos.count) 张照片"
        } else {
            scopeTitle = "播放「\(title)」的全部 \(photos.count) 张照片"
        }
        let currentPhoto = usesSelection ? nil : selected.flatMap { photo in
            photos.contains { $0.id == photo.id } ? photo : nil
        }
        slideshowPrompt = SlideshowRequest(
            photos: photos,
            scopeTitle: scopeTitle,
            currentID: currentPhoto?.id,
            currentName: currentPhoto?.name,
            allowsCurrentStart: currentPhoto != nil
        )
    }

    func startSlideshow(from request: SlideshowRequest, fromCurrent: Bool,
                        shuffled: Bool, interval: Double) {
        guard slideshow == nil, !request.photos.isEmpty else { return }
        slideshowPrompt = nil
        let defaults = UserDefaults.standard
        let normalized = max(0.02, interval)
        defaults.set(shuffled, forKey: SlideshowPreferences.shuffleKey)
        defaults.set(normalized, forKey: SlideshowPreferences.intervalKey)
        let startID = fromCurrent && request.allowsCurrentStart ? request.currentID : nil
        let session = SlideshowSession(photos: request.photos, shuffled: shuffled,
                                       interval: normalized, startingAt: startID)
        slideshow = session
        session.play()
    }

    func endSlideshow() {
        guard let slideshow else { return }
        slideshow.stop()
        self.slideshow = nil
    }
}
