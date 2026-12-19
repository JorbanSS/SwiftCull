import Foundation

struct FileIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }

    static func checkFile(_ url: URL) throws {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw FileIssue("文件已变化，请重新导入。\(url.path)")
        }
    }
}
