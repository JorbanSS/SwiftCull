import Foundation

/// Converts legacy embedded metadata into standard XMP sidecars, merging only missing fields into existing sidecars.
enum SidecarMigrator {
    typealias Batch = (
        ratings: [URL: Int], captures: [URL: PhotoFilter.Capture], labels: [URL: PhotoColorLabel],
        addresses: [URL: PhotoAddressStore.Metadata], flags: [URL: PhotoFlag], sidecars: Set<URL>,
        embedded: [URL: SidecarMetadata], sidecarMetadata: [URL: SidecarMetadata]
    )

    static func migrate(photos: [Photo], batch: Batch,
                        storedAddresses: [String: PhotoAddress] = [:]) -> [URL: SidecarMetadata] {
        var migrated: [URL: SidecarMetadata] = [:]
        for photo in photos {
            if photo.preview.path.contains("/\(RecycleBin.name)/") { continue }
            let url = photo.preview
            var embedded = batch.embedded[url] ?? SidecarMetadata()
            if let stored = storedAddresses[url.path] ?? storedAddresses[photo.id.path] {
                if embedded.location == nil, !stored.formatted.isEmpty { embedded.location = stored.formatted }
                if embedded.latitude == nil { embedded.latitude = stored.latitude }
                if embedded.longitude == nil { embedded.longitude = stored.longitude }
            }
            let existing = batch.sidecarMetadata[url]
            var additions = SidecarMetadata()
            if let existing {
                if existing.rating == nil, let rating = embedded.rating, (0...5).contains(rating) {
                    additions.rating = rating
                }
                if (existing.label ?? "").isEmpty, let label = embedded.label, !label.isEmpty {
                    additions.label = label
                }
                if existing.location == nil, let location = embedded.location, !location.isEmpty {
                    additions.location = location
                }
                if existing.latitude == nil, let latitude = embedded.latitude {
                    additions.latitude = latitude
                }
                if existing.longitude == nil, let longitude = embedded.longitude {
                    additions.longitude = longitude
                }
                let existingHasFlag = existing.pick != nil || existing.rating == -1
                if !existingHasFlag, let flag = embedded.flag, flag != .unflagged {
                    additions.pick = flag.rawValue
                }
            } else {
                if let rating = embedded.rating, (0...5).contains(rating) { additions.rating = rating }
                if let label = embedded.label, !label.isEmpty { additions.label = label }
                if let location = embedded.location, !location.isEmpty { additions.location = location }
                if let latitude = embedded.latitude, let longitude = embedded.longitude {
                    additions.latitude = latitude
                    additions.longitude = longitude
                }
                if let flag = embedded.flag, flag != .unflagged {
                    additions.pick = flag.rawValue
                }
            }
            let arguments = SidecarStore.arguments(for: additions)
            guard !arguments.isEmpty else { continue }
            do {
                try SidecarStore.write(to: photo, seedArguments: [], arguments: arguments) { written in
                    if let rating = additions.rating, written.rating != rating {
                        throw FileIssue("\(photo.name) 旧星级迁移未通过校验。")
                    }
                    if let label = additions.label, written.label != label {
                        throw FileIssue("\(photo.name) 旧颜色标签迁移未通过校验。")
                    }
                    if let pick = additions.pick, written.flag?.rawValue != pick {
                        throw FileIssue("\(photo.name) 旧旗标迁移未通过校验。")
                    }
                    if let location = additions.location, written.location != location {
                        throw FileIssue("\(photo.name) 旧地址迁移未通过校验。")
                    }
                    if let latitude = additions.latitude {
                        guard let writtenLatitude = written.latitude,
                              abs(writtenLatitude - latitude) <= 0.00001 else {
                            throw FileIssue("\(photo.name) 旧 GPS 纬度迁移未通过校验。")
                        }
                    }
                    if let longitude = additions.longitude {
                        guard let writtenLongitude = written.longitude,
                              abs(writtenLongitude - longitude) <= 0.00001 else {
                            throw FileIssue("\(photo.name) 旧 GPS 经度迁移未通过校验。")
                        }
                    }
                }
                migrated[url] = try SidecarStore.read(at: SidecarStore.url(for: photo))
            } catch {
                // Keep scanning other files; failed migration leaves the original file readable as legacy metadata.
                continue
            }
        }
        return migrated
    }
}
