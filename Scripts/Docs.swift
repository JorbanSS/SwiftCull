import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Renders the bundled Markdown documents as paginated PDFs so the app can open
/// them in macOS Preview with readable typography.
enum DocumentationRenderer {
    static let ink = NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    static let muted = NSColor(calibratedRed: 0.42, green: 0.42, blue: 0.46, alpha: 1)
    static let accent = NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.75, alpha: 1)
    static let codeInk = NSColor(calibratedRed: 0.32, green: 0.18, blue: 0.42, alpha: 1)
    static let codeFill = NSColor(calibratedWhite: 0.95, alpha: 1)
    static let rule = NSColor(calibratedWhite: 0.86, alpha: 1)

    static func paragraphStyle(fontSize: CGFloat, bold: Bool, color: NSColor,
                               spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 6,
                               lineSpacing: CGFloat = 3.5,
                               firstLineIndent: CGFloat = 0, headIndent: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.lineSpacing = lineSpacing
        style.firstLineHeadIndent = firstLineIndent
        style.headIndent = headIndent
        style.lineBreakMode = .byWordWrapping
        let font = NSFont.systemFont(ofSize: fontSize, weight: bold ? .bold : .regular)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        attrs[.paragraphStyle] = style
        return attrs
    }

    static func inline(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseFont = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 12)
        let baseColor = attributes[.foregroundColor] as? NSColor ?? ink
        var index = text.startIndex
        var buffer = ""

        func flush() {
            guard !buffer.isEmpty else { return }
            var attrs = attributes
            attrs[.font] = baseFont
            attrs[.foregroundColor] = baseColor
            result.append(NSAttributedString(string: buffer, attributes: attrs))
            buffer.removeAll(keepingCapacity: true)
        }

        while index < text.endIndex {
            let character = text[index]
            if character == "`" {
                if let end = text[text.index(after: index)...].firstIndex(of: "`") {
                    flush()
                    let code = String(text[text.index(after: index)..<end])
                    var attrs = attributes
                    attrs[.font] = NSFont.monospacedSystemFont(ofSize: max(9, baseFont.pointSize - 0.8), weight: .regular)
                    attrs[.foregroundColor] = codeInk
                    attrs[.backgroundColor] = codeFill
                    result.append(NSAttributedString(string: code, attributes: attrs))
                    index = text.index(after: end)
                    continue
                }
            }
            if character == "*", text.index(after: index) < text.endIndex, text[text.index(after: index)] == "*" {
                let start = text.index(index, offsetBy: 2)
                if let end = text[start...].range(of: "**")?.lowerBound {
                    flush()
                    let boldText = String(text[start..<end])
                    var boldAttrs = attributes
                    boldAttrs[.font] = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
                    result.append(inline(boldText, attributes: boldAttrs))
                    index = text.index(end, offsetBy: 2)
                    continue
                }
            }
            if character == "[", let closing = text[index...].firstIndex(of: "]") {
                let afterClosing = text.index(after: closing)
                if afterClosing < text.endIndex, text[afterClosing] == "(",
                   let end = text[afterClosing...].firstIndex(of: ")") {
                    flush()
                    let label = String(text[text.index(after: index)..<closing])
                    var attrs = attributes
                    attrs[.font] = baseFont
                    attrs[.foregroundColor] = accent
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    result.append(NSAttributedString(string: label, attributes: attrs))
                    index = text.index(after: end)
                    continue
                }
            }
            buffer.append(character)
            index = text.index(after: index)
        }
        flush()
        return result
    }

    static func appendBlock(_ result: NSMutableAttributedString, text: String,
                            attributes: [NSAttributedString.Key: Any]) {
        result.append(inline(text, attributes: attributes))
        result.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    static func attributedString(markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var paragraph: [String] = []
        var codeBlock: [String] = []
        var inCodeBlock = false

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: " ")
            appendBlock(result, text: text, attributes: paragraphStyle(fontSize: 12, bold: false, color: ink,
                                                                      spacingBefore: 0, spacingAfter: 8))
            paragraph.removeAll()
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCodeBlock {
                    let joined = codeBlock.joined(separator: "\n")
                    if !joined.isEmpty {
                        var attrs = paragraphStyle(fontSize: 11, bold: false, color: codeInk,
                                                   spacingBefore: 4, spacingAfter: 10,
                                                   lineSpacing: 2, firstLineIndent: 8, headIndent: 8)
                        attrs[.backgroundColor] = codeFill
                        attrs[.font] = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
                        appendBlock(result, text: joined, attributes: attrs)
                    }
                    codeBlock.removeAll()
                    inCodeBlock = false
                } else {
                    flushParagraph()
                    inCodeBlock = true
                }
                continue
            }
            if inCodeBlock {
                codeBlock.append(rawLine)
                continue
            }
            if line.isEmpty {
                flushParagraph()
                continue
            }
            if line == "---" || line == "***" || line == "___" {
                flushParagraph()
                appendBlock(result, text: String(repeating: "─", count: 72),
                            attributes: paragraphStyle(fontSize: 8, bold: false, color: rule,
                                                       spacingBefore: 8, spacingAfter: 8))
                continue
            }
            if line.hasPrefix("#") {
                flushParagraph()
                let level = line.prefix(while: { $0 == "#" }).count
                let text = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
                let size: CGFloat
                let before: CGFloat
                let after: CGFloat
                switch level {
                case 1: size = 26; before = 0; after = 16
                case 2: size = 18; before = 20; after = 8
                case 3: size = 14.5; before = 14; after = 6
                default: size = 13; before = 12; after = 4
                }
                appendBlock(result, text: text, attributes: paragraphStyle(fontSize: size, bold: true, color: ink,
                                                                            spacingBefore: before, spacingAfter: after,
                                                                            lineSpacing: 2))
                continue
            }
            if line.hasPrefix(">") {
                flushParagraph()
                let text = line.dropFirst().trimmingCharacters(in: .whitespaces)
                var attrs = paragraphStyle(fontSize: 11.5, bold: false, color: muted,
                                           spacingBefore: 0, spacingAfter: 6, lineSpacing: 3,
                                           firstLineIndent: 12, headIndent: 12)
                attrs[.foregroundColor] = muted
                appendBlock(result, text: text, attributes: attrs)
                continue
            }
            // Bullet list item, keeping leading indentation for nested bullets.
            if let range = line.range(of: #"^[-*+]\s+"#, options: .regularExpression) {
                flushParagraph()
                let originalIndent = rawLine.prefix(while: { $0 == " " || $0 == "\t" })
                    .reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                let level = max(0, originalIndent / 2)
                let text = String(line[range.upperBound...])
                let indent = CGFloat(4 + level * 16)
                let attrs = paragraphStyle(fontSize: 12, bold: false, color: ink,
                                           spacingBefore: 0, spacingAfter: 4.5, lineSpacing: 3,
                                           firstLineIndent: indent, headIndent: indent + 14)
                appendBlock(result, text: "•  " + text, attributes: attrs)
                continue
            }
            // Ordered list item.
            if let range = line.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                flushParagraph()
                let prefix = String(line[..<range.upperBound])
                let text = String(line[range.upperBound...])
                let originalIndent = rawLine.prefix(while: { $0 == " " || $0 == "\t" })
                    .reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                let indent = CGFloat(4 + (originalIndent / 2) * 16)
                let attrs = paragraphStyle(fontSize: 12, bold: false, color: ink,
                                           spacingBefore: 0, spacingAfter: 4.5, lineSpacing: 3,
                                           firstLineIndent: indent, headIndent: indent + 16)
                appendBlock(result, text: prefix + text, attributes: attrs)
                continue
            }
            if !paragraph.isEmpty {
                paragraph.append(" ")
            }
            paragraph.append(line)
        }
        if inCodeBlock && !codeBlock.isEmpty {
            var attrs = paragraphStyle(fontSize: 11, bold: false, color: codeInk,
                                       spacingBefore: 4, spacingAfter: 10, lineSpacing: 2,
                                       firstLineIndent: 8, headIndent: 8)
            attrs[.backgroundColor] = codeFill
            attrs[.font] = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            appendBlock(result, text: codeBlock.joined(separator: "\n"), attributes: attrs)
        }
        flushParagraph()
        if result.length == 0 {
            result.append(NSAttributedString(string: "\n", attributes: paragraphStyle(fontSize: 12, bold: false, color: ink)))
        }
        return result
    }

    static func render(markdown: String, title: String, to outputURL: URL) throws {
        let attributed = attributedString(markdown: markdown)
        let pageSize = CGSize(width: 595.2, height: 841.8)
        let margin: CGFloat = 54
        let contentRect = CGRect(x: margin, y: margin,
                                 width: pageSize.width - margin * 2,
                                 height: pageSize.height - margin * 2)
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        let metadata: [CFString: Any] = [
            kCGPDFContextTitle: title,
            kCGPDFContextCreator: "SwiftCull"
        ]
        guard let context = CGContext(outputURL as CFURL, mediaBox: &mediaBox, metadata as CFDictionary) else {
            throw NSError(domain: "SwiftCullDocs", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建 PDF：\(outputURL.path)"])
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let total = attributed.length
        var offset = 0
        var pages = 0
        context.textMatrix = .identity
        repeat {
            let path = CGPath(rect: contentRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            context.beginPDFPage(nil)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(mediaBox)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            pages += 1
            if visible.length <= 0 { break }
            offset += visible.length
            if offset >= total || pages > 1000 { break }
        } while true
        context.closePDF()
        guard pages > 0 else {
            throw NSError(domain: "SwiftCullDocs", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "生成的 PDF 没有页面：\(outputURL.path)"])
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("Usage: swift Scripts/Docs.swift <output-directory>\n".utf8))
    exit(1)
}
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let outputDirectory = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
let documents: [(input: String, output: String, title: String)] = [
    ("CHANGELOG.md", "CHANGELOG.pdf", "版本更新"),
    ("PRIVACY.md", "PRIVACY.pdf", "隐私政策"),
    ("THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.pdf", "第三方组件说明"),
    ("LICENSE", "LICENSE.pdf", "MIT 许可")
]
for document in documents {
    let inputURL = root.appending(path: document.input)
    let markdown = try String(contentsOf: inputURL, encoding: .utf8)
    let outputURL = outputDirectory.appending(path: document.output)
    try DocumentationRenderer.render(markdown: markdown, title: document.title, to: outputURL)
    print("Rendered \(document.input) -> \(outputURL.path)")
}
