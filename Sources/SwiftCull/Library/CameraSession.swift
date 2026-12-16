import CoreGraphics
import Foundation
import ImageCaptureCore
import ImageIO

@MainActor
final class CameraSession: NSObject, @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    struct Device: Identifiable, Sendable {
        let id: String
        let name: String
    }

    @MainActor
    final class Entry: Identifiable {
        let id: String
        let name: String
        let preview: ICCameraFile
        let raw: ICCameraFile?
        let bytes: Int64
        var capture: PhotoFilter.Capture

        var files: [ICCameraFile] { [preview] + (raw.map { [$0] } ?? []) }

        init(id: String, preview: ICCameraFile, raw: ICCameraFile?, capture: PhotoFilter.Capture) {
            self.id = id
            self.preview = preview
            self.raw = raw
            self.name = raw?.name ?? preview.name ?? "IMG"
            self.bytes = ([preview] + (raw.map { [$0] } ?? [])).reduce(0) { $0 + Int64($1.fileSize) }
            self.capture = capture
        }

        var filenames: [String] {
            files.map { file in
                let name = file.name ?? file.originalFilename ?? "IMG"
                return URL(filePath: name).lastPathComponent
            }
        }
    }

    var onDevicesChanged: (([Device]) -> Void)?
    private let browser = ICDeviceBrowser()
    private var cameras: [String: ICCameraDevice] = [:]
    private var ready: Set<String> = []
    private var openWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var activeDownload: Progress?
    private(set) var devices: [Device] = []

    func start() {
        guard !browser.isBrowsing else { return }
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue
                                                          | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    func stop() {
        browser.stop()
        for camera in cameras.values where camera.hasOpenSession { camera.requestCloseSession() }
        cameras = [:]
        ready = []
        for (_, waiter) in openWaiters { waiter.resume(throwing: CancellationError()) }
        openWaiters = [:]
        activeDownload?.cancel()
        activeDownload = nil
        if !devices.isEmpty {
            devices = []
            onDevicesChanged?([])
        }
    }

    func close(cameraID: String) {
        if let camera = cameras[cameraID], camera.hasOpenSession { camera.requestCloseSession() }
        ready.remove(cameraID)
    }

    func cancelDownload() {
        activeDownload?.cancel()
    }

    func entries(cameraID: String) async throws -> [Entry] {
        guard let camera = cameras[cameraID] else { throw FileIssue("相机已断开连接。") }
        try await open(camera, id: cameraID)
        guard !Task.isCancelled else { throw CancellationError() }
        let files = (camera.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        return Self.group(files, cameraID: cameraID)
    }

    private func open(_ camera: ICCameraDevice, id: String) async throws {
        if ready.contains(id) { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                openWaiters[id] = continuation
                camera.delegate = self
                camera.requestOpenSession()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeOpen(id, with: .failure(CancellationError()))
            }
        }
    }

    private func resumeOpen(_ id: String, with result: Result<Void, Error>) {
        guard let waiter = openWaiters.removeValue(forKey: id) else { return }
        switch result {
        case .success: waiter.resume()
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func publishDevices() {
        devices = cameras.map { id, camera in
            Device(id: id, name: camera.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "USB 相机")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        onDevicesChanged?(devices)
    }

    private func removeCamera(_ id: String) {
        cameras[id] = nil
        ready.remove(id)
        activeDownload?.cancel()
        resumeOpen(id, with: .failure(FileIssue("相机已断开连接。")))
        publishDevices()
    }

    func capture(for file: ICCameraFile) async -> PhotoFilter.Capture? {
        await withCheckedContinuation { continuation in
            file.requestMetadataDictionary(options: nil) { @Sendable metadata, error in
                guard error == nil else { continuation.resume(returning: nil); return }
                continuation.resume(returning: Self.parseCapture(metadata))
            }
        }
    }

    func thumbnail(for file: ICCameraFile) async -> CGImage? {
        let data = await withCheckedContinuation { continuation in
            file.requestThumbnailData(options: nil) { @Sendable data, error in
                continuation.resume(returning: error == nil ? data : nil)
            }
        }
        guard let data else { return nil }
        return Self.decodeThumbnail(data)
    }

    private nonisolated static func decodeThumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    struct DownloadOutcome: Sendable {
        let filename: String?
        let error: String?
    }

    func download(_ file: ICCameraFile, to folder: URL, as filename: String) async -> DownloadOutcome {
        let outcome = await withCheckedContinuation { continuation in
            let progress = file.requestDownload(options: [
                ICDownloadOption.downloadsDirectoryURL: folder,
                ICDownloadOption.saveAsFilename: filename,
                ICDownloadOption.overwrite: true
             ]) { @Sendable saved, error in
                continuation.resume(returning: DownloadOutcome(filename: saved, error: error?.localizedDescription))
            }
            activeDownload = progress
        }
        activeDownload = nil
        return outcome
    }

    private static func group(_ files: [ICCameraFile], cameraID: String) -> [Entry] {
        var loose: [ICCameraFile] = []
        var grouped: [String: [ICCameraFile]] = [:]
        for file in files {
            let name = file.name ?? file.originalFilename ?? ""
            let ext = URL(filePath: name).pathExtension.lowercased()
            guard Photo.jpegTypes.contains(ext) || Photo.rawTypes.contains(ext) || Photo.rasterTypes.contains(ext) else { continue }
            if Photo.rasterTypes.contains(ext) {
                loose.append(file)
            } else {
                grouped[URL(filePath: name).deletingPathExtension().lastPathComponent.lowercased(), default: []].append(file)
            }
        }
        var entries: [Entry] = []
        func add(_ preview: ICCameraFile, _ raw: ICCameraFile?, key: String) {
            let name = raw?.name ?? preview.name ?? key
            let capture = fallbackCapture(preview, cameraID: cameraID)
            entries.append(Entry(id: "\(cameraID)/\(name.lowercased())", preview: preview, raw: raw, capture: capture))
        }
        for key in grouped.keys.sorted() {
            guard let group = grouped[key] else { continue }
            if group.count == 2,
               let jpg = group.first(where: { Photo.jpegTypes.contains(URL(filePath: $0.name ?? "").pathExtension.lowercased()) }),
               let raw = group.first(where: { Photo.rawTypes.contains(URL(filePath: $0.name ?? "").pathExtension.lowercased()) }) {
                add(jpg, raw, key: key)
            } else {
                for file in group.sorted(by: { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }) {
                    add(file, nil, key: key)
                }
            }
        }
        for file in loose { add(file, nil, key: file.name ?? "image") }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func fallbackCapture(_ file: ICCameraFile, cameraID: String) -> PhotoFilter.Capture {
        let date = file.creationDate ?? file.exifCreationDate ?? file.fileCreationDate
        var day = ""
        if let date {
            let pieces = Calendar.current.dateComponents([.year, .month, .day], from: date)
            if let year = pieces.year, let month = pieces.month, let dayOfMonth = pieces.day {
                day = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
            }
        }
        return PhotoFilter.Capture(camera: "", lens: "", day: day)
    }

    private nonisolated static func parseCapture(_ metadata: [AnyHashable: Any]?) -> PhotoFilter.Capture? {
        guard let metadata else { return nil }
        func section(_ key: String) -> [String: Any] {
            if let value = metadata[AnyHashable(key)] as? [String: Any] { return value }
            if let value = metadata[AnyHashable(key)] as? NSDictionary {
                var result: [String: Any] = [:]
                for (k, v) in value { if let k = k as? String { result[k] = v } }
                return result
            }
            return [:]
        }
        func text(_ value: Any?) -> String {
            guard let value else { return "" }
            return String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func number(_ value: Any?) -> Double {
            if let number = value as? NSNumber { return number.doubleValue }
            if let text = value as? String {
                if let number = Double(text) { return number }
                var buffer = ""
                var dot = false
                for character in text {
                    if character.isNumber { buffer.append(character) }
                    else if character == ".", !dot, !buffer.isEmpty { buffer.append(character); dot = true }
                    else if !buffer.isEmpty { break }
                }
                return Double(buffer) ?? 0
            }
            return 0
        }
        let tiff = section("{TIFF}")
        let exif = section("{Exif}")
        let make = text(tiff["Make"])
        let camera = text(tiff["Model"]).nilIfEmpty ?? make.nilIfEmpty ?? ""
        let lens = text(exif["LensModel"]).nilIfEmpty ?? text(exif["LensID"]).nilIfEmpty ?? ""
        let date = text(exif["DateTimeOriginal"]).nilIfEmpty ?? text(tiff["DateTime"]).nilIfEmpty ?? ""
        let day = date.count >= 10 ? String(date.prefix(10)).replacingOccurrences(of: ":", with: "-") : ""
        let subsecond = text(exif["SubSecTimeOriginal"]).filter(\.isNumber)
        let taken = !date.isEmpty && !subsecond.isEmpty && date.contains(" ") ? date + "." + subsecond : date
        guard !camera.isEmpty || !lens.isEmpty || !day.isEmpty else { return nil }
        return PhotoFilter.Capture(camera: camera, lens: lens, day: day, taken: taken, make: make,
                                   focalLength: number(exif["FocalLength"]),
                                   aperture: number(exif["FNumber"]),
                                   exposureTime: number(exif["ExposureTime"]),
                                   iso: Int(number(exif["ISOSpeedRatings"]).rounded()))
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

private extension CameraSession {
    nonisolated func onMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { action() }
        } else {
            Task { @MainActor in action() }
        }
    }
}

extension CameraSession {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        let box = UncheckedSendable(value: device)
        onMain { [weak self] in
            guard let camera = box.value as? ICCameraDevice, let id = camera.uuidString else { return }
            self?.cameras[id] = camera
            self?.publishDevices()
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let id = (device as? ICCameraDevice)?.uuidString ?? device.uuidString
        onMain { [weak self] in
            guard let id else { return }
            self?.removeCamera(id)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, deviceDidChangeName device: ICDevice) {
        onMain { [weak self] in self?.publishDevices() }
    }

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        let id = (device as? ICCameraDevice)?.uuidString ?? device.uuidString
        let message = error?.localizedDescription
        onMain { [weak self] in
            guard let id, let message else { return }
            self?.resumeOpen(id, with: .failure(FileIssue("无法打开相机：\(message)")))
        }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let id = (device as? ICCameraDevice)?.uuidString ?? device.uuidString
        let message = error?.localizedDescription
        onMain { [weak self] in
            guard let id else { return }
            self?.ready.remove(id)
            self?.resumeOpen(id, with: .failure(message.map { FileIssue("相机关闭：\($0)") } ?? FileIssue("相机会话已关闭。")))
        }
    }

    nonisolated func device(_ device: ICDevice, didEncounterError error: (any Error)?) {
        let id = (device as? ICCameraDevice)?.uuidString ?? device.uuidString
        let message = error?.localizedDescription
        onMain { [weak self] in
            guard let self, let id, let message, self.openWaiters[id] != nil else { return }
            self.resumeOpen(id, with: .failure(FileIssue("相机错误：\(message)")))
        }
    }

    nonisolated func didRemove(_ device: ICDevice) {
        let id = (device as? ICCameraDevice)?.uuidString ?? device.uuidString
        onMain { [weak self] in
            guard let id else { return }
            self?.removeCamera(id)
        }
    }

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        let id = device.uuidString
        onMain { [weak self] in
            guard let self, let id else { return }
            self.ready.insert(id)
            self.publishDevices()
            self.resumeOpen(id, with: .success(()))
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
