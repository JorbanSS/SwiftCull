import Foundation
import ImageIO
import Observation

@MainActor @Observable
final class PeopleLibrary {
    enum State { case idle, downloading, scanning, saving, removing }
    enum Prompt: Identifiable {
        case name(UUID), merge(UUID), blocked, clear
        var id: String { String(describing: self) }
    }

    let model: FaceModel
    private(set) var installed: Bool
    private(set) var albumThresholds: PeopleAlbumThresholds
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var snapshot = PeopleSnapshot()
    private(set) var publishedRevision = 0
    private(set) var state = State.idle
    private(set) var paused = false
    private(set) var error: String?
    var prompt: Prompt?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private let refresh = DebouncedTask()

    init(directory: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        albumThresholds = PeopleAlbumThresholds(defaults: defaults)
        model = FaceModel(root: directory.appending(path: "Models"))
        installed = model.installed
    }

    var visibleSubjects: ArraySlice<PeopleSnapshot.Subject> {
        snapshot.visibleSubjects(minimum: albumThresholds.individual)
    }

    var visibleGroups: ArraySlice<PeopleAlbum> {
        snapshot.visibleGroups(minimum: albumThresholds.group)
    }

    func setAlbumThresholds(individual: Int, group: Int) {
        let updated = PeopleAlbumThresholds(individual: individual, group: group)
        guard updated != albumThresholds else { return }
        albumThresholds = updated
        updated.save(to: defaults)
    }

    func catalogChanged(_ library: Library) {
        guard installed, state != .removing else { return }
        if state == .scanning { stop(library) }
        refresh.schedule(after: .milliseconds(250)) { [weak library, weak self] in
            guard let self, let library, self.state == .idle else { return }
            self.scan(library, cachedOnly: self.paused)
        }
    }

    func cancel(_ library: Library) {
        guard (state == .scanning && !paused) || state == .downloading else { return }
        let scanning = state == .scanning
        stop(library)
        paused = scanning
        if scanning { scan(library, cachedOnly: true) }
    }

    private func stop(_ library: Library) {
        refresh.cancel()
        generation &+= 1
        job?.cancel()
        finish(library)
    }

    private func finish(_ library: Library) {
        job = nil
        state = .idle
        library.activity.finish(.people)
        library.activity.setCancelHandler(.people, nil)
    }

    private func begin(_ state: State, _ library: Library, title: String, total: Int = 0) -> Int {
        stop(library)
        self.state = state
        error = nil
        library.activity.begin(.people, title, total: total)
        if state == .scanning && !paused || state == .downloading {
            library.activity.setCancelHandler(.people, control: state == .scanning ? .pause : .cancel) { [weak library] in
                if let library { library.people.cancel(library) }
            }
        }
        return generation
    }

    func download(_ library: Library) {
        guard state == .idle, !installed else { return }
        let token = begin(.downloading, library, title: "下载人脸识别模型", total: 100)
        library.activity.update(.people, done: 0, progressText: "0% · 约 18 MB")
        job = Task { [model] in
            do {
                try await BackgroundTask.run {
                    try await model.install { fraction in
                        Task { @MainActor in
                            guard library.people.generation == token,
                                  let progress = library.activity.progress(for: .people), progress.total > 0 else { return }
                            if fraction >= 1 {
                                library.activity.begin(.people, "准备人脸识别模型")
                            } else {
                                let percent = Int((fraction * 100).rounded())
                                library.activity.update(.people, done: percent, progressText: "\(percent)% · 约 18 MB")
                            }
                        }
                    }
                }
                guard generation == token else { return }
                installed = true
                finish(library)
                scan(library)
            } catch {
                guard generation == token else { return }
                self.error = error.localizedDescription
                finish(library)
            }
        }
    }

    func clear(_ library: Library) {
        guard installed, state == .idle || state == .scanning else { return }
        let token = begin(.removing, library, title: "清除识别数据")
        job = Task { [model, store = library.editStore] in
            do {
                try await BackgroundTask.run {
                    try PeopleIndex.clear(store: store)
                    if FileManager.default.fileExists(atPath: model.folder.path) {
                        try FileManager.default.removeItem(at: model.folder)
                    }
                }
                guard generation == token else { return }
                installed = false
                paused = false
                publish(PeopleSnapshot(), to: library)
            } catch {
                self.error = error.localizedDescription
                library.issue = error.localizedDescription
            }
            finish(library)
        }
    }

    func edit(_ edit: PeopleEdit, in library: Library) {
        guard installed, state == .idle || state == .scanning else { return }
        let resume = state == .scanning && !paused
        let token = begin(.saving, library, title: "保存相册更改")
        let revision = library.catalogRevision
        job = Task { [photos = library.allPhotos, store = library.editStore] in
            do {
                let updated = try await BackgroundTask.run {
                    var index = try PeopleIndex.load(photos, store: store)
                    try index.apply(edit, in: index.snapshot(photos))
                    try index.save(to: store)
                    return try index.snapshot(photos)
                }
                guard generation == token else { return }
                if revision == library.catalogRevision { publish(updated, to: library) }
            } catch { library.issue = error.localizedDescription }
            finish(library)
            if resume || revision != library.catalogRevision { scan(library, cachedOnly: paused) }
        }
    }

    private func publish(_ updated: PeopleSnapshot, to library: Library) {
        snapshot = updated
        publishedRevision = library.catalogRevision
        guard case .people(let album) = library.currentSource, album != .overview else { return }
        if updated.albums[album] == nil, library.browsing, !library.showsFootprintMap, !library.busy {
            library.browsePeople()
        } else {
            library.syncDynamicScope()
        }
    }

    func scan(_ library: Library, cachedOnly: Bool = false) {
        guard installed, state == .idle, !library.backup.restoring else { return }
        paused = cachedOnly
        let photos = library.allPhotos
        let priority = library.browsing && !library.grid ? library.selected?.id : nil
        let token = begin(.scanning, library, title: cachedOnly ? "读取相册" : "识别人物与宠物", total: photos.count)
        job = Task { [model, store = library.editStore, provider = library.photoLibrary] in
            do {
                let (result, failed) = try await BackgroundTask.run {
                    try await PeopleScanner.run(photos, store: store, model: model, provider: provider,
                                                cachedOnly: cachedOnly, priority: priority) { count, snapshot in
                        guard library.people.generation == token else { return }
                        library.activity.update(.people, done: count)
                        if let snapshot { library.people.publish(snapshot, to: library) }
                    }
                }
                guard generation == token else { return }
                publish(result, to: library)
                if failed > 0 { error = "有 \(failed) 张照片未能识别。请检查照片是否可用后重试。" }
            } catch {
                guard generation == token else { return }
                self.error = error.localizedDescription
            }
            finish(library)
        }
    }
}

private enum PeopleScanner {
    static func run(_ photos: [Photo], store: EditStore, model: FaceModel, provider: any PhotoLibraryProviding,
                    cachedOnly: Bool, priority: URL?, progress: @MainActor @Sendable (Int, PeopleSnapshot?) -> Void) async throws -> (PeopleSnapshot, Int) {
        var index = try PeopleIndex.load(photos, store: store)
        var pending = photos.filter { !index.contains($0) }
        if let priority, let i = pending.firstIndex(where: { $0.id == priority }) { pending.swapAt(i, 0) }
        if cachedOnly || pending.isEmpty { return (try index.snapshot(photos), 0) }
        let completed = photos.count - pending.count
        await progress(completed, try index.snapshot(photos))
        let detector = try PortraitDetector(model: model)
        var failures = 0
        for (offset, photo) in pending.enumerated() {
            try Task.checkCancellation()
            do {
                guard index.canRead(photo) else { throw FileIssue("找不到照片。") }
                let asset = photo.isPhotoLibraryAsset ? await provider.preview(for: photo.id, small: false)?.image : nil
                let portraits = try autoreleasepool {
                    guard let image = asset ?? Portrait.localImage(photo) else { throw FileIssue("无法读取照片。") }
                    return try detector.detect(image)
                }
                try index.add(portraits, for: photo)
            } catch {
                try Task.checkCancellation()
                failures += 1
            }
            let done = offset + 1
            let publish = done == 1 || done == 16 || done.isMultiple(of: 256)
            if publish || done.isMultiple(of: 16) { try index.save(to: store) }
            if publish || done.isMultiple(of: 4) {
                await progress(completed + done, publish ? try index.snapshot(photos) : nil)
            }
        }
        try index.save(to: store)
        return (try index.snapshot(photos), failures)
    }

}

extension Portrait {
    static func localImage(_ photo: Photo, edge: Int = 2048) -> CGImage? {
        guard !photo.isPhotoLibraryAsset,
              let source = CGImageSourceCreateWithURL(photo.preview as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: edge,
                                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
