local component = require("component")

-- 1. Транспозер
local transposerAddr = component.list("transposer")()
if not transposerAddr then error("Транспозер не найден.") end
local transposer = component.proxy(transposerAddr)

-- 2. Apiary (генетика)
local apiaryAddr
for addr in component.list() do
    local proxy = component.proxy(addr)
    if proxy and proxy.getBeeBreedingData ~= nil then
        apiaryAddr = addr
        break
    end
end
if not apiaryAddr then error("Компонент с getBeeBreedingData не найден.") end

-- 3. Forestry Analyzer (компонент через Adapter)
local analyzerAddr = component.list("forestry_analyzer")()
if not analyzerAddr then
    error("Компонент forestry_analyzer не найден! Проверь Adapter у Analyzer.")
end

-- 4. Определение сторон транспозера
local chestSide, alvearySide, scannerSide, recoverySide

for side = 0, 5 do
    local ok, invName = pcall(transposer.getInventoryName, side)
    if ok and invName then
        local name = tostring(invName)
        local lower = name:lower()
        print("Side " .. side .. ": " .. name)

        if lower:find("apiculture") then
            chestSide = side
        elseif lower:find("alveary") then
            alvearySide = side
        elseif lower:find("tile.for.core") or lower:find("analyzer") then
            scannerSide = side
        elseif lower:find("chest") then
            recoverySide = side
        end
    end
end

if not chestSide then error("Не найден apicultureChest (bee_storage).") end
if not alvearySide then error("Не найден alveary (breeder).") end
if not scannerSide then error("Не найден tile.for.core (scanner).") end
if not recoverySide then error("Не найден обычный сундук для recovery.") end

local chestSize = transposer.getInventorySize(chestSide)
local reservedSlot = chestSize

-- 5. Поиск caste_items
local casteItems = {}
local seen = { princess = false, drone = false, queen = false }

local function classify(name)
    local lower = tostring(name):lower()
    if lower:find("princess") then return "princess" end
    if lower:find("drone") then return "drone" end
    if lower:find("queen") then return "queen" end
    return nil
end

for slot = 1, chestSize do
    local item = transposer.getStackInSlot(chestSide, slot)
    if item and item.name then
        local caste = classify(item.name)
        if caste and not seen[caste] then
            casteItems[item.name] = caste
            seen[caste] = true
        end
    end
end

local defaults = {
    princess = "Forestry:beePrincessGE",
    drone    = "Forestry:beeDroneGE",
    queen    = "Forestry:beeQueenGE",
}
for caste, name in pairs(defaults) do
    if not seen[caste] then
        casteItems[name] = caste
    end
end

-- 6. Сборка и запись конфига
local L = {}
local function add(s) table.insert(L, s) end

add("return {")
add("    archive_size = 32,")
add("    complete_imprint = \"all\",")
add("    driver_module = \"gtnh_bees.official_driver\",")
add("    limits = {")
add("        breeding = 128, archive = 256, scanning = 40,")
add("        conversion = 128, conversion_generations = 8,")
add("        imprint = 128, mutation_generations = 8,")
add("        transfer = 8, robot_attempts = 3, robot_timeout = 8")
add("    },")
add("    roles = {")
add("        genetics = { address = \"" .. apiaryAddr .. "\" },")
add("        bee_storage = {")
add("            address = \"" .. transposerAddr .. "\",")
add("            side = " .. chestSide .. ",")
add("            reserved_slot = " .. reservedSlot .. ",")
add("            caste_items = {")
for name, caste in pairs(casteItems) do
    add("                [\"" .. name .. "\"] = \"" .. caste .. "\",")
end
add("            }")
add("        },")
add("        breeder = {")
add("            address = \"" .. transposerAddr .. "\",")
add("            side = " .. alvearySide .. ",")
add("            princess_slot = 1, drone_slot = 2,")
add("            output_slots = {3, 4, 5},")
add("            terminal_stable_polls = 2")
add("        },")
add("        scanner = {")
add("            address = \"" .. transposerAddr .. "\",")
add("            component_address = \"" .. analyzerAddr .. "\",")
add("            side = " .. scannerSide .. ",")
add("            input_slot = 3,")
add("            output_slots = {9, 10, 11, 12}")
add("        },")
add("        recovery = {")
add("            address = \"" .. transposerAddr .. "\",")
add("            side = " .. recoverySide .. ",")
add("            output_slots = {1, 2, 3, 4}")
add("        }")
add("    }")
add("}")

local f = io.open("/etc/gtnh-bees.cfg", "w")
f:write(table.concat(L, "\n"))
f:close()
print("✅ Конфиг записан в /etc/gtnh-bees.cfg")