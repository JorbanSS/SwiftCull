# AGENTS.md — SwiftCull 开发必读

本文件是 agent 在本仓库工作的必读约定。

## 每次改完代码的固定流程

1. 运行测试：`swift test`（首次需要 ExifTool 时先执行 `Scripts/prepare.sh`，它会下载并校验 `.build/vendor/Image-ExifTool-13.68`）。
2. 必须重新打包应用：执行 `Scripts/build.sh`。
   - 输出位置固定为：`dist/SwiftCull.app`（仓库根目录下的 `dist/`，已在 `.gitignore` 中忽略）。
   - 打包脚本会执行 `Scripts/prepare.sh`、release 构建、复制 ExifTool、生成图标并 `codesign --verify --strict`。
   - 打包完成后向用户报告产物路径：`dist/SwiftCull.app`。
3. **不要在普通功能分支上修改版本号或 `CHANGELOG.md`**；只有当改动合并到 `main` 时，才需要递增 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 和 `CFBundleVersion`，并向 `CHANGELOG.md` 写入本次更新内容。

## 主窗口顶栏

所有页面共用一条窗口顶栏，常驻全部页面 Tab，并在同一栏显示当前页面或正在编辑的作品名称、返回按钮（有上一级时）和当前页面的关键操作。窄窗口优先保留 Tab、名称、返回和主操作，把次要操作收进更多菜单。页面内容区不再重复放置标题栏或导航栏。

## 环境注意

- 本机是 CommandLineTools SDK，独立 SwiftUI 宏插件缺失：SwiftUI 视图中**不要用 `@State`**，统一用项目自定义的 `@ViewState`（`Sources/SwiftCull/UI/ViewState.swift`）。
- 测试依赖 ExifTool 可执行文件，路径为 `.build/vendor/Image-ExifTool-13.68/exiftool`；缺失时运行 `Scripts/prepare.sh`。
- `dist/` 是打包产物，不要提交到 git。
