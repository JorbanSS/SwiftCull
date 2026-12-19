import AppKit
import SwiftUI

enum AppIcon: Equatable, Sendable {
    case symbol(String)
    case emoji(String)
}

/// Validates and renders collection/category icons using SF Symbols or Emoji.
enum CollectionIconCatalog {
    static let symbols: [String] = {
        var seen = Set<String>()
        return rawSymbols.filter { isValidSymbol($0) && seen.insert($0).inserted }
    }()

    static let emojis: [String] = [
        "⭐️", "✨", "🌙", "☀️", "🌈", "❄️", "🔥", "⚡️", "💧", "🌊",
        "🏔️", "🌋", "🌲", "🌳", "🍃", "🌸", "🌻", "🌹", "🍀", "🌵",
        "🌅", "🌄", "🏙️", "🌃", "🌉", "🏕️", "🏖️", "🏝️", "🗺️", "🧭",
        "📷", "📸", "🎞️", "🎬", "📹", "🔭", "🔍", "🖼️", "🎨", "🖌️",
        "👤", "👥", "🧑‍🤝‍🧑", "👶", "🧒", "👨‍👩‍👧", "💑", "🎎", "🕴️", "🤳",
        "🐱", "🐶", "🐰", "🐦", "🐟", "🐢", "🐴", "🦊", "🐼", "🦁",
        "🍎", "🍰", "☕️", "🍜", "🍣", "🍕", "🥗", "🍷", "🍦", "🍓",
        "🏠", "🏡", "🏢", "🏛️", "🏰", "⛩️", "🌉", "🚗", "🚲", "✈️",
        "🚢", "🚂", "🚌", "🚶", "🏃", "🧳", "🎒", "💼", "🔑",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "💖", "💫",
        "🎉", "🎁", "🏆", "🥇", "🎯", "✅", "❌", "⚠️", "🚫", "♻️",
        "🎵", "🎧", "🎸", "🎹", "📚", "📖", "✏️", "📝", "💡", "🔖",
        "📌", "📎", "🗂️", "📁", "📂", "🗃️", "🗄️", "📦", "🏷️", "🔔",
        "⏰", "⌛️", "📅", "📍", "🌍", "🌐", "🧩", "🎲", "🪄", "💎"
    ]

    static func isValidSymbol(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil
    }

    static func isEmoji(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1 else { return false }
        return trimmed.unicodeScalars.contains { scalar in
            scalar.properties.isEmojiPresentation
                || (scalar.properties.isEmoji && scalar.value > 0x7F)
        }
    }

    static func emojiToken(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEmoji(trimmed) else { return nil }
        return "emoji:" + trimmed
    }

    static func parse(_ value: String) -> AppIcon? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("emoji:") {
            let emoji = String(trimmed.dropFirst("emoji:".count))
            return isEmoji(emoji) ? .emoji(emoji) : nil
        }
        if isValidSymbol(trimmed) { return .symbol(trimmed) }
        if isEmoji(trimmed) { return .emoji(trimmed) }
        return nil
    }

    /// Returns a canonical stored representation, or nil when invalid.
    static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("emoji:") {
            let emoji = String(trimmed.dropFirst("emoji:".count))
            return isEmoji(emoji) ? "emoji:" + emoji : nil
        }
        if isValidSymbol(trimmed) { return trimmed }
        if isEmoji(trimmed) { return "emoji:" + trimmed }
        return nil
    }

    static func isValid(_ value: String) -> Bool {
        normalized(value) != nil
    }

    private static let rawSymbols: [String] = [
        // Collections & photography
        "rectangle.stack", "rectangle.stack.fill", "square.stack", "square.stack.fill",
        "rectangle.on.rectangle", "photo", "photo.fill", "photo.on.rectangle",
        "photo.on.rectangle.angled", "photo.stack", "photo.stack.fill", "photo.artframe",
        "camera", "camera.fill", "camera.aperture", "camera.viewfinder",
        "camera.macro", "camera.metering.center.weighted", "camera.metering.spot",
        "film", "film.fill", "film.stack", "video", "video.fill", "video.badge.plus",
        "sparkler", "sparkles", "wand.and.stars", "wand.and.rays",
        "viewfinder", "viewfinder.circle", "rectangle.inset.filled",
        // Favorites & flags
        "star", "star.fill", "star.leadinghalf.filled", "star.circle", "star.circle.fill",
        "star.square", "star.square.fill", "suit.heart", "heart", "heart.fill",
        "heart.circle", "heart.circle.fill", "flag", "flag.fill", "flag.2.crossed",
        "flag.checkered", "bookmark", "bookmark.fill", "bookmark.square", "tag", "tag.fill",
        "tag.circle", "tag.circle.fill", "seal", "seal.fill", "checkmark.seal",
        "checkmark.seal.fill", "rosette", "medal", "medal.fill", "trophy", "trophy.fill",
        "crown", "crown.fill", "diamond", "diamond.fill", "gem", "rhombus",
        // Places & nature
        "folder", "folder.fill", "folder.badge.plus", "folder.badge.gearshape",
        "tray", "tray.fill", "tray.2", "tray.2.fill", "archivebox", "archivebox.fill",
        "doc", "doc.fill", "doc.text", "doc.text.fill", "doc.on.doc", "doc.on.doc.fill",
        "mountain.2", "mountain.2.fill", "mountain.2.circle", "tree", "tree.fill",
        "leaf", "leaf.fill", "leaf.circle", "camera.macro.circle",
        "sun.max", "sun.max.fill", "sunrise", "sunrise.fill", "sunset", "sunset.fill",
        "moon", "moon.fill", "moon.stars", "moon.stars.fill", "moon.circle", "moon.circle.fill",
        "cloud", "cloud.fill", "cloud.sun", "cloud.sun.fill", "cloud.rain", "cloud.snow",
        "snowflake", "flame", "flame.fill", "bolt", "bolt.fill", "rainbow",
        "wind", "tornado", "humidity", "drop", "drop.fill", "water.waves",
        "building.columns", "building.columns.fill", "building.2", "building.2.fill",
        "house", "house.fill", "house.lodge", "tent", "tent.fill",
        "map", "map.fill", "mappin", "mappin.circle", "mappin.and.ellipse",
        "location", "location.fill", "location.circle", "globe", "globe.americas.fill",
        "airplane", "airplane.departure", "airplane.arrival", "car", "car.fill",
        "bus", "bus.fill", "tram", "tram.fill", "bicycle", "scooter",
        "ferry", "ferry.fill", "sailboat", "sailboat.fill", "binoculars", "binoculars.fill",
        "telescope", "telescope.fill", "binoculars.circle",
        // People & life
        "person", "person.fill", "person.crop.rectangle", "person.crop.rectangle.fill",
        "person.crop.circle", "person.crop.circle.fill", "person.2", "person.2.fill",
        "person.3", "person.3.fill", "person.and.background.dotted",
        "face.smiling", "face.smiling.inverse", "figure.stand", "figure.walk",
        "figure.run", "figure.hiking", "figure.child", "figure.2.and.child.holdinghands",
        "pawprint", "pawprint.fill", "pawprint.circle", "pawprint.circle.fill",
        "fork.knife", "fork.knife.circle", "cup.and.saucer", "cup.and.saucer.fill",
        "mug", "mug.fill", "wineglass", "birthday.cake", "birthday.cake.fill",
        "carrot", "carrot.fill", "fish", "fish.fill", "bird", "bird.fill",
        "tortoise", "hare", "ladybug", "ant", "teddybear", "teddybear.fill",
        // Objects & activities
        "calendar", "calendar.circle", "calendar.circle.fill", "clock", "clock.fill",
        "timer", "timer.circle", "hourglass", "alarm", "bell", "bell.fill",
        "gift", "gift.fill", "party.popper", "party.popper.fill",
        "music.note", "music.note.list", "music.quarternote.3", "headphones",
        "guitars", "pianokeys", "mic", "mic.fill", "speaker.wave.2", "speaker.wave.3",
        "book", "book.fill", "books.vertical", "books.vertical.fill", "bookmark.square.fill",
        "graduationcap", "graduationcap.fill", "briefcase", "briefcase.fill",
        "key", "key.fill", "lock", "lock.fill", "lock.open", "lock.shield",
        "paintpalette", "paintpalette.fill", "paintbrush", "paintbrush.fill",
        "pencil", "pencil.circle", "pencil.tip", "scribble", "highlighter",
        "scissors", "paperclip", "link", "link.circle", "folder.badge.minus",
        "hand.thumbsup", "hand.thumbsup.fill", "hand.thumbsdown", "hand.heart",
        "hand.heart.fill", "hand.raised", "hand.raised.fill", "hand.wave",
        "eye", "eye.fill", "eyes", "magnifyingglass", "magnifyingglass.circle",
        "lightbulb", "lightbulb.fill", "lamp.desk", "lamp.desk.fill",
        "shippingbox", "shippingbox.fill", "shippingbox.and.arrow.backward",
        "tray.and.arrow.down", "tray.and.arrow.up", "square.and.arrow.up",
        "square.and.arrow.down", "arrow.down.circle", "arrow.up.circle",
        "arrow.triangle.2.circlepath", "arrow.clockwise", "arrow.counterclockwise",
        "checkmark", "checkmark.circle", "checkmark.circle.fill", "checkmark.square",
        "xmark", "xmark.circle", "xmark.circle.fill", "exclamationmark.triangle",
        "exclamationmark.triangle.fill", "questionmark.circle", "questionmark.circle.fill",
        "info.circle", "info.circle.fill", "plus.circle", "minus.circle", "trash",
        "trash.fill", "trash.slash", "trash.slash.fill", "internaldrive", "internaldrive.fill",
        "externaldrive", "externaldrive.fill", "sdcard", "sdcard.fill", "memorychip",
        "cpu", "display", "desktopcomputer", "laptopcomputer", "ipad", "iphone",
        "applewatch", "headphones.circle", "printer", "scanner",
        // Shapes & symbols
        "square.grid.2x2", "square.grid.2x2.fill", "square.grid.3x3", "square.grid.3x3.fill",
        "circle.grid.2x2", "circle.grid.2x2.fill", "circle.grid.3x3", "circle.hexagongrid",
        "circle.hexagongrid.fill", "circle.hexagonpath", "rectangle.grid.2x2",
        "rectangle.grid.3x2", "hexagon", "hexagon.fill", "triangle", "triangle.fill",
        "circle", "circle.fill", "square", "square.fill", "rectangle", "rectangle.fill",
        "capsule", "capsule.fill", "oval", "oval.fill",
        "aqi.medium", "sun.haze", "sun.haze.fill", "sparkle", "sparkle.magnifyingglass",
        "point.3.connected.trianglepath.dotted", "point.3.filled.connected.trianglepath.dotted",
        "cube", "cube.fill", "cube.transparent", "shippingbox.circle", "shippingbox.circle.fill"
    ]
}

struct AppIconView: View {
    let icon: String
    var size: CGFloat = 16

    private var resolved: AppIcon {
        CollectionIconCatalog.parse(icon) ?? .symbol("rectangle.stack")
    }

    var body: some View {
        switch resolved {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size * 0.86, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: size + 2, height: size)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: size))
                .frame(width: size + 2, height: size)
        }
    }
}

struct AppIconPicker: View {
    enum Mode: String, CaseIterable, Identifiable {
        case symbols, emoji

        var id: String { rawValue }
        var title: String {
            switch self {
            case .symbols: "SF Symbols"
            case .emoji: "Emoji"
            }
        }
    }

    let title: String
    let subtitle: String
    let defaultIcon: String
    let onCommit: (String) -> String?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected: String
    @ViewState private var mode: Mode = .symbols
    @ViewState private var query = ""
    @ViewState private var emojiText = ""
    @ViewState private var error: String?

    init(title: String, subtitle: String, initialIcon: String, defaultIcon: String,
         onCommit: @escaping (String) -> String?) {
        self.title = title
        self.subtitle = subtitle
        self.defaultIcon = defaultIcon
        self.onCommit = onCommit
        _selected = State(initialValue: initialIcon)
        if case .emoji(let emoji) = CollectionIconCatalog.parse(initialIcon) {
            _emojiText = State(initialValue: emoji)
            _mode = State(initialValue: .emoji)
        }
    }

    private var filteredSymbols: [String] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return CollectionIconCatalog.symbols }
        return CollectionIconCatalog.symbols.filter {
            $0.localizedCaseInsensitiveContains(text)
        }
    }

    private var customSymbol: String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, CollectionIconCatalog.isValidSymbol(text),
              !CollectionIconCatalog.symbols.contains(text) else { return nil }
        return text
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AppIconView(icon: selected, size: 30)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Divider()
            Picker("图标类型", selection: $mode) {
                ForEach(Mode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }
            Divider()
            HStack {
                Button("恢复默认") {
                    selected = defaultIcon
                    error = nil
                }
                .disabled(selected == defaultIcon)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("完成") {
                    guard let normalized = CollectionIconCatalog.normalized(selected) else {
                        error = "请选择一个可用的图标。"
                        return
                    }
                    if let message = onCommit(normalized) {
                        error = message
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!CollectionIconCatalog.isValid(selected))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 540)
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .symbols:
            VStack(spacing: 0) {
                HStack {
                    TextField("搜索 SF Symbols 或输入符号名称", text: $query)
                        .textFieldStyle(.roundedBorder)
                    if !query.isEmpty {
                        Button("清除", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("清除搜索")
                            .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let customSymbol {
                            Button {
                                selected = customSymbol
                                query = ""
                            } label: {
                                Label("使用系统符号「\(customSymbol)」", systemImage: "checkmark.circle")
                            }
                            .padding(.horizontal, 18)
                        }
                        let symbols = filteredSymbols
                        if symbols.isEmpty && customSymbol == nil {
                            Text("没有匹配的 SF Symbol")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                        } else if !symbols.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
                                ForEach(symbols, id: \.self) { symbol in
                                    Button {
                                        selected = symbol
                                    } label: {
                                        Image(systemName: symbol)
                                            .font(.title2)
                                            .frame(width: 44, height: 44)
                                            .background(selected == symbol ? Color.accentColor.opacity(0.18) : Color.clear,
                                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(selected == symbol ? Color.accentColor : Color.clear,
                                                            lineWidth: 1.5)
                                            }
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(symbol)
                                    .accessibilityLabel(symbol)
                                    .accessibilityAddTraits(selected == symbol ? .isSelected : [])
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        case .emoji:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("输入自定义 emoji", text: $emojiText)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: emojiText) { _, value in
                            if let token = CollectionIconCatalog.emojiToken(from: value) {
                                selected = token
                                error = nil
                            }
                        }
                        .onSubmit {
                            if let token = CollectionIconCatalog.emojiToken(from: emojiText) {
                                selected = token
                            }
                        }
                    Button("使用") {
                        if let token = CollectionIconCatalog.emojiToken(from: emojiText) {
                            selected = token
                            error = nil
                        }
                    }
                    .disabled(CollectionIconCatalog.emojiToken(from: emojiText) == nil)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 6)], spacing: 6) {
                        ForEach(CollectionIconCatalog.emojis, id: \.self) { emoji in
                            let token = "emoji:" + emoji
                            Button {
                                selected = token
                                emojiText = emoji
                                error = nil
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 24))
                                    .frame(width: 42, height: 42)
                                    .background(selected == token ? Color.accentColor.opacity(0.18) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(selected == token ? Color.accentColor : Color.clear,
                                                    lineWidth: 1.5)
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(emoji)
                            .accessibilityLabel(emoji)
                            .accessibilityAddTraits(selected == token ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                }
            }

        }
    }
}
