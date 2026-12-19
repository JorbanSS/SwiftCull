import Foundation

/// Single source of truth for every keyboard shortcut exposed by the app.
/// Add or change shortcuts here so the shortcut reference sheet and welcome hints stay in sync.
struct ShortcutItem: Identifiable, Hashable {
    let title: String
    let keys: String

    var id: String { "\(title)|\(keys)" }
}

struct ShortcutGroup: Identifiable {
    let title: String
    let items: [ShortcutItem]

    var id: String { title }
}

enum ShortcutCatalog {
    static let previous = ShortcutItem(title: "上一张", keys: "←")
    static let next = ShortcutItem(title: "下一张", keys: "→")
    static let keep = ShortcutItem(title: "保留并查看下一张", keys: "空格")
    static let trash = ShortcutItem(title: "移入回收站", keys: "⌫")
    static let copy = ShortcutItem(title: "复制照片", keys: "⌘C")
    static let rate = ShortcutItem(title: "评为一至五星", keys: "1 – 5")
    static let unrate = ShortcutItem(title: "取消星级", keys: "0")

    /// Compact hint list shown on the welcome screen.
    static let welcome: [ShortcutItem] = [
        ShortcutItem(title: "切换照片", keys: "← →"),
        rate,
        unrate,
        trash
    ]

    private static let reviewAssist: [ShortcutItem] = [
        ShortcutItem(title: "过曝与欠曝警告", keys: "J"),
        ShortcutItem(title: "对焦峰值", keys: "K")
    ]

    private static let slideshow: [ShortcutGroup] = [
        ShortcutGroup(title: "幻灯片", items: [
            ShortcutItem(title: "播放幻灯片…", keys: "⇧⌘P"),
            ShortcutItem(title: "播放 / 暂停", keys: "空格"),
            ShortcutItem(title: "切换照片（幻灯片）", keys: "← →"),
            ShortcutItem(title: "退出幻灯片", keys: "esc")
        ])
    ]

    private static let browseGroups: [ShortcutGroup] = [
        ShortcutGroup(title: "浏览", items: [
            previous,
            next,
            ShortcutItem(title: "选择全部照片", keys: "⌘A"),
            ShortcutItem(title: "查看回收站 / 返回照片", keys: "⌘B"),
            ShortcutItem(title: "显示照片信息", keys: "⌘I"),
            ShortcutItem(title: "显示缩略图", keys: "⌘T")
        ]),
        ShortcutGroup(title: "多图对比", items: [
            ShortcutItem(title: "上一组", keys: "←"),
            ShortcutItem(title: "下一组", keys: "→"),
            ShortcutItem(title: "退出对比", keys: "esc")
        ]),
        ShortcutGroup(title: "筛选与标记", items: [
            keep,
            trash,
            ShortcutItem(title: "从收藏夹移除（收藏夹内）", keys: "⌫"),
            ShortcutItem(title: "移入回收站（收藏夹内）", keys: "⌥⌫"),
            rate,
            unrate,
            ShortcutItem(title: "标为选取", keys: "P"),
            ShortcutItem(title: "标为排除", keys: "X"),
            ShortcutItem(title: "取消旗标", keys: "U")
        ]),
        ShortcutGroup(title: "颜色标签", items: [
            ShortcutItem(title: "标为红色", keys: "6"),
            ShortcutItem(title: "标为黄色", keys: "7"),
            ShortcutItem(title: "标为绿色", keys: "8"),
            ShortcutItem(title: "标为蓝色", keys: "9")
        ]),
        ShortcutGroup(title: "审片辅助", items: reviewAssist),
        ShortcutGroup(title: "文件与撤销", items: [
            copy,
            ShortcutItem(title: "导入文件夹…", keys: "⌘O"),
            ShortcutItem(title: "导出", keys: "⌘E"),
            ShortcutItem(title: "撤销移入回收站", keys: "⌘Z"),
            ShortcutItem(title: "恢复所选照片（回收站内）", keys: "⌘Z")
        ])
    ] + slideshow

    private static let creationGroups: [ShortcutGroup] = [
        ShortcutGroup(title: "创作工程", items: [
            ShortcutItem(title: "打开工程…", keys: "⌘O"),
            ShortcutItem(title: "选择照片或文件夹…", keys: "⇧⌘O"),
            ShortcutItem(title: "保存工程", keys: "⌘S")
        ]),
        ShortcutGroup(title: "编辑", items: [
            ShortcutItem(title: "撤销", keys: "⌘Z"),
            ShortcutItem(title: "重做", keys: "⇧⌘Z")
        ]),
        ShortcutGroup(title: "审片辅助", items: reviewAssist)
    ]

    static func groups(creating: Bool) -> [ShortcutGroup] {
        creating ? creationGroups : browseGroups
    }
}
