import AVFoundation
import ImageIO
import Photos

struct LivePhotoExport: Sendable {
    let folder: URL
    let name: String
    var still: URL { folder.appending(path: name + ".jpg") }
    var motion: URL { folder.appending(path: name + ".mov") }
    var files: [URL] { [still, motion] }

    static func movieIdentifier(_ id: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = id as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    static func marker(frames: Int) -> AVTimedMetadataGroup {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = "com.apple.quicktime.still-image-time" as NSString
        item.value = NSNumber(value: Int8(0))
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        let start = CMTime(value: Int64(frames - 2), timescale: 24)
        return AVTimedMetadataGroup(items: [item], timeRange: .init(start: start, duration: .init(value: 1, timescale: 24)))
    }

    func writeStill(_ image: CGImage, id: String) throws {
        guard let destination = CGImageDestinationCreateWithURL(still as CFURL, "public.jpeg" as CFString, 1, nil)
        else { throw FileIssue("无法创建实况封面。") }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyMakerAppleDictionary: ["17": id],
            kCGImageDestinationLossyCompressionQuality: 0.97
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FileIssue("实况封面编码失败。") }
    }

    func validate() async throws {
        let files = files
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHLivePhoto.request(withResourceFileURLs: files, placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { photo, info in
                guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                if let error = info[PHLivePhotoInfoErrorKey] as? Error { continuation.resume(throwing: error) }
                else if photo == nil { continuation.resume(throwing: FileIssue("系统未能识别实况照片。")) }
                else { continuation.resume() }
            }
        }
    }

    static func requestAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw FileIssue("请在系统设置中允许 SwiftCull 添加照片，或选择导出实况文件。")
        }
    }

    func saveToPhotos() async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: still, options: nil)
            request.addResource(with: .pairedVideo, fileURL: motion, options: nil)
        }
    }
}
