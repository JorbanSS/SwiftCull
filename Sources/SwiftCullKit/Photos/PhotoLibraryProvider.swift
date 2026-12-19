import AppKit
import Foundation
import ImageIO
import CoreLocation
import Photos

enum PhotoLibraryAccess: Sendable, Equatable {
    case notDetermined
    case denied
    case restricted
    case limited
    case authorized

    var allowed: Bool { self == .authorized || self == .limited }
}

struct PhotoLibraryAsset: Sendable {
    let photo: Photo
    let identifier: String
    let filename: String
    let creationDate: Date?
    let burstIdentifier: String?
    let pixelWidth: Int
    let pixelHeight: Int
    let estimatedBytes: Int64
    var latitude: Double? = nil
    var longitude: Double? = nil
    var modificationDate: Date? = nil

    var capture: PhotoFilter.Capture {
        guard let creationDate else {
            return PhotoFilter.Capture(camera: "", lens: "", day: "")
        }
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: creationDate)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let taken = String(format: "%04d:%02d:%02d %02d:%02d:%02d",
                           parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                           parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return PhotoFilter.Capture(camera: "", lens: "", day: day, taken: taken)
    }
}

enum PhotoLibraryProviderError: LocalizedError {
    case accessDenied
    case assetUnavailable
    case resourceUnavailable
    case cancelled
    case underlying(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied: "未获得照片图库访问权限。请在系统设置中允许 SwiftCull 访问照片。"
        case .assetUnavailable: "照片已不在系统照片图库中。"
        case .resourceUnavailable: "无法读取这张照片的原件。"
        case .cancelled: "已取消下载。"
        case .underlying(let message): message
        }
    }
}

/// Boundary between SwiftCull and PhotoKit. The protocol keeps PhotoKit out of unit
/// tests and lets the rest of the app stay a value-oriented photo pipeline.
protocol PhotoLibraryProviding: Sendable {
    var libraryID: String { get }
    func authorizationStatus() async -> PhotoLibraryAccess
    func requestAuthorization() async -> PhotoLibraryAccess
    func fetchAssets(reusing cached: [String: PhotoLibraryAsset]) async throws -> [PhotoLibraryAsset]
    func preview(for url: URL, small: Bool) async -> Preview?
    func materialize(_ photo: Photo) async throws -> URL
    func deleteAssets(_ identifiers: [String]) async throws
    func startObserving(_ onChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

/// Read-mostly Photoshop-style adapter: authorization, listing, thumbnails/previews,
/// lazy original materialization and deletion are all performed off the main actor.
final class SystemPhotoLibraryProvider: NSObject, PhotoLibraryProviding, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = SystemPhotoLibraryProvider()

    private let lock = NSLock()
    private var changeHandler: (@Sendable () -> Void)?
    private var observing = false

    var libraryID: String {
        // A single system Photos library per user account on macOS.
        "system"
    }

    func authorizationStatus() async -> PhotoLibraryAccess {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> PhotoLibraryAccess {
        Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func map(_ status: PHAuthorizationStatus) -> PhotoLibraryAccess {
        switch status {
        case .authorized: .authorized
        case .limited: .limited
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    func fetchAssets(reusing cached: [String: PhotoLibraryAsset]) async throws -> [PhotoLibraryAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        let libraryID = self.libraryID
        let mapped: [PhotoLibraryAsset] = await Task.detached(priority: .utility) {
            assets.compactMap { asset in
                let identifier = asset.localIdentifier
                let old = cached[identifier]
                let modificationDate = asset.modificationDate
                let coordinate = asset.location?.coordinate
                let validCoordinate = coordinate.map { CLLocationCoordinate2DIsValid($0) } ?? false
                let latitude = validCoordinate ? coordinate?.latitude : nil
                let longitude = validCoordinate ? coordinate?.longitude : nil
                let reuse = old.map { $0.modificationDate == modificationDate }
                let url: URL
                let filename: String
                if let old, reuse == true {
                    // Unchanged asset: reuse the cached identity and filename without
                    // asking PhotoKit for the resource list again.
                    url = old.photo.preview
                    filename = old.filename
                } else {
                    let resources = PHAssetResource.assetResources(for: asset)
                    guard let resource = Self.primaryResource(resources) else { return nil }
                    filename = resource.filename ?? "untitled.jpg"
                    url = PhotoLibraryPath.url(libraryID: libraryID, assetID: identifier,
                                               filename: filename)
                }
                return PhotoLibraryAsset(photo: Photo(preview: url), identifier: identifier,
                                         filename: filename, creationDate: asset.creationDate,
                                         burstIdentifier: asset.burstIdentifier,
                                         pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight,
                                         estimatedBytes: old?.estimatedBytes ?? 0,
                                         latitude: latitude, longitude: longitude,
                                         modificationDate: modificationDate)
            }
        }.value
        return mapped
    }

    private static func primaryResource(_ resources: [PHAssetResource]) -> PHAssetResource? {
        resources.first { $0.type == .fullSizePhoto }
            ?? resources.first { $0.type == .photo }
            ?? resources.first { $0.type == .alternatePhoto }
    }

    private func asset(for url: URL) -> PHAsset? {
        guard let identifier = PhotoLibraryPath.assetID(from: url) else { return nil }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        return result.firstObject
    }

    func preview(for url: URL, small: Bool) async -> Preview? {
        guard let asset = asset(for: url) else { return nil }
        let network = PhotoLibraryPath.includeICloud
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = network
        options.isSynchronous = false
        let pending = Pending<Preview?>()
        let request = ImageRequest(pending: pending)
        let photoInfo = PhotoInfo(creationDate: asset.creationDate,
                                  pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight,
                                  latitude: asset.location?.coordinate.latitude,
                                  longitude: asset.location?.coordinate.longitude)
        let size = small ? CGSize(width: 240, height: 240) : CGSize(width: 2880, height: 2880)
        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Preview?, Error>) in
                pending.install(continuation)
                let identifier = PHImageManager.default().requestImage(for: asset,
                    targetSize: size, contentMode: .aspectFit, options: options) { image, metadata in
                    if metadata?[PHImageCancelledKey] as? Bool == true || metadata?[PHImageErrorKey] != nil {
                        pending.resolve(.success(nil))
                        return
                    }
                    if let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        // Browsing accepts the fast/low-quality rendition instead of
                        // waiting for (and downloading) the full original.
                        let preview = Preview(image: cgImage,
                                              info: small ? nil : photoInfo,
                                              histogram: small ? nil : Histogram(image: cgImage))
                        pending.resolve(.success(preview))
                        return
                    }
                    if metadata?[PHImageResultIsDegradedKey] as? Bool != true {
                        pending.resolve(.success(nil))
                    }
                }
                request.set(identifier)
            }
        } onCancel: {
            request.cancel()
        }
    }

    func materialize(_ photo: Photo) async throws -> URL {
        let destination = photo.preview
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let asset = asset(for: destination) else { throw PhotoLibraryProviderError.assetUnavailable }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = Self.primaryResource(resources) else {
            throw PhotoLibraryProviderError.resourceUnavailable
        }
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: ".SwiftCull-fetch-\(UUID().uuidString)",
                                            directoryHint: .notDirectory)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = PhotoLibraryPath.includeICloud
        let pending = Pending<Void>()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    pending.install(continuation)
                    PHAssetResourceManager.default().writeData(for: resource, toFile: temporary, options: options) { error in
                        if let error {
                            pending.resolve(.failure(PhotoLibraryProviderError.underlying(error.localizedDescription)))
                        } else {
                            pending.resolve(.success(()))
                        }
                    }
                }
            } onCancel: {
                pending.resolve(.failure(PhotoLibraryProviderError.cancelled))
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: temporary)
                return destination
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if error is CancellationError { throw PhotoLibraryProviderError.cancelled }
            throw error
        }
    }

    func deleteAssets(_ identifiers: [String]) async throws {
        let status = await requestAuthorization()
        guard status.allowed else { throw PhotoLibraryProviderError.accessDenied }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var list: [PHAsset] = []
        assets.enumerateObjects { asset, _, _ in list.append(asset) }
        guard !list.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(list as NSArray)
        }
    }

    func startObserving(_ onChange: @escaping @Sendable () -> Void) {
        lock.lock()
        changeHandler = onChange
        let shouldRegister = !observing
        observing = true
        lock.unlock()
        if shouldRegister { PHPhotoLibrary.shared().register(self) }
    }

    func stopObserving() {
        lock.lock()
        let wasObserving = observing
        observing = false
        changeHandler = nil
        lock.unlock()
        if wasObserving { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        lock.lock()
        let handler = changeHandler
        lock.unlock()
        guard let handler else { return }
        DispatchQueue.main.async { handler() }
    }
}

/// One-shot continuation state so cancellation and late PhotoKit callbacks never double-resume.
private final class Pending<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var buffered: Result<Value, Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let buffered {
            lock.unlock()
            continuation.resume(with: buffered)
            return
        }
        if finished {
            lock.unlock()
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resolve(_ result: Result<Value, Error>) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let pending = continuation
        continuation = nil
        if pending == nil { buffered = result }
        lock.unlock()
        pending?.resume(with: result)
    }
}

private final class ImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let pending: Pending<Preview?>
    private var identifier: PHImageRequestID = PHInvalidImageRequestID
    private var cancelled = false

    init(pending: Pending<Preview?>) { self.pending = pending }

    func set(_ id: PHImageRequestID) {
        lock.lock()
        identifier = id
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { PHImageManager.default().cancelImageRequest(id) }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let id = identifier
        lock.unlock()
        if id != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(id) }
        pending.resolve(.success(nil))
    }
}


