import Foundation

struct FootprintMapCamera: Equatable, Sendable {
    var center: PhotoCoordinate
    var latitudeDelta: Double
    var longitudeDelta: Double
}

struct FootprintPhoto: Identifiable, Equatable, Sendable {
    let photo: Photo
    let coordinate: PhotoCoordinate
    let taken: String
    let camera: String
    let lens: String
    let focalLength: Double
    let aperture: Double
    let stars: Int

    var id: URL { photo.id }

    var dateText: String {
        let clean = taken.split(separator: ".").first.map(String.init) ?? taken
        let parts = clean.split(separator: " ")
        guard parts.count >= 2 else { return clean.isEmpty ? "—" : clean }
        return parts[0].replacingOccurrences(of: ":", with: "-") + " " + parts[1]
    }

    var opticsText: String {
        var parts: [String] = []
        if focalLength > 0 { parts.append("\(focalLength.formatted(.number.precision(.fractionLength(0...1)))) mm") }
        if aperture > 0 { parts.append("ƒ/\(aperture.formatted(.number.precision(.fractionLength(0...1))))") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

struct FootprintQuery: Equatable, Sendable {
    var folder: URL?
    var minStars = 0
    var startDay: String?
    var endDay: String?
    var camera: String?
    var lens: String?
}

struct FootprintDataset: Equatable, Sendable {
    var entries: [FootprintPhoto] = []
    var totalCount = 0
    var locatedCount: Int { entries.count }
}


struct FootprintPhotoInput: Equatable, Sendable {
    let photo: Photo
    let coordinate: PhotoCoordinate
    let taken: String
    let camera: String
    let lens: String
    let focalLength: Double
    let aperture: Double
    let stars: Int

    func makePhoto() -> FootprintPhoto {
        FootprintPhoto(photo: photo, coordinate: coordinate, taken: taken, camera: camera,
                       lens: lens, focalLength: focalLength, aperture: aperture, stars: stars)
    }
}

enum FootprintDataBuilder {
    @concurrent
    static func incremental(photos: [Photo], captures: [URL: PhotoFilter.Capture], ratings: [URL: Int],
                            pending: [URL: Int], coordinates: [String: PhotoCoordinate],
                            previous: [URL: FootprintPhoto]) async
        -> (dataset: FootprintDataset, cache: [URL: FootprintPhoto], rebuilt: Int) {
        var dataset = FootprintDataset(totalCount: photos.count)
        var cache: [URL: FootprintPhoto] = [:]
        var rebuilt = 0
        guard !coordinates.isEmpty else { return (dataset, cache, 0) }
        let capacity = min(photos.count, coordinates.count)
        dataset.entries.reserveCapacity(capacity)
        cache.reserveCapacity(capacity)
        for photo in photos {
            if Task.isCancelled { break }
            guard let coordinate = coordinates[photo.id.path] else { continue }
            let capture = captures[photo.id]
            let stars = pending[photo.id] ?? ratings[photo.id] ?? 0
            let taken = capture?.taken ?? ""
            let camera = capture?.camera ?? ""
            let lens = capture?.lens ?? ""
            let focal = capture?.focalLength ?? 0
            let aperture = capture?.aperture ?? 0
            let entry: FootprintPhoto
            if let cached = previous[photo.id], cached.photo == photo,
               cached.coordinate == coordinate,
               cached.taken == taken,
               cached.camera == camera,
               cached.lens == lens,
               cached.focalLength == focal,
               cached.aperture == aperture,
               cached.stars == stars {
                entry = cached
            } else {
                entry = FootprintPhoto(photo: photo, coordinate: coordinate, taken: taken, camera: camera,
                                       lens: lens, focalLength: focal, aperture: aperture, stars: stars)
                rebuilt += 1
            }
            cache[photo.id] = entry
            dataset.entries.append(entry)
        }
        return (dataset, cache, rebuilt)
    }

    static func build(photos: [Photo], captures: [URL: PhotoFilter.Capture], ratings: [URL: Int],
                      coordinates: [String: PhotoCoordinate], storage: StorageIndex,
                      query: FootprintQuery) -> FootprintDataset {
        var result = FootprintDataset()
        var entries: [FootprintPhoto] = []
        entries.reserveCapacity(photos.count)
        for photo in photos {
            if let folder = query.folder, !storage.includes(photo, root: folder) { continue }
            let capture = captures[photo.id]
            if let camera = query.camera, capture?.camera != camera { continue }
            if let lens = query.lens, capture?.lens != lens { continue }
            let stars = ratings[photo.id] ?? 0
            if query.minStars > 0, stars < query.minStars { continue }
            if query.startDay != nil || query.endDay != nil {
                guard let day = capture?.day, !day.isEmpty else { continue }
                if let start = query.startDay, day < start { continue }
                if let end = query.endDay, day > end { continue }
            }
            result.totalCount += 1
            guard let coordinate = coordinates[photo.id.path] else { continue }
            entries.append(FootprintPhotoInput(
                photo: photo, coordinate: coordinate,
                taken: capture?.taken ?? "", camera: capture?.camera ?? "",
                lens: capture?.lens ?? "", focalLength: capture?.focalLength ?? 0,
                aperture: capture?.aperture ?? 0, stars: stars).makePhoto())
        }
        result.entries = entries
        return result
    }
}
