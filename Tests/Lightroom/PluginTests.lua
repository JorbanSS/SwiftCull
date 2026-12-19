-- Run with Lua 5.1 from the repository root. Simulate SDK transactions, never open a real catalog.
local info = assert(loadfile('Resources/SwiftCull.lrplugin/Info.lua'))()
assert(info.LrForceInitPlugin == true, 'Lightroom defers init scripts unless forced or first used')
assert(info.LrInitPlugin == 'Init.lua' and info.LrLibraryMenuItems[1].file == 'Status.lua')
assert(assert(loadfile('Resources/SwiftCull.lrplugin/' .. info.LrLibraryMenuItems[1].file)))
-- Mirror Lightroom's require(): filenames include .lua and resolve inside this plug-in only.
local modules = {}
require = function(name)
    assert(name:match('%.lua$'), 'Lightroom require expects a .lua filename')
    if not modules[name] then
        local chunk = assert(loadfile('Resources/SwiftCull.lrplugin/' .. name))
        modules[name] = chunk()
    end
    return modules[name]
end
local sync = require 'Sync.lua'
local catalog = { writes = 0 }
local raw = { rating = 3, colorNameForLabel = 'blue', pickStatus = -1 }
local formatted = { location = '福州\t100%\nA', label = '自定义文本' }
local childFolder = { getPath=function() return '/test/子目录' end, getChildren=function() return {} end }
local rootFolder = { getPath=function() return '/test' end, getChildren=function() return { childFolder } end }
function catalog:getFolders() return { rootFolder } end
local photo = {}
local addedPhoto
function rootFolder:getPhotos(recursive) assert(recursive == false); if addedPhoto then return { photo, addedPhoto } end; return { photo } end
function childFolder:getPhotos() return {} end
function photo:getRawMetadata(key) assert(key == 'path'); return '/test/源.NEF' end
function photo:setRawMetadata(key, value)
    assert(catalog.inWrite)
    if key == 'location' then formatted.location = value else raw[key] = value end
end
function catalog:getTargetPhoto() return photo end
function catalog:getPath() return '/temporary/sample.lrcat' end
function catalog:findPhotoByPath(path)
    if path == '/test/源.NEF' then return photo end
    if path == '/test/新.JPG' then return addedPhoto end
end
function catalog:addPhoto(path)
    assert(catalog.inWrite)
    if path == '/test/新.JPG' then
        if not addedPhoto then addedPhoto = { getRawMetadata=function() return path end } end
        return addedPhoto
    end
    error('cannot import')
end
function catalog:batchGetRawMetadata(photos, keys)
    if keys[1] == 'path' then
        local result = { [photo] = { path='/test/源.NEF', isVirtualCopy=raw.isVirtualCopy } }
        if addedPhoto and (photos[1] == addedPhoto or photos[2] == addedPhoto) then result[addedPhoto] = { path='/test/新.JPG', isVirtualCopy=false } end
        return result
    end
    assert(#photos == 1 and photos[1] == photo and keys[3] == 'pickStatus')
    return { [photo] = raw }
end
function catalog:batchGetFormattedMetadata(photos, keys)
    assert(photos[1] == photo and keys[1] == 'location')
    return { [photo] = formatted }
end
function catalog:withWriteAccessDo(name, fn, options)
    assert(name == 'SwiftCull' and options.timeout > 0)
    self.inWrite = true
    fn()
    self.inWrite = false
    self.writes = self.writes + 1
    return 'executed'
end
-- Optional bridge mode runs the production Lua codec against a real Swift request.
if arg[1] then
    local input = assert(io.open(arg[1], 'rb'))
    local data = input:read('*a')
    input:close()
    function catalog:findPhotoByPath(path) if path:match('/源%%.NEF$') then return photo end end
    local output = assert(io.open(arg[2], 'wb'))
    assert(output:write(sync.exchange(catalog, data, function() return true end)))
    assert(output:close())
    return
end
local v2Token = '12345678-1234-1234-1234-123456789abc-f'
local function request(fields, token)
    return (token or v2Token) .. '\n0\t/test/源.NEF\t/test/源.JPG\t' .. fields .. '\n1\t\t/missing.jpg\t!4\t-\t-\t-\t-\t-\n'
end
local function active() return true end
local read = request('-\t-\t-\t-\t-\t-')
assert(sync.exchange(catalog, read, active) == v2Token .. '\tok\t/test/源.NEF\t/test%0A/test/子目录\n0\t=3\t=Blue\t=-1\t=福州%09100%25%0AA\t=\t=\n')
assert(sync.exchange(catalog, request('-\t-\t-\t-\t-\t-', 'ABC-123'), active) == 'ABC-123\tok\t/test/源.NEF\n0\t=3\t=Blue\t=-1\t=福州%09100%25%0AA\t=\t=\n')
assert(catalog.writes == 0)
local edit = request('!4\t!Red\t!1\t!新%09地址\t!24.1,-119.5\t!-24')
assert(not pcall(sync.exchange, catalog, edit, function() return false end))
assert(catalog.writes == 0)
local reply = sync.exchange(catalog, edit, active)
assert(raw.rating == 4 and raw.colorNameForLabel == 'red' and raw.pickStatus == 1)
assert(raw.gps.latitude == 24.1 and raw.gps.longitude == -119.5 and raw.gpsAltitude == -24)
assert(formatted.location == '新\t地址')
assert(sync.exchange(catalog, edit, active) == reply and catalog.writes == 1)
sync.exchange(catalog, request('?5\t?Purple\t?-1\t?old\t?2,3\t?40'), active)
assert(catalog.writes == 1, 'legacy ? modes must not write')
local cleared = sync.exchange(catalog, request('!0\t!\t!0\t!\t!\t!'), active)
assert(cleared:find('\n0\t=0\t=\t=0\t=\t=\t=\n', 1, true), 'empty replies must keep explicit cleared fields')
assert(not raw.rating and raw.colorNameForLabel == 'none' and raw.pickStatus == 0 and formatted.location == '' and formatted.label == '自定义文本')
assert(not raw.gps and not raw.gpsAltitude)
raw.rating, raw.pickStatus = 5, -1
raw.isVirtualCopy = true
assert(sync.exchange(catalog, edit, active) == v2Token .. '\tok\t/test/源.NEF\t/test%0A/test/子目录\n')
raw.isVirtualCopy = false
raw.colorNameForLabel, formatted.label = 'none', 'Custom'
assert(sync.exchange(catalog, read, active):find('=5\t=\t=-1', 1, true))

local inventoryToken = v2Token:sub(1, -3) .. '-af'
local function inventory() return sync.exchange(catalog, inventoryToken .. '\n', active) end
assert(inventory():find('manifest\t3\tadd\nF\t/test\nP\t源.NEF\nF\t/test/子目录\n', 1, true))
raw.isVirtualCopy = true
assert(inventory():find('manifest\t2\tadd\nF\t/test\nF\t/test/子目录\n', 1, true))
raw.isVirtualCopy = false
local original = catalog.getFolders
function catalog:getFolders() return nil end
assert(not pcall(inventory))
function catalog:getFolders() return {} end
assert(inventory():find('manifest\t0\tadd\n', 1, true))
catalog.getFolders = original
local writes = catalog.writes
local addReply = sync.exchange(catalog, inventoryToken .. '\nA\t/test/新.JPG\nA\t/test/不存在.JPG\nA\t/test/源.NEF\n', active)
assert(catalog.writes == writes + 1)
assert(addReply:find('manifest\t4\tadd\nF\t/test\nP\t源.NEF\nP\t新.JPG\nF\t/test/子目录\nA\t/test/新.JPG\tok\nA\t/test/不存在.JPG\tskip\nA\t/test/源.NEF\tok\n', 1, true))
assert(not pcall(sync.exchange, catalog, inventoryToken .. '\nA\trelative.jpg\n', active))

-- Load the actual init/shutdown scripts with an in-memory mailbox.
local files, loops, task = {}, 0, nil
local dir = '/temporary/Library/Application Support/SwiftCull/Lightroom/'
files[dir .. 'request.tsv'] = read
local statusMessage
local sdk = {
    LrTasks = { pcall=pcall, startAsyncTask=function(fn) task = fn end,
        sleep=function() loops = loops + 1; if loops == 2 then dofile('Resources/SwiftCull.lrplugin/Shutdown.lua') end end },
    LrFileUtils = { exists=function(p) return files[p] ~= nil end, readFile=function(p) return files[p] end,
        fileAttributes=function() return { fileModificationDate=123 } end,
        move=function(a,b) files[b], files[a] = files[a], nil; return true end },
    LrDate = { currentTime=function() return 123 end },
    LrPathUtils = { getStandardFilePath=function() return '/temporary' end },
    LrApplication = { activeCatalog=function() return catalog end },
    LrDialogs = { message=function(title, message) statusMessage = title .. ':' .. message end },
}
function import(module) return assert(sdk[module]) end
_PLUGIN = { enabled=true }
io.open = function(path)
    return { write=function(_, data) files[path] = data; return true end, close=function() return true end }
end
dofile('Resources/SwiftCull.lrplugin/Init.lua')
dofile('Resources/SwiftCull.lrplugin/Status.lua')
assert(statusMessage:find('/temporary/sample.lrcat', 1, true))
task()
assert(files[dir .. 'response.tsv'] == sync.exchange(catalog, read, active) and loops == 2)
print('SwiftCull Lua SDK simulation passed')
