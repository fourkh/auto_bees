local component = require("component")

local CONFIG_PATH = "/etc/gtnh-bees.cfg"

local function copy(value, seen)
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end
    local out = {}
    seen[value] = out
    for key, item in pairs(value) do
        out[copy(key, seen)] = copy(item, seen)
    end
    return out
end

local function merge(defaults, existing)
    local out = copy(defaults or {})
    for key, value in pairs(existing or {}) do
        if type(value) == "table" and type(out[key]) == "table" then
            out[key] = merge(out[key], value)
        else
            out[key] = copy(value)
        end
    end
    return out
end

local function read_existing(path)
    local handle = io.open(path, "r")
    if not handle then return nil end
    local text = handle:read("*a")
    handle:close()
    if not text or text == "" then return nil end
    local loader, load_err
    if load then
        loader, load_err = load(text, "@" .. path)
    elseif loadstring then
        loader, load_err = loadstring(text)
    end
    if not loader then
        print("Warning: existing config cannot be parsed: " .. tostring(load_err))
        return nil
    end
    local ok, data = pcall(loader)
    if not ok or type(data) ~= "table" then
        print("Warning: existing config evaluation failed: " .. tostring(data))
        return nil
    end
    return data
end

local function quote(value)
    return string.format("%q", tostring(value))
end

local function is_array(value)
    if type(value) ~= "table" then return false end
    local count, maximum = 0, 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            return false
        end
        count = count + 1
        if key > maximum then maximum = key end
    end
    return count > 0 and count == maximum
end

local function serialize_number(value)
    if value ~= value or value == math.huge or value == -math.huge then
        error("configuration contains a non-finite number")
    end
    if value == math.floor(value) then
        return string.format("%d", value)
    end
    return tostring(value)
end

local function serialize(value, depth)
    depth = depth or 0
    local kind = type(value)
    if kind == "string" then return quote(value) end
    if kind == "number" then return serialize_number(value) end
    if kind == "boolean" then return tostring(value) end
    if kind ~= "table" then
        error("configuration contains unsupported value type " .. kind)
    end
    local indent = string.rep("    ", depth)
    local child_indent = string.rep("    ", depth + 1)
    if is_array(value) then
        local parts = {}
        for index = 1, #value do
            parts[index] = serialize(value[index], depth + 1)
        end
        return "{ " .. table.concat(parts, ", ") .. " }"
    end
    local keys = {}
    for key in pairs(value) do
        if type(key) ~= "string" and type(key) ~= "number" then
            error("configuration contains unsupported key type " .. type(key))
        end
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    if #keys == 0 then return "{}" end
    local lines = {}
    for _, key in ipairs(keys) do
        local rendered_key
        if type(key) == "string" and key:match("^[%a_][%w_]*$") then
            rendered_key = key
        elseif type(key) == "string" then
            rendered_key = "[" .. quote(key) .. "]"
        else
            rendered_key = "[" .. serialize_number(key) .. "]"
        end
        lines[#lines + 1] = child_indent .. rendered_key .. " = " .. serialize(value[key], depth + 1) .. ","
    end
    return "{\n" .. table.concat(lines, "\n") .. "\n" .. indent .. "}"
end

local function side_name(transposer, side)
    local ok, name = pcall(transposer.getInventoryName, side)
    if ok and name then return tostring(name) end
    return nil
end

local function is_chest_name(name)
    if not name then return false end
    local lower = name:lower()
    return lower:find("chest", 1, true) ~= nil
        or lower:find("crate", 1, true) ~= nil
        or lower:find("drawer", 1, true) ~= nil
end

-- Проверяем, что в слоте именно пчела. Транспозер в GTNH может отдавать
-- готовый individual, а может только имя предмета Forestry:bee*GE.
local function is_bee_stack(stack)
    if type(stack) ~= "table" then return false end
    if type(stack.individual) == "table" then
        local kind = stack.individual.type
        if kind == nil or tostring(kind):lower() == "bee" then return true end
    end
    if stack.type == "bee" then return true end
    local name = type(stack.name) == "string" and stack.name:lower() or ""
    if name == "" then return false end
    if name:find("beecomb", 1, true) or name:find("beelarva", 1, true)
        or name:find("beepollen", 1, true) or name:find("beef", 1, true) then
        return false
    end
    local caste = name:find("drone", 1, true) or name:find("princess", 1, true)
        or name:find("queen", 1, true)
    return name:find("beedrone", 1, true) ~= nil
        or name:find("beeprincess", 1, true) ~= nil
        or name:find("beequeen", 1, true) ~= nil
        or (name:find("bee", 1, true) ~= nil and caste ~= nil)
end

-- 1. Transposer
local transposerAddr = component.list("transposer")()
if not transposerAddr then error("Transposer not found.") end
local transposer = component.proxy(transposerAddr)

-- 2. Genetics / apiary component
local apiaryAddr
for addr in component.list() do
    local proxy = component.proxy(addr)
    if proxy and proxy.getBeeBreedingData ~= nil then
        apiaryAddr = addr
        break
    end
end
if not apiaryAddr then error("Component with getBeeBreedingData not found.") end

-- 3. Forestry Analyzer component
local analyzerAddr = component.list("forestry_analyzer")()
if not analyzerAddr then
    for addr in component.list() do
        local proxy = component.proxy(addr)
        if proxy and proxy.getIndividualOnDisplay ~= nil then
            analyzerAddr = addr
            break
        end
    end
end
if not analyzerAddr then
    error("Component forestry_analyzer not found! Check Adapter on Analyzer.")
end

-- 4. Existing config: берём из него только ручные настройки, но не геометрию
--    железа (адреса, стороны и слоты определяются заново по текущему сетапу).
local existing = read_existing(CONFIG_PATH) or {}
local existing_roles = type(existing.roles) == "table" and existing.roles or {}
local existing_breeder = type(existing_roles.breeder) == "table"
    and existing_roles.breeder or {}

-- 5. Detect transposer sides
local inventory_names = {}
local chestSides = {}
local alvearySide, scannerSide

for side = 0, 5 do
    local name = side_name(transposer, side)
    if name then
        inventory_names[side] = name
        local lower = name:lower()
        print("Side " .. side .. ": " .. name)
        if lower:find("alveary", 1, true) then
            alvearySide = alvearySide or side
        elseif lower:find("tile.for.core", 1, true) or lower:find("analyzer", 1, true) then
            scannerSide = scannerSide or side
        elseif lower:find("apiculture", 1, true) or is_chest_name(name) then
            chestSides[#chestSides + 1] = side
        end
    end
end

if not alvearySide then error("alveary (breeder) not found.") end
if not scannerSide then error("tile.for.core (scanner) not found.") end
if #chestSides == 0 then error("No chest inventories found on transposer sides.") end

-- Все три склада могут быть одинаковыми tile.CompressedChest, поэтому
-- главный bee_storage ищем по содержимому: у него в последнем слоте
-- (reserved_slot) лежит шаблонная пчела. Пустые/вспомогательные сундуки
-- затем уходят в recovery и overflow_storage.
local chestCandidates = {}
for _, side in ipairs(chestSides) do
    local name = inventory_names[side]
    local ok_size, size = pcall(transposer.getInventorySize, side)
    if ok_size and type(size) == "number" and size >= 1 and size == math.floor(size) then
        local ok_stack, last_stack = pcall(transposer.getStackInSlot, side, size)
        local lower = name:lower()
        chestCandidates[#chestCandidates + 1] = {
            side = side,
            name = name,
            lower = lower,
            size = size,
            apiculture = lower:find("apiculture", 1, true) ~= nil,
            last_slot_bee = ok_stack and is_bee_stack(last_stack),
        }
    else
        print("Warning: cannot read inventory size for side " .. tostring(side)
            .. " (" .. tostring(name) .. ")")
    end
end
if #chestCandidates == 0 then
    error("No usable chest inventory found on transposer sides.")
end

local beeStorage = nil

-- 1. Отдельный Apiarist's Chest, если он есть.
for _, candidate in ipairs(chestCandidates) do
    if candidate.apiculture then
        if not beeStorage or (candidate.last_slot_bee and not beeStorage.last_slot_bee) then
            beeStorage = candidate
        end
    end
end

-- 2. Иначе — сундук с шаблонной пчелой в последнем слоте.
if not beeStorage then
    for _, candidate in ipairs(chestCandidates) do
        if candidate.last_slot_bee then
            beeStorage = candidate
            break
        end
    end
end

-- 3. Если в последнем слоте шаблона нет, ищем пчёл в любом слоте и
--    выбираем сундук с наибольшим числом занятых пчёлами слотов.
if not beeStorage then
    local bestCount = 0
    for _, candidate in ipairs(chestCandidates) do
        local beeCount = 0
        for slot = candidate.size, 1, -1 do
            local ok_stack, stack = pcall(transposer.getStackInSlot, candidate.side, slot)
            if ok_stack and is_bee_stack(stack) then beeCount = beeCount + 1 end
        end
        candidate.bee_count = beeCount
        if beeCount > bestCount then
            bestCount = beeCount
            beeStorage = candidate
        end
    end
end

-- 4. Совсем пустой сетап: берём первый подходящий сундук (по номеру стороны).
if not beeStorage then
    beeStorage = chestCandidates[1]
    print("Warning: no bee stack found in any chest; using first chest side "
        .. tostring(beeStorage.side))
end

local chestSide = beeStorage.side
local chestSize = beeStorage.size
print("Selected bee_storage: side " .. tostring(chestSide) .. " (" .. tostring(beeStorage.name)
    .. ", " .. tostring(chestSize) .. " slots"
    .. (beeStorage.last_slot_bee and ", template bee in last slot" or "") .. ")")

local used = { [chestSide] = true, [alvearySide] = true, [scannerSide] = true }

-- Лишние сундуки определяем заново: первый свободный — recovery,
-- второй — overflow_storage. Старые side из конфига не используем,
-- потому что после переноса/перестановки сетапа они уже не актуальны.
local remainingChests = {}
for _, candidate in ipairs(chestCandidates) do
    if not used[candidate.side] then
        remainingChests[#remainingChests + 1] = candidate.side
    end
end

local recoverySide = table.remove(remainingChests, 1)
local overflowSide = table.remove(remainingChests, 1)
if not recoverySide then
    error("No second chest found for recovery (bee_storage is side "
        .. tostring(chestSide) .. ").")
end
used[recoverySide] = true
if overflowSide then
    used[overflowSide] = true
else
    -- Отдельного сундука под overflow нет: оставляем заглушку на свободной
    -- стороне (обычно side 0), чтобы её можно было поправить вручную.
    for side = 0, 5 do
        if not used[side] then
            overflowSide = side
            used[side] = true
            break
        end
    end
    if overflowSide then
        print("Warning: separate overflow chest not detected; using placeholder side "
            .. tostring(overflowSide))
    else
        print("Warning: separate overflow chest not detected and no free transposer side for placeholder")
    end
end
if #remainingChests > 0 then
    print("Warning: extra chests on unused sides: " .. table.concat(remainingChests, ", "))
end

-- 6. Climate: читаем текущий климат с компонента (если он доступен),
--    иначе берём значение из старого конфига, иначе Normal/Normal.
local detected_temperature, detected_humidity, climateAddr
local climate_candidates = {}
for addr, component_type in component.list() do
    local kind = tostring(component_type or ""):lower()
    if kind:find("alveary", 1, true) or kind:find("forestry", 1, true) then
        table.insert(climate_candidates, 1, addr)
    else
        climate_candidates[#climate_candidates + 1] = addr
    end
end
for _, addr in ipairs(climate_candidates) do
    local ok_proxy, proxy = pcall(component.proxy, addr)
    if ok_proxy and proxy then
        local ok_methods = pcall(function()
            return proxy.getTemperature ~= nil and proxy.getHumidity ~= nil
        end)
        if ok_methods then
            local ok_t, temperature = pcall(proxy.getTemperature)
            local ok_h, humidity = pcall(proxy.getHumidity)
            if ok_t and type(temperature) == "string" and temperature ~= ""
                and ok_h and type(humidity) == "string" and humidity ~= "" then
                detected_temperature, detected_humidity = temperature, humidity
                climateAddr = addr
                break
            end
        end
    end
end

local existingClimate = type(existing_breeder.climate) == "table" and existing_breeder.climate or {}
local climate = {
    temperature = detected_temperature
        or (type(existingClimate.temperature) == "string" and existingClimate.temperature ~= ""
            and existingClimate.temperature or "Normal"),
    humidity = detected_humidity
        or (type(existingClimate.humidity) == "string" and existingClimate.humidity ~= ""
            and existingClimate.humidity or "Normal")
}

-- 7. caste_items (ручные соответствия сохраняем, недостающие ищем в сундуке и добавляем defaults)
local casteItems = copy(type(existing_roles.bee_storage) == "table"
    and type(existing_roles.bee_storage.caste_items) == "table"
    and existing_roles.bee_storage.caste_items or {})
local represented = {}
for _, caste in pairs(casteItems) do
    if type(caste) == "string" then represented[caste] = true end
end

local function classify(name)
    local lower = tostring(name):lower()
    if lower:find("princess", 1, true) then return "princess" end
    if lower:find("drone", 1, true) then return "drone" end
    if lower:find("queen", 1, true) then return "queen" end
    return nil
end

if chestSize then
    for slot = 1, chestSize do
        local ok, item = pcall(transposer.getStackInSlot, chestSide, slot)
        if ok and item and item.name then
            local caste = classify(item.name)
            if caste and not represented[caste] then
                casteItems[item.name] = caste
                represented[caste] = true
            end
        end
    end
end

local defaults = {
    princess = "Forestry:beePrincessGE",
    drone = "Forestry:beeDroneGE",
    queen = "Forestry:beeQueenGE",
}
for caste, name in pairs(defaults) do
    if not represented[caste] then
        casteItems[name] = caste
        represented[caste] = true
    end
end

-- 8. Build final configuration:
--    ручные настройки (limits и т.п.) сохраняем, но все адреса, стороны,
--    размеры и слоты текущего железа прописываем заново.
local config = copy(existing)
config.archive_size = config.archive_size or 32
config.complete_imprint = config.complete_imprint or "all"
config.driver_module = config.driver_module or "gtnh_bees.official_driver"

local default_limits = {
    breeding = 8192,
    archive = 256,
    scanning = 600,
    conversion = 8192,
    conversion_generations = 8,
    imprint = 8192,
    mutation_generations = 8,
    transfer = 8,
    robot_attempts = 3,
    robot_timeout = 8,
}
config.limits = merge(default_limits, type(config.limits) == "table" and config.limits or {})

-- Старые роли сохраняем только как основу для ручных полей;
-- все аппаратные роли ниже пересобираются с нуля.
local roles = copy(type(existing.roles) == "table" and existing.roles or {})
config.roles = roles

local bee_storage = type(roles.bee_storage) == "table" and roles.bee_storage or {}
bee_storage.address = transposerAddr
bee_storage.side = chestSide
bee_storage.reserved_slot = chestSize
bee_storage.caste_items = casteItems
roles.bee_storage = bee_storage

local breeder = type(roles.breeder) == "table" and roles.breeder or {}
breeder.address = transposerAddr
breeder.side = alvearySide
breeder.princess_slot = breeder.princess_slot or 1
breeder.drone_slot = breeder.drone_slot or 2
if type(breeder.output_slots) ~= "table" or #breeder.output_slots == 0 then
    breeder.output_slots = { 3, 4, 5, 6, 7, 8, 9 }
end
breeder.terminal_stable_polls = breeder.terminal_stable_polls or 10
breeder.climate = climate
breeder.component_address = climateAddr
roles.breeder = breeder

local scanner = type(roles.scanner) == "table" and roles.scanner or {}
scanner.address = transposerAddr
scanner.component_address = analyzerAddr
scanner.side = scannerSide
scanner.input_slot = scanner.input_slot or 3
if type(scanner.output_slots) ~= "table" or #scanner.output_slots == 0 then
    scanner.output_slots = { 9, 10, 11, 12 }
end
roles.scanner = scanner

local recovery = type(roles.recovery) == "table" and roles.recovery or {}
recovery.address = transposerAddr
recovery.side = recoverySide
if type(recovery.output_slots) ~= "table" or #recovery.output_slots == 0 then
    recovery.output_slots = { 1, 2, 3, 4 }
end
roles.recovery = recovery

if overflowSide then
    local overflow = type(roles.overflow_storage) == "table" and roles.overflow_storage or {}
    overflow.address = transposerAddr
    overflow.side = overflowSide
    roles.overflow_storage = overflow
else
    roles.overflow_storage = nil
end

local genetics = type(roles.genetics) == "table" and roles.genetics or {}
genetics.address = apiaryAddr
roles.genetics = genetics

-- 9. Проверяем конфиг валидатором проекта (если модуль установлен).
local ok_config_module, Config = pcall(require, "gtnh_bees.config")
if ok_config_module and type(Config) == "table" and type(Config.validate) == "function" then
    local valid, validation_err = Config.validate(config)
    if not valid then
        error("Generated config failed validation: " .. tostring(validation_err))
    end
end

-- 10. Write valid Lua configuration
local ok_serialize, rendered = pcall(function()
    return "return " .. serialize(config) .. "\n"
end)
if not ok_serialize then
    error("Cannot serialize config: " .. tostring(rendered))
end

local handle, open_err = io.open(CONFIG_PATH, "w")
if not handle then error("Cannot write " .. CONFIG_PATH .. ": " .. tostring(open_err)) end
local write_ok, write_err = handle:write(rendered)
if write_ok then write_ok, write_err = handle:flush() end
-- В OpenOS file:close() при успехе возвращает nil, а не true.
local close_called, close_result, close_err = pcall(function() return handle:close() end)
local close_failed = not close_called
    or close_result == false
    or (close_result == nil and close_err ~= nil)
if not write_ok or close_failed then
    local detail = write_err or close_err or (not close_called and close_result) or close_result
    error("Config write failed: " .. tostring(detail or "write failed"))
end
print("Detected topology:")
print("  transposer = " .. tostring(transposerAddr))
print("  genetics   = " .. tostring(apiaryAddr))
print("  bee_storage: side " .. tostring(chestSide) .. ", slots " .. tostring(chestSize)
    .. ", reserved_slot " .. tostring(chestSize))
print("  breeder    : side " .. tostring(alvearySide) .. ", climate "
    .. tostring(climate.temperature) .. " / " .. tostring(climate.humidity))
print("  scanner    : side " .. tostring(scannerSide) .. ", component " .. tostring(analyzerAddr))
print("  recovery   : side " .. tostring(recoverySide))
print("  overflow   : side " .. tostring(overflowSide))
print("Config written to " .. CONFIG_PATH)
