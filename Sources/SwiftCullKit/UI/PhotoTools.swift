import SwiftUI

/// Icon-only single/grid/two-up/four-up layout control shared by preview and export pages.
struct PhotoLayoutPicker: View {
    let library: Library

    private var canCompare: Bool {
        library.comparing || library.items.count >= 2 || library.marked.count >= 2
    }

    private var selection: Int {
        if library.comparing {
            return (library.comparison?.count ?? 2) <= 2 ? 2 : 3
        }
        return library.grid ? 1 : 0
    }

    var body: some View {
        Picker("预览方式", selection: Binding(
            get: { selection },
            set: { value in
                switch value {
                case 0:
                    if library.comparing { library.exitComparison() }
                    library.grid = false
                case 1:
                    library.grid = true
                case 2:
                    if library.comparing { library.setComparisonCount(2) }
                    else { library.compareSelection(count: 2) }
                default:
                    if library.comparing { library.setComparisonCount(4) }
                    else { library.compareSelection(count: 4) }
                }
            }
        )) {
            Label("单图", systemImage: "squares.below.rectangle").tag(0)
            Label("网格", systemImage: "square.grid.3x3").tag(1)
            if !library.inBin {
                Label("对比两张", systemImage: "rectangle.split.2x1").tag(2)
                    .disabled(!canCompare)
                Label("对比四张", systemImage: "square.grid.2x2").tag(3)
                    .disabled(!canCompare)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .labelsHidden()
        .fixedSize()
        .help(library.inBin ? "切换单图和网格" : "切换单图、网格、两张对比或四张对比")
        .accessibilityLabel("预览方式")
    }
}

/// Rotation and flip actions in their own toolbar group.
struct PhotoTransformTools: ToolbarContent {
    let library: Library

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            PhotoTransformControls(library: library)
        }
        .sharedBackgroundVisibility(.visible)
    }
}

private struct PhotoTransformControls: View {
    let library: Library

    var body: some View {
        Button("顺时针旋转", systemImage: "rotate.right") {
            library.transformCurrent(.rotate)
        }
        .help(library.selecting ? "顺时针旋转所选的 \(library.marked.count) 张照片" : "顺时针旋转 90°")
        .disabled(!library.canEditSelection)
        Button("水平翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
            library.transformCurrent(.horizontal)
        }
        .help(library.selecting ? "水平翻转所选的 \(library.marked.count) 张照片" : "水平翻转")
        .disabled(!library.canEditSelection)
        Button("竖直翻转", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
            library.transformCurrent(.vertical)
        }
        .help(library.selecting ? "竖直翻转所选的 \(library.marked.count) 张照片" : "竖直翻转")
        .disabled(!library.canEditSelection)
    }
}

/// Star rating in its own toolbar group, separate from the transform buttons.
struct PhotoRatingTools: ToolbarContent {
    let library: Library

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            PhotoRatingControl(library: library)
        }
        .sharedBackgroundVisibility(.visible)
    }
}

/// Keeps rating updates inside the toolbar item so the Top Bar contents keep stable identities.
private struct PhotoRatingControl: View {
    let library: Library

    var body: some View {
        let stars = library.editRating
        StarRating(stars: stars) { value in
            library.rate(stars == value ? 0 : value)
        }
        .help(library.selecting ? "为所选的 \(library.marked.count) 张照片评星，再点同一颗星清零" : "给当前照片评星，再点同一颗星清零")
        .disabled(!library.canEditSelection)
    }
}

/// Color label and flag menus for the current photo or marked selection.
struct PhotoMarkingTools: View {
    let library: Library

    var body: some View {
        ColorLabelToolbarMenu(library: library)
        FlagToolbarMenu(library: library)
    }
}

private struct ColorLabelToolbarMenu: View {
    let library: Library

    var body: some View {
        let label = library.editLabel
        return Menu {
            ForEach(PhotoColorLabel.allCases, id: \.self) { item in
                if let key = item.shortcutKey {
                    Button {
                        library.setLabel(item, for: library.labelTargets)
                    } label: {
                        Label(item.title, systemImage: label == item ? "checkmark.circle.fill" : "circle.fill")
                    }
                    .keyboardShortcut(KeyEquivalent(key), modifiers: [])
                } else {
                    Button {
                        library.setLabel(item, for: library.labelTargets)
                    } label: {
                        Label(item.title, systemImage: label == item ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            }
            Divider()
            Button("无标签") { library.setLabel(nil, for: library.labelTargets) }
                .disabled(!library.hasEditLabel)
        } label: {
            Label("颜色标签", systemImage: label == nil ? "circle.dashed" : "circle.fill")
                .foregroundStyle(label?.swatch ?? Color.secondary)
        }
        .help("设置颜色标签")
        .disabled(!library.canEditSelection)
    }
}

private struct FlagToolbarMenu: View {
    let library: Library

    var body: some View {
        let flag = library.editFlag
        return Menu {
            Button("标为选取") { library.setFlag(.picked, for: library.flagTargets) }
                .keyboardShortcut("p", modifiers: [])
            Button("标为排除") { library.setFlag(.rejected, for: library.flagTargets) }
                .keyboardShortcut("x", modifiers: [])
            Divider()
            Button("取消旗标") { library.setFlag(.unflagged, for: library.flagTargets) }
                .keyboardShortcut("u", modifiers: [])
                .disabled(!library.hasEditFlag)
        } label: {
            Label("旗标", systemImage: flag == nil ? "flag"
                  : (flag == .picked ? "flag.fill" : "flag.slash.fill"))
                .foregroundStyle(flag == .picked ? Color.green : (flag == .rejected ? Color.red : Color.secondary))
        }
        .help("设置 Lightroom 兼容旗标（xmpDM:pick）")
        .disabled(!library.canEditSelection)
    }
}
