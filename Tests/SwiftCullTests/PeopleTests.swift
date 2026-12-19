import Foundation
import Testing
@testable import SwiftCullKit

private struct PeopleFixture {
    let root: URL
    let photos: [Photo]
    let store: EditStore

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = folder
        store = EditStore(session: folder.appending(path: "Edits.sqlite"))
        photos = try (0..<5).map { number in
            let url = folder.appending(path: "\(number).jpg")
            try Data([UInt8(number)]).write(to: url)
            return Photo(preview: url)
        }
    }

    func load() throws -> PeopleIndex { try PeopleIndex.load(photos, store: store) }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

private func portrait(_ vector: [Float], _ kind: Portrait.Kind = .person) -> Portrait {
    Portrait(kind: kind, rect: CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4), vector: Portrait.normalized(vector))
}

@Test func peopleIndexPreservesCorrectionsAndGroups() throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    let photos = fixture.photos
    var index = try fixture.load()
    let a = portrait([1, 0]), b = portrait([0, 1]), pet = portrait([1, 0], .cat)
    try index.add([a, b], for: photos[0])
    try index.add([b, a], for: photos[1])
    try index.add([pet, a], for: photos[2])
    try index.add([portrait([-1, 0])], for: photos[3])
    try index.add([], for: photos[4])
    try index.save(to: fixture.store)
    var snapshot = try index.snapshot(photos)
    let first = try #require(snapshot.faces[photos[0].id]?.first?.id)
    let second = try #require(snapshot.faces[photos[0].id]?.last?.id)
    let cat = try #require(snapshot.faces[photos[2].id]?.first?.id)
    let split = try #require(snapshot.faces[photos[3].id]?.first?.id)
    #expect(snapshot.visible.count == 4)
    #expect(snapshot.groups.count == 2)
    #expect(snapshot.albums[.together([first, second].sorted())] == Array(photos.prefix(2)))
    #expect(throws: FileIssue.self) { try index.apply(.merge(first, into: cat), in: snapshot) }
    try index.apply(.rename(first, "  小明 "), in: snapshot)
    try index.apply(.merge(split, into: first), in: snapshot)
    try index.apply(.remove(first, photo: photos[0].id), in: snapshot)
    try index.apply(.hide(cat, true), in: snapshot)
    try index.save(to: fixture.store)
    var restored = try fixture.load()
    try restored.add([a, b], for: photos[0])
    snapshot = try restored.snapshot(photos)
    #expect(restored.contains(photos[4]))
    #expect(snapshot.faces[photos[0].id]?.map(\.id) == [second])
    #expect(snapshot.subjects[first]?.title == "小明")
    #expect(snapshot.subjects[split] == nil)
    #expect(snapshot.albums[.individual(first)] == Array(photos[1...3]))
    #expect(snapshot.albums[.together([])] == [photos[1]])
    #expect(snapshot.hidden.map(\.id) == [cat])
    #expect(snapshot.albums[.individual(cat)] == nil)
    try restored.apply(.hide(cat, false), in: snapshot)
    #expect(try restored.snapshot(photos).albums[.together([])] == Array(photos[1...2]))
    #expect(try restored.snapshot([photos[1]]).visible.count == 2)
    try Data([9, 9]).write(to: photos[1].id, options: .atomic)
    #expect(try !fixture.load().contains(photos[1]))
    try fixture.store.write(["rating": "4"], to: photos[0])
    try PeopleIndex.clear(store: fixture.store)
    #expect(try fixture.load().snapshot(photos).visible.isEmpty)
    #expect(try fixture.store.read(photos[0]).values["rating"] == "4")
}

@Test func peopleMatchingRejectsAmbiguityAndKeepsSpeciesSeparate() throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    var index = try fixture.load()
    let photos = fixture.photos
    let face = portrait([1, 0])
    try index.add([face, face, portrait([0, 1]), portrait([], .cat)], for: photos[0])
    try index.add([portrait([1, 1]), portrait([1, 0], .dog), portrait([1, 0], .cat)], for: photos[1])
    try index.add([portrait([1, 0], .dog)], for: photos[2])
    let snapshot = try index.snapshot(photos)
    #expect(snapshot.visible.count == 7)
    #expect(snapshot.faces[photos[0].id]?.count == 4)
    #expect(snapshot.visible.filter { $0.kind == .cat }.count == 2)
    let dog = try #require(snapshot.visible.first { $0.kind == .dog })
    #expect(snapshot.albums[.individual(dog.id)] == Array(photos[1...2]))
}

@Test @MainActor func peopleNavigationAndRemovalUseOnlyTheActiveAlbum() async throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    let model = FaceModel(root: fixture.root.appending(path: "Models"))
    try FileManager.default.createDirectory(at: model.compiled, withIntermediateDirectories: true)
    let library = Library(sessionFile: fixture.store.file, disk: DiskCache(root: fixture.root.appending(path: "cache")))
    var index = try fixture.load()
    for (i, photo) in fixture.photos.enumerated() {
        try index.add(i < 2 ? [portrait([1, 0])] : [], for: photo)
    }
    try index.save(to: fixture.store)
    library.allPhotos = fixture.photos
    library.browsePeople()
    #expect(library.showsPeople && library.selected == nil && !library.canMove)
    library.people.scan(library)
    library.people.scan(library)
    try await waitForPeople(library)
    let subject = try #require(library.people.snapshot.visible.first)
    library.browsePeople(.individual(subject.id))
    #expect(library.grid && library.photos == Array(fixture.photos.prefix(2)))
    library.people.edit(.remove(subject.id, photo: fixture.photos[0].id), in: library)
    try await waitForPeople(library)
    #expect(library.photos == [fixture.photos[1]])
    #expect(library.allPhotos == fixture.photos)
    library.people.edit(.hide(subject.id, true), in: library)
    try await waitForPeople(library)
    #expect(library.showsPeople && library.people.snapshot.hidden.count == 1)
    library.browseFootprintMap()
    #expect(library.showsFootprintMap && !library.showsPeople)
    library.browse(nil)
    #expect(library.photos == fixture.photos && !library.showsFootprintMap)
    library.people.clear(library)
    try await waitForPeople(library)
    #expect(!model.installed && library.people.snapshot.hidden.isEmpty)
}

@MainActor private func waitForPeople(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while library.people.state != .idle {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.people.error == nil)
    #expect(library.activity.progress(for: .people) == nil)
}

@Test @MainActor func peopleCancellationAndTrashRestoreRespectLatestCatalog() async throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    let model = FaceModel(root: fixture.root.appending(path: "Models"))
    try FileManager.default.createDirectory(at: model.compiled, withIntermediateDirectories: true)
    let library = Library(sessionFile: fixture.store.file, disk: DiskCache(root: fixture.root.appending(path: "cache")))
    var index = try fixture.load()
    for photo in fixture.photos {
        library.storage.add(photo, bytes: 1, discarded: false)
        try index.add([portrait([1, 0])], for: photo)
    }
    try index.save(to: fixture.store)
    library.allPhotos = fixture.photos
    library.people.scan(library)
    library.activity.cancel(.people)
    try await waitForPeople(library)
    #expect(library.people.paused)
    let subject = try #require(library.people.snapshot.visible.first)
    let album = PeopleAlbum.individual(subject.id)
    library.people.scan(library)
    library.allPhotos = [fixture.photos[1]]
    try await waitForCatalog(library)
    #expect(library.people.snapshot.albums[album] == [fixture.photos[1]])
    library.allPhotos = fixture.photos
    try await waitForCatalog(library)
    library.browsePeople(album)
    let first = fixture.photos[0]
    library.discard(photo: first)
    try await waitForCatalog(library)
    #expect(!library.photos.contains(first))
    #expect(library.people.snapshot.albums[album]?.count == 4)
    library.browseBin()
    library.restore(first)
    try await waitForCatalog(library)
    #expect(library.allDiscarded.isEmpty)
    #expect(library.people.snapshot.albums[album]?.contains(first) == true)
    #expect(try Data(contentsOf: first.id) == Data([0]))
}

@MainActor private func waitForCatalog(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while library.busy || library.people.publishedRevision != library.catalogRevision {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    try await waitForPeople(library)
}

@Test @MainActor func peopleAlbumThresholdsFilterOnlyOverviewAndPersistSeparately() throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    let suite = "SwiftCull.PeopleThresholds.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let people = PeopleLibrary(directory: fixture.root, defaults: defaults)
    #expect(people.albumThresholds == PeopleAlbumThresholds(individual: 2, group: 2))
    var index = try fixture.load()
    let a = portrait([1, 0]), b = portrait([0, 1]), pet = portrait([1, 0], .cat)
    for photo in fixture.photos.prefix(2) { try index.add([a, b], for: photo) }
    try index.add([a, pet], for: fixture.photos[2])
    try index.add([a], for: fixture.photos[3])
    let snapshot = try index.snapshot(fixture.photos)
    #expect(snapshot.visibleSubjects(minimum: 1).count == 3)
    #expect(snapshot.visibleSubjects(minimum: 2).count == 2)
    #expect(snapshot.visibleSubjects(minimum: 3).count == 1)
    #expect(snapshot.visibleSubjects(minimum: 5).isEmpty)
    #expect(snapshot.visibleGroups(minimum: 1).count == 2)
    #expect(snapshot.visibleGroups(minimum: 2).count == 1)
    #expect(snapshot.visibleGroups(minimum: 3).isEmpty)
    people.setAlbumThresholds(individual: 3, group: 1)
    let reloaded = PeopleLibrary(directory: fixture.root, defaults: defaults)
    #expect(reloaded.albumThresholds == PeopleAlbumThresholds(individual: 3, group: 1))
    #expect(snapshot.visibleSubjects(minimum: reloaded.albumThresholds.individual).count == 1)
    #expect(snapshot.visibleGroups(minimum: reloaded.albumThresholds.group).count == 2)
    #expect(snapshot.albums[.together([])]?.count == 3)
    #expect(snapshot.faces[fixture.photos[2].id]?.count == 2)
    people.setAlbumThresholds(individual: -1, group: 100_000)
    #expect(people.albumThresholds.individual == 1)
    #expect(people.albumThresholds.group == PeopleAlbumThresholds.range.upperBound)
    #expect(people.state == .idle)
}

@Test func peopleModelRejectsCorruptArchive() throws {
    let fixture = try PeopleFixture()
    defer { fixture.clean() }
    let model = FaceModel(root: fixture.root)
    #expect(throws: SemanticModelError.self) { try model.prepare(fixture.photos[0].id, in: fixture.root) }
    #expect(!model.installed)
}
