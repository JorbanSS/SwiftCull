import Foundation
import CoreGraphics

enum CreationKind: String, Codable, CaseIterable, Sendable {
    case year = "流年光墙", collage = "拼贴画册", postcard = "光影明信片"

    var detail: String {
        switch self {
        case .year: "把这一年的照片拼成年份海报，配上音乐，回放每个瞬间。"
        case .collage: "自由排列一组照片，调整留白和主次。"
        case .postcard: "为一张照片配上文字、拍摄参数和专属色谱。"
        }
    }
}

enum WallPalette: String, Codable, CaseIterable, Sendable {
    case pearl = "月白", tide = "潮汐", dune = "鎏金", iris = "鸢尾", dusk = "晚霞", original = "原始渐变", custom = "自定"

    var stops: [Int] {
        switch self {
        case .pearl: [0xffffff, 0xe6ebef, 0xbecbd5]
        case .tide: [0xd8f6e1, 0x7cd0c8, 0x497695]
        case .dune: [0xfff1d7, 0xcda87a, 0xf7e2bb]
        case .iris: [0xe6e6ff, 0xb3a5d8, 0x676b9c]
        case .dusk: [0xffdfbf, 0xdf9896, 0x8a657f]
        case .original: [0xfb7099, 0xffaa7e, 0xfedc46]
        case .custom: [0xffffff, 0xffffff, 0xffffff]
        }
    }
}

struct WallPhoto: Codable, Equatable, Identifiable, Sendable {
    var url: URL
    var transform = PhotoTransform()
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    enum Zone: String, CaseIterable, Codable { case auto = "自动分配", inside = "数字内", outside = "数字外" }
    var zone = Zone.auto
    var locked = false
    var id: URL { url }
}

struct CreationProject: Codable, Equatable, Sendable {
    enum Format: String, Codable, CaseIterable {
        case landscape = "16:9", standard = "4:3", square = "1:1", print = "3:4", story = "9:16", custom = "自定"
    }
    enum Layout: String, Codable, CaseIterable {
        case overlay = "叠印年份", outside = "数字外拼图", inside = "数字内拼图", dual = "内外双拼", spotlight = "内彩外黑白"
    }
    enum Material: String, Codable, CaseIterable {
        case gradient = "渐变", solid = "纯色", glass = "透光玻璃", liquid = "液态玻璃", foil = "缎面金属", outline = "镂空"
    }
    enum Backdrop: String, Codable, CaseIterable {
        case paper = "纯色", gradient = "渐变", photo = "主照片"
    }
    enum Grid: String, Codable, CaseIterable {
        case balanced = "智能排版", regular = "整齐网格", feature = "主图突出"
    }
    enum Tone: String, Codable, CaseIterable {
        case natural = "原片", film = "暖调胶片", mist = "雾蓝", mono = "黑白", faded = "低饱和", amber = "琥珀"
    }
    enum Motion: String, Codable, CaseIterable {
        case cascade = "光影流动", gather = "向心汇聚", time = "时间回溯", pull = "镜头拉远", wave = "涟漪",
             flip = "翻页", spin = "旋入", float = "轻盈浮现", reveal = "光幕揭晓", fade = "渐显", scale = "绽放",
             sweep = "横向扫入", drift = "错落滑入", curtain = "开幕"
    }
    enum TypeStyle: String, Codable, CaseIterable {
        case bold = "黑体", serif = "衬线", digital = "数码"
    }
    enum Lines: String, Codable, CaseIterable {
        case single = "单行", double = "双行", vertical = "竖排"
        var columns: Int { self == .single ? 4 : self == .double ? 2 : 1 }
    }
    var kind: CreationKind
    var photos: [WallPhoto] = []
    var year = Calendar(identifier: .gregorian).component(.year, from: Date())
    var format: Format = .landscape
    var customRatio = 1.5
    var layout: Layout = .overlay
    var grid: Grid = .balanced
    var margin = 2.0
    var gap = 3.0
    var roundness = 0.0
    var fit = false
    var repeatPhotos = false
    var typeStyle: TypeStyle = .bold
    var lines: Lines = .single
    var size = 81.0
    var dx = 0.0
    var dy = 0.0
    var stroke = 0.0
    var palette: WallPalette = .pearl
    var material = Material.gradient
    var backdrop = Backdrop.paper
    var customColors = WallPalette.tide.stops
    var horizontal = false
    var paper = 0x14181c
    var tone: Tone = .natural
    var intensity = 70.0
    var footer = false
    var caption = ""
    var music: URL?
    var seconds = 4
    var motion: Motion = .cascade
    var resolution = 1920

    init(_ kind: CreationKind) {
        self.kind = kind
        if kind != .year {
            paper = 0xf8f7f4
            format = kind == .collage ? .standard : .print
            margin = kind == .collage ? 3 : 5
            gap = 10
            grid = .feature
        }
    }

    var colors: [Int] { palette == .custom ? customColors : palette.stops }
    var ratio: Double {
        switch format {
        case .landscape: 16.0 / 9
        case .standard: 4.0 / 3
        case .square: 1
        case .print: 3.0 / 4
        case .story: 9.0 / 16
        case .custom: customRatio
        }
    }
    func variants() -> [Self] {
        let alternatives = Grid.allCases.filter { $0 != grid }
        return [self] + alternatives.enumerated().map { index, grid in
            var copy = self
            copy.grid = grid
            let free = photos.filter { !$0.locked }
            let shift = min(free.count, max(1, free.count * (index + 1) / 3))
            var items = (Array(free.dropFirst(shift)) + free.prefix(shift)).makeIterator()
            copy.photos = photos.map { $0.locked ? $0 : items.next() ?? $0 }
            return copy
        }
    }

    func dimensions(longEdge: Int) -> CGSize {
        let long = Double(longEdge)
        let short = (long * min(ratio, 1 / ratio) / 2).rounded() * 2
        return ratio >= 1 ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }

    func validate() throws {
        guard photos.count <= StudioAsset.limit, Set(photos.map(\.url)).count == photos.count,
              photos.allSatisfy({ $0.url.isFileURL && (1...5).contains($0.zoom) && abs($0.x) <= 1 && abs($0.y) <= 1 }),
              music?.isFileURL != false, (1000...9999).contains(year), (0.25...4).contains(customRatio),
              (0...12).contains(margin), (0...24).contains(gap), (0...40).contains(roundness),
              (20...100).contains(size), abs(dx) <= 1, abs(dy) <= 1, (0...10).contains(stroke),
              customColors.count == 3, (0...100).contains(intensity), (3...60).contains(seconds),
              [1280, 1920, 3840].contains(resolution) else { throw FileIssue("无法读取工程，请检查照片和画布设置。") }
    }
}

extension CGColor {
    static func studio(_ hex: Int, alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                blue: Double(hex & 255) / 255, alpha: alpha)
    }
}
