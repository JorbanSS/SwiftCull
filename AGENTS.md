# AGENTS.md — SwiftCull 开发必读

本文件是 agent 在本仓库工作的必读约定。

## 每次改完代码的固定流程

1. 运行测试：`swift test`（首次需要 ExifTool 时先执行 `Scripts/prepare.sh`，它会下载并校验 `.build/vendor/Image-ExifTool-13.68`）。
2. 必须重新打包应用：执行 `Scripts/build.sh`。
   - 输出位置固定为：`dist/SwiftCull.app`（仓库根目录下的 `dist/`，已在 `.gitignore` 中忽略）。
   - 打包脚本会执行 `Scripts/prepare.sh`、release 构建、复制 Markdown 文档、通过 `Scripts/stage-exiftool.sh` 裁剪打包 ExifTool、生成图标并 `codesign --verify --strict`。
   - 每次构建完成后，必须在交付说明中明确报告 App 的绝对路径（`<仓库根目录>/dist/SwiftCull.app`）；构建 DMG 时也报告 DMG 的绝对路径。
3. **不要在普通功能分支上修改版本号或 `CHANGELOG.md`**；只有当改动合并到 `main` 时，才需要递增 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 和 `CFBundleVersion`，并向 `CHANGELOG.md` 写入本次更新内容。

## 文档与打包约定

- `README.md` 只写项目定位和覆盖全部功能的概览，不写详细操作步骤和快捷键表；不保留 `docs/` 目录。
- 应用内「设置 → 关于」的文档只保留 Markdown：打包时复制 `CHANGELOG.md`、`PRIVACY.md`、`THIRD_PARTY_NOTICES.md`、`LICENSE`（作为 `LICENSE.md`），不再生成 PDF 或 txt。
- 文档预览使用应用内系统 Quick Look 面板（`Sources/SwiftCull/UI/DocumentPreview.swift` + `Preferences.swift`），不要改回预览.app 打开 `.md`。
- ExifTool 完整分发保留在 `.build/vendor/Image-ExifTool-13.68/`，不要修改该目录；测试使用完整版。打包时由 `Scripts/stage-exiftool.sh` 复制到临时目录并剔除文档、语言包、字符集、未使用的地理和写入插件；修改裁剪规则后必须跑完整测试并验证代表性格式读取。

## 状态与文件操作

- `Library` 在主线程协调图库。视图只保存焦点、手势和临时展示状态。菜单、工具栏、快捷键和手势共用同一操作入口与可用条件，入口在执行时再校验目标。
- 明确作用范围。当前文件夹用 `photos`，全图库用 `allPhotos`，筛选与跨目录多选按 `currentResults` 和 `marked` 的交集。对比面板显式传入可见照片，禁止隐式操作背后的 `selected`。
- 文件读取、解码、ExifTool 和全库计算移出主线程。异步结果发布前检查任务取消、扫描代次或字段版本。批量操作避免逐项扫描图库，SwiftUI `body` 中避免磁盘访问。
- 新增或修改自定义类别、智能文件夹规则、阈值等需要全库重算的操作，必须放到后台任务执行并检查取消与请求代次，禁止在主线程同步计算导致界面卡顿。
- 星级、颜色标签、旗标、地址、GPS、收藏夹、自定义类别和浏览状态等编辑数据保存在 `Edits.sqlite` 的 `EditStore`；应用不读写 XMP 侧车，也不修改原片。启动时备份到 `Application Support/SwiftCull/Backups/`。移动或恢复后核对当前集合、全库集合、回收站、索引、缓存和看板。
- ExifTool 只用于读取原片内嵌元数据（拍摄参数、时间与 GPS），不用于写入；`SidecarStore` 仅用于回收站随照片组移动已有侧车文件。
- 以实际完成事件记录导出和分享。取消、部分失败和重复回调分别测试。文件操作测试使用临时图库，禁止使用用户图库。

## macOS 交互与文案

- 优先使用系统 `Button`、`Toggle`、`Picker`、`Form` 和工具栏。使用语义字体、系统颜色和默认间距。全局操作与单张照片操作分区，浮层不得遮住其他可点击目标。
- 检查 680 × 490 和 1220 × 820 两种内容尺寸、侧栏开合、键盘焦点及快捷键。图标按钮提供可访问名称，状态不能只靠颜色表达。涉及动画时检查“减少动态效果”。
- 按钮写操作及必要对象。需要继续选择时用“…”。区分“移入回收站”和“彻底删除”。同一信息只显示一次。保留影响范围、不可恢复后果、隐私和下一步，删去口号、重复副标题、装饰性徽章和实现细节。
- 加载、空结果和失败互斥。保留退出或清除入口。修改相关流程时复查取消、并发重复提交、失败回滚、退出与清除入口等边界场景，并在交付时说明实测范围和未验证项。
- 后台工作优先使用 `Sources/SwiftCull/BackgroundTask.swift` 中的 `BackgroundTask` / `DebouncedTask`；后台进度统一通过 `BackgroundActivity` 上报并由 `ActivityStatus` 显示；`.swift` 文件超过约 1000 行时按职责拆分到扩展文件。

## 主窗口顶栏

所有页面共用一条窗口顶栏，常驻全部页面 Tab，并在同一栏显示当前页面或正在编辑的作品名称、返回按钮（有上一级时）和当前页面的关键操作。窄窗口优先保留 Tab、名称、返回和主操作，把次要操作收进更多菜单。页面内容区不再重复放置标题栏或导航栏。

- 返回按钮只在子页面出现。存在左侧栏开关时，返回按钮紧贴开关左侧，两者共用同一个工具栏分组；没有左侧栏开关时，返回按钮位于左侧操作区最右端，独立成组。

## 后台任务状态

- 后台任务统一使用 `BackgroundActivity` 和 `ActivityJobRow`（`JobStatus`）。每项第一行左侧显示任务标题，右侧显示实际进度（照片张数、文件数、大小、百分比或当前阶段）；第二行显示系统线性进度条，右侧排列可用的暂停、停止或取消功能按钮。未知总量时显示不确定进度。避免重复展示同一进度。
- 顶栏统一提供后台任务入口，多个任务同时运行时逐项展示，并提供批量暂停和取消操作；按钮只对应任务实际支持的控制行为。其他页面的任务详情复用同一组件。

## 开发技能（Skills）

技能目录：`/Users/jorbans/.agents/skills/`。按任务分支读取对应 `SKILL.md`，遵循其流程与输出要求；技能与本仓库约定冲突时以本仓库为准（SwiftPM 工程、macOS 27 目标、视图使用 `@ViewState`、中文界面文案、交付前运行 `swift test` 与 `Scripts/build.sh`）。

- 写或改 SwiftUI 视图、拆分长 `body`、调整状态归属：`swiftui-pro`、`swiftui-view-refactor`、`swiftui-ui-patterns`。
- 排查掉帧、频繁刷新、主线程耗时或布局抖动：`swiftui-performance-audit`。
- 审查 VoiceOver、键盘导航、焦点与读屏顺序：SwiftUI 视图用 `swiftui-accessibility-auditor`，AppKit / `NSViewRepresentable` 用 `appkit-accessibility-auditor`。
- 添加或审查 Liquid Glass 按钮、表面、工具栏与底部栏：`swiftui-liquid-glass`。
- 修改架构、跨页面状态或模块边界：`swift-architecture-skill`。
- 编写或审查 `async`/`await`、actor、取消与后台任务：`swift-concurrency-pro`。
- 编写或审查 Swift Testing 测试：`swift-testing-pro`。
- 设计 macOS 界面、文案、配色与可访问性：`apple-design`。
- 整理当前改动、检查复用与简化：`review-and-simplify-changes`。

## 环境注意

- 本机是 CommandLineTools SDK，独立 SwiftUI 宏插件缺失：SwiftUI 视图中**不要用 `@State`**，统一用项目自定义的 `@ViewState`（`Sources/SwiftCull/UI/ViewState.swift`）。
- 测试依赖 ExifTool 可执行文件，路径为 `.build/vendor/Image-ExifTool-13.68/exiftool`；缺失时运行 `Scripts/prepare.sh`。
- `dist/` 是打包产物，不要提交到 git。

## 界面规范

- 界面中的快捷键提示统一使用系统语义次要色（较暗）并靠右对齐，参考 macOS 菜单项右侧快捷键样式；不要把快捷键用括号内嵌在标签文字中，也不要使用高亮色。需要显示快捷键的菜单项优先使用 `.keyboardShortcut`，由系统按原生样式右对齐并淡化显示；静态快捷键提示列表使用 `ShortcutRow` / `ShortcutHint`（`Sources/SwiftCull/UI/ShortcutHint.swift`）。工具提示中不要内嵌快捷键符号。
- 快捷键清单只有单一来源：新增或修改任何键盘快捷键时，必须同步更新 `ShortcutCatalog`（`Sources/SwiftCull/UI/ShortcutCatalog.swift`），顶栏眼睛菜单「显示所有快捷键…」弹窗与欢迎页提示均从该清单生成，不要在视图中另外硬编码快捷键列表。
- 「全选」按钮只在已经进入多选模式后显示；未进入多选时只显示「多选」入口。
- 滑杆只有在确实只有少量档位时才使用带刻度/步进的 `Slider`；档位较多时不要用 `step` 或绘制刻度（macOS 26 会自动在滑杆下显示密集刻度点），改为无刻度 `Slider` 并在绑定中手动取整以保持步进。

## 包结构与 Agent 接口

- SwiftPM 两目标：`SwiftCullKit`（库：全部业务核心与 UI）、`SwiftCull`（唯一可执行入口：按进程名 `swiftcull` 或参数 `--cli` 调用 `SwiftCullEntry.runCLI()`，否则调用 `SwiftCullEntry.runApp()`）。不要新增独立 CLI 目标或复制第二份可执行文件。
- 命令行与 MCP Server 共用 `Sources/SwiftCullKit/Agent/AgentTools.swift` 的工具目录（参数 schema、描述、处理器）。新增或修改工具必须同步 CLI 帮助、MCP `tools/list` 与 `Tests/SwiftCullTests/AgentTests.swift`，不要在两边各写一份。
- Agent 接口通过 `AgentLibrary` / `AgentService` 直接读取 `Edits.sqlite`、`Workspace`、`MetadataCacheStore`、`SearchIndexStore`，不复用 `Library`（`@MainActor` 且依赖 AppKit）。元数据合并规则必须与 `Library+Metadata.swift` 保持一致。
- 设置 → 自动化（`UI/AgentPreferencesView.swift`）读写共享偏好 `AgentPreferences`（图库支持目录的 `AgentSettings.json`）：`mcpEnabled` 控制 `swiftcull mcp` 是否允许启动（默认关闭，关闭时 CLI 报错并退出）；`allowWrites` 控制写入工具（默认关闭，优先级为 `--allow-writes` > `SWIFTCULL_ALLOW_WRITES` > 共享开关）。写操作只改 `Edits.sqlite` 与收藏夹表，不修改原片、不写 XMP，也不提供系统回收站或彻底删除。写入响应需提示运行中的 App 要重启或重新扫描后才能看到改动。
- 命令行工具与 App 共用 `SwiftCull.app/Contents/MacOS/SwiftCull`，`SwiftCull.app/Contents/Helpers/swiftcull` 是指向它的相对符号链接；`AgentCLIInstaller` 在 `/usr/local/bin/swiftcull` 创建或移除符号链接，由设置页的一键安装/卸载按钮调用。不要再在 `dist/` 额外产出独立可执行文件或复制第二份 CLI 二进制。
- 路径解析不依赖 `Bundle.main` 的进程身份：`Workspace.appDirectory` 对非 `.app` 进程固定为 `SwiftCull`；`PhotoMetadata.executable` 按 `SWIFTCULL_EXIFTOOL` → App 包内资源（含经 `/usr/local/bin` 符号链接启动的 `Contents/Helpers/swiftcull`）→ 可执行文件旁的 `SwiftCull.app` → `.build/vendor/Image-ExifTool-13.68/exiftool` 顺序解析。
- `Scripts/build.sh` 产出 `dist/SwiftCull.app`（`Contents/Helpers/swiftcull` 为指向主可执行文件的相对符号链接）。
