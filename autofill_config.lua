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

-- 3. GTNH GregTech blockmachine component used by the scanner.
local scannerMachineAddr
local existing_for_scan = read_existing(CONFIG_PATH) or {}
local old_scanner = type(existing_for_scan.roles)=="table" and existing_for_scan.roles.scanner or {}
local function is_gt_machine(proxy)
    return proxy and (proxy.isMachineActive ~= nil or proxy.getWorkProgress ~= nil
        or proxy.hasWork ~= nil) and proxy.getIndividualOnDisplay == nil
end
if type(old_scanner.component_address)=="string" then
    local ok, proxy=pcall(component.proxy,old_scanner.component_address)
    if ok and is_gt_machine(proxy) then scannerMachineAddr=old_scanner.component_address end
end
if not scannerMachineAddr then
    local candidates={}
    for addr in component.list() do
        local ok,proxy=pcall(component.proxy,addr)
        if ok and is_gt_machine(proxy) then candidates[#candidates+1]=addr end
    end
    if #candidates==1 then scannerMachineAddr=candidates[1] end
    if #candidates>1 then
        error("Multiple GT blockmachine components found; set roles.scanner.component_address to the scanner's exact component address before running autofill.")
    end
end
if not scannerMachineAddr then
    error("GT GregTech blockmachine component not found; expose the scanner machine component to OpenComputers.")
end

-- 4. Existing config (preserved manual settings)
local existing = read_existing(CONFIG_PATH) or {}
local existing_roles = type(existing.roles) == "table" and existing.roles or {}

-- 5. Detect transposer sides
local inventory_names = {}
local chestSides = {}
local chestSide, alvearySide, scannerSide

for side = 0, 5 do
    local name = side_name(transposer, side)
    if name then
        inventory_names[side] = name
        local lower = name:lower()
        print("Side " .. side .. ": " .. name)
        if lower:find("apiculture", 1, true) then
            chestSide = chestSide or side
        elseif lower:find("alveary", 1, true) then
            alvearySide = alvearySide or side
        elseif lower:find("tile.for.core", 1, true) or lower:find("analyzer", 1, true)
            or lower:find("gt.blockmachine", 1, true) then
            scannerSide = scannerSide or side
        elseif is_chest_name(name) then
            chestSides[#chestSides + 1] = side
        end
    end
end

if not chestSide then error("apicultureChest (bee_storage) not found.") end
if not alvearySide then error("alveary (breeder) not found.") end
if not scannerSide then error("tile.for.core (scanner) not found.") end

local used = { [chestSide] = true, [alvearySide] = true, [scannerSide] = true }

local function usable_chest_side(side)
    if type(side) ~= "number" or side < 0 or side > 5 or side ~= math.floor(side) then
        return false
    end
    if used[side] then return false end
    return is_chest_name(inventory_names[side])
end

local function remove_side(list, value)
    local out = {}
    for _, side in ipairs(list) do
        if side ~= value then out[#out + 1] = side end
    end
    return out
end

local existingRecoverySide = type(existing_roles.recovery) == "table"
    and existing_roles.recovery.side or nil
local existingOverflowSide = type(existing_roles.overflow_storage) == "table"
    and existing_roles.overflow_storage.side or nil

local recoverySide, overflowSide
local remainingChests = {}
for _, side in ipairs(chestSides) do
    if not used[side] then remainingChests[#remainingChests + 1] = side end
end

if usable_chest_side(existingRecoverySide) then
    recoverySide = existingRecoverySide
    used[recoverySide] = true
    remainingChests = remove_side(remainingChests, recoverySide)
end
if usable_chest_side(existingOverflowSide) and existingOverflowSide ~= recoverySide then
    overflowSide = existingOverflowSide
    used[overflowSide] = true
    remainingChests = remove_side(remainingChests, overflowSide)
end

if not recoverySide and remainingChests[1] then
    recoverySide = table.remove(remainingChests, 1)
    used[recoverySide] = true
end
if not overflowSide and remainingChests[1] then
    overflowSide = table.remove(remainingChests, 1)
    used[overflowSide] = true
end

if not recoverySide then
    error("No chest found for recovery.")
end
if not overflowSide then
    local placeholder = 0
    if used[placeholder] or recoverySide == placeholder then
        for side = 0, 5 do
            if not used[side] then placeholder = side; break end
        end
    end
    overflowSide = placeholder
    print("Warning: separate overflow chest not detected; using placeholder side " .. tostring(overflowSide))
end

local chestSize = transposer.getInventorySize(chestSide)

-- 6. Climate (preserve existing, try alveary component, default Normal/Normal)
local detected_temperature, detected_humidity
for addr in component.list() do
    local proxy = component.proxy(addr)
    if proxy and proxy.getTemperature ~= nil and proxy.getHumidity ~= nil then
        local ok_t, temperature = pcall(proxy.getTemperature)
        local ok_h, humidity = pcall(proxy.getHumidity)
        if ok_t and type(temperature) == "string" and temperature ~= ""
            and ok_h and type(humidity) == "string" and humidity ~= "" then
            detected_temperature, detected_humidity = temperature, humidity
            break
        end
    end
end

local existingBreeder = type(existing_roles.breeder) == "table" and existing_roles.breeder or {}
local existingClimate = type(existingBreeder.climate) == "table" and existingBreeder.climate or {}
local climate = {
    temperature = type(existingClimate.temperature) == "string" and existingClimate.temperature ~= ""
        and existingClimate.temperature or (detected_temperature or "Normal"),
    humidity = type(existingClimate.humidity) == "string" and existingClimate.humidity ~= ""
        and existingClimate.humidity or (detected_humidity or "Normal")
}

-- 7. caste_items (preserve existing, discover missing from storage, fill defaults)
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

-- 8. Build final configuration (deep-preserve existing values)
local config = copy(existing)
if config.archive_size == nil or config.archive_size == 32 then config.archive_size = 16 end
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

local roles = config.roles or {}
config.roles = roles

local bee_storage = type(roles.bee_storage) == "table" and roles.bee_storage or {}
bee_storage.address = transposerAddr
bee_storage.side = chestSide
if type(bee_storage.reserved_slot) ~= "number" or bee_storage.reserved_slot < 1 then
    bee_storage.reserved_slot = chestSize
end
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
roles.breeder = breeder

local scanner = type(roles.scanner) == "table" and roles.scanner or {}
scanner.address = transposerAddr
scanner.component_address = scannerMachineAddr
scanner.side = scannerSide
scanner.input_slot = 6
scanner.output_slots = { 7 }
roles.scanner = scanner

local recovery = type(roles.recovery) == "table" and roles.recovery or {}
recovery.address = transposerAddr
recovery.side = recoverySide
if type(recovery.output_slots) ~= "table" or #recovery.output_slots == 0 then
    recovery.output_slots = { 1, 2, 3, 4 }
end
roles.recovery = recovery

local overflow = type(roles.overflow_storage) == "table" and roles.overflow_storage or {}
overflow.address = transposerAddr
overflow.side = overflowSide
roles.overflow_storage = overflow

roles.genetics = type(roles.genetics) == "table" and roles.genetics or {}
roles.genetics.address = apiaryAddr

-- 9. Write valid Lua configuration
local ok_serialize, rendered = pcall(function()
    return "return " .. serialize(config) .. "\n"
end)
if not ok_serialize then
    error("Cannot serialize config: " .. tostring(rendered))
end

local handle, open_err = io.open(CONFIG_PATH, "w")
if not handle then error("Cannot write " .. CONFIG_PATH .. ": " .. tostring(open_err)) end
local write_ok, write_err = handle:write(rendered)
local close_ok, close_err = handle:close()
if not write_ok or close_ok == false then
    error("Config write failed: " .. tostring(write_err or close_err))
end
print("Config written to " .. CONFIG_PATH)
