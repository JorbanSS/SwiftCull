-- Fixed columns, UTF-8 with percent-escaped delimiters. Never execute data from SwiftCull.
local sync = {}
local colors = { red='Red', yellow='Yellow', green='Green', blue='Blue', purple='Purple', none='' }
local keys = { 'rating', 'colorNameForLabel', 'pickStatus', 'location', 'gps', 'gpsAltitude' }
local folderCache, folderPolls = nil, 0
local rawKeys = { 'rating', 'colorNameForLabel', 'pickStatus', 'gps', 'gpsAltitude', 'isVirtualCopy' }
local function escape(s)
    return (s:gsub('[%%\r\n\t]', function(c) return string.format('%%%02X', string.byte(c)) end))
end
local function decode(s)
    return (s:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end))
end
local function coordinate(value)
    local x, y = value:match('^([^,]+),([^,]+)$')
    x, y = tonumber(x), tonumber(y)
    assert(x and y and math.abs(x) <= 90 and math.abs(y) <= 180)
    return { latitude=x, longitude=y }
end
local function set(photo, index, value)
    local key = keys[index]
    if index == 1 or index == 3 then
        value = assert(tonumber(value))
        assert(value % 1 == 0 and ((index == 1 and value >= 0 and value <= 5) or
            (index == 3 and value >= -1 and value <= 1)))
        if index == 1 and value == 0 then value = nil end
    elseif index == 2 then
        value = value == '' and 'none' or value:lower()
        assert(colors[value])
    elseif index == 5 then
        value = value ~= '' and coordinate(value) or nil
    elseif index == 6 then
        value = value ~= '' and assert(tonumber(value)) or nil
    end
    photo:setRawMetadata(key, value)
end

local function folders(catalog)
    folderPolls = folderPolls + 1
    if folderCache and folderPolls % 15 ~= 0 then return folderCache end
    local paths, seen = {}, {}
    local function walk(items)
        for _, folder in ipairs(items or {}) do
            local path = folder:getPath()
            if type(path) == 'string' and path ~= '' and not seen[path] then
                seen[path] = true
                paths[#paths + 1] = path
                walk(folder:getChildren())
            end
        end
    end
    walk(catalog:getFolders())
    table.sort(paths)
    folderCache = escape(table.concat(paths, '\n'))
    return folderCache
end

local function snapshot(catalog, photos)
    local rows = {}
    if #photos == 0 then return rows end
    local raw = catalog:batchGetRawMetadata(photos, rawKeys)
    local formatted = catalog:batchGetFormattedMetadata(photos, { 'location' })
    for _, photo in ipairs(photos) do
        local r, f = raw[photo], formatted[photo]
        if r and f and not r.isVirtualCopy then
            local label = colors[r.colorNameForLabel or 'none'] or ''
            local gps = r.gps and (tostring(r.gps.latitude) .. ',' .. tostring(r.gps.longitude)) or ''
            rows[photo] = { tostring(r.rating or 0), label, tostring(r.pickStatus or 0),
                f.location or '', gps, tostring(r.gpsAltitude or '') }
        end
    end
    return rows
end

function sync.exchange(catalog, data, current)
    local lines = data:gmatch('[^\n]+')
    local token = lines()
    local withFolders = token and #token == 38 and token:sub(-2) == '-f'
    local photos, requests = {}, {}
    for line in lines do
        local columns = {}
        for s in (line .. '\t'):gmatch('([^\t]*)\t') do columns[#columns+1] = s end
        assert(#columns == 9 and columns[1]:match('^%d+$'))
        local raw, preview = decode(columns[2]), decode(columns[3])
        local photo = raw ~= '' and catalog:findPhotoByPath(raw) or catalog:findPhotoByPath(preview)
        if photo and not requests[photo] then
            photos[#photos+1] = photo
            requests[photo] = columns
        end
    end
    local rows = snapshot(catalog, photos)
    local changes = {}
    for photo, values in pairs(rows) do
        for i = 1, #keys do
            local cell = requests[photo][i+3]
            local mode, value = cell:sub(1,1), decode(cell:sub(2))
            -- Legacy XMP can seed missing values, but never replace existing catalog data.
            local empty = values[i] == '' or ((i == 1 or i == 3) and values[i] == '0')
            if (mode == '!' or (mode == '?' and empty)) and values[i] ~= value then
                changes[#changes+1] = { photo, i, value }
            end
        end
    end
    if #changes > 0 then
        assert(current())
        local status = catalog:withWriteAccessDo('SwiftCull', function()
            assert(current())
            for _, change in ipairs(changes) do set(change[1], change[2], change[3]) end
        end, { timeout=2 })
        assert(status == 'executed')
        rows = snapshot(catalog, photos)
    end
    local active = catalog:getTargetPhoto()
    local path = active and active:getRawMetadata('path') or ''
    local header = token .. '\tok\t' .. escape(path)
    if withFolders then header = header .. '\t' .. folders(catalog) end
    local reply = { header }
    for photo, values in pairs(rows) do
        local columns = { requests[photo][1] }
        for i = 1, #keys do columns[#columns+1] = values[i] and ('=' .. escape(values[i])) or '-' end
        reply[#reply+1] = table.concat(columns, '\t')
    end
    return table.concat(reply, '\n') .. '\n'
end
return sync
