local Dialogs = import 'LrDialogs'
local Application = import 'LrApplication'

local catalog = Application.activeCatalog()
local running = _G.swiftCullRunning ~= nil
local message = running
    and ('SwiftCull 双向同步正在运行。\n\n当前目录：' .. catalog:getPath() .. '\n请保持 SwiftCull 与 Lightroom Classic 同时打开。')
    or 'SwiftCull 同步服务尚未启动。请在增效工具管理器中重新载入 SwiftCull。'
Dialogs.message('SwiftCull 双向同步', message)
