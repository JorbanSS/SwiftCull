import Testing
@testable import SwiftCullKit

@Test func shortcutCatalogCoversEveryMode() {
    let browse = ShortcutCatalog.groups(creating: false)
    let creation = ShortcutCatalog.groups(creating: true)

    for groups in [browse, creation] {
        #expect(!groups.isEmpty)
        #expect(groups.allSatisfy { !$0.items.isEmpty })
        let items = groups.flatMap(\.items)
        #expect(items.allSatisfy { !$0.title.isEmpty && !$0.keys.isEmpty })
        #expect(Set(items.map(\.id)).count == items.count)
    }

    let browseKeys = Set(browse.flatMap(\.items).map(\.keys))
    for key in ["⌘O", "⌘E", "⌘A", "⌘C", "⌘Z", "⌘I", "⌘T", "⌘B", "⌫", "空格", "1 – 5", "0", "P", "X", "U", "J", "K", "⇧⌘P", "esc"] {
        #expect(browseKeys.contains(key), "Missing browse shortcut \(key)")
    }

    #expect(browse.flatMap(\.items).contains(ShortcutItem(title: "恢复所选照片（回收站内）", keys: "⌘Z")))
    #expect(browse.contains { $0.title == "幻灯片" })

    let creationKeys = Set(creation.flatMap(\.items).map(\.keys))
    for key in ["⌘O", "⌘S", "⌘Z", "⇧⌘Z", "J", "K"] {
        #expect(creationKeys.contains(key), "Missing creation shortcut \(key)")
    }

    #expect(ShortcutCatalog.welcome.map(\.title) == ["切换照片", "评为一至五星", "取消星级", "移入回收站"])
}
