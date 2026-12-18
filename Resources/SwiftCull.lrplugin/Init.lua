local Tasks = import 'LrTasks'
local Files = import 'LrFileUtils'
local Paths = import 'LrPathUtils'
local Date = import 'LrDate'
local Application = import 'LrApplication'
local sync = require 'Sync.lua'
local dir = Paths.getStandardFilePath('home') .. '/Library/Application Support/SwiftCull/Lightroom/'
local request, response = dir .. 'request.tsv', dir .. 'response.tsv'
local run = {}
_G.swiftCullRunning = run
local last

local function poll()
    if not _PLUGIN.enabled or not Files.exists(request) then return end
    local function fresh()
        local stamp = Files.fileAttributes(request).fileModificationDate
        return stamp and math.abs(Date.currentTime() - stamp) < 8
    end
    if not fresh() then return end
    local data = Files.readFile(request)
    local token = data:match('^([%x%-]+)')
    if not token or token == last then return end
    local catalog = Application.activeCatalog()
    local function current()
        return _G.swiftCullRunning == run and _PLUGIN.enabled and fresh()
            and Files.readFile(request):match('^([%x%-]+)') == token
            and Application.activeCatalog():getPath() == catalog:getPath()
    end
    local ok, reply = Tasks.pcall(sync.exchange, catalog, data, current)
    if not current() then return end
    if not ok then reply = token .. '\terror\t\n' end
    local temp = dir .. 'response.tmp'
    local file = assert(io.open(temp, 'wb'))
    local written = file:write(reply)
    assert(file:close())
    assert(written)
    if Files.exists(response) then Files.delete(response) end
    assert(Files.move(temp, response))
    last = token
end

Tasks.startAsyncTask(function()
    while _G.swiftCullRunning == run do
        Tasks.pcall(poll)
        Tasks.sleep(0.25)
    end
end)
