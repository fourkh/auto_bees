local Calls = require("gtnh_bees.component_call")
local Inventory = require("gtnh_bees.inventory")
local util = require("gtnh_bees.util")

local Adapter = {}
Adapter.__index = Adapter

local function lazy_runtime(runtime)
  if runtime then return runtime end
  return {component=require("component"), computer=require("computer"), event=require("event")}
end

local function stack_size(stack)
  if type(stack) ~= "table" then return 0 end
  local value=tonumber(stack.size or stack.qty)
  return util.finite_integer(value,1)and value or nil
end

local function physical_count(stack)
  local count=type(stack)=="table" and tonumber(stack.size or stack.qty) or nil
  if not util.finite_integer(count,1) then return nil,"bee stack has no finite positive physical count" end
  return count
end

local function stack_identity(stack)
  if type(stack) ~= "table" then return nil end
  local copy = {}
  for key, value in pairs(stack) do if key ~= "size" and key ~= "qty" then copy[key] = value end end
  return util.canonical(copy)
end

local function integer(value)
  return util.finite_integer(value,1)
end

local temperature_levels = { icy=1, cold=2, normal=3, warm=4, hot=5, hell=6, hellish=6 }
local humidity_levels = { arid=1, normal=2, damp=3 }

local function climate_level(levels, value)
  if type(value) ~= "string" then return nil end
  local key=value:lower():gsub("[%s_%-]+", "")
  return levels[key]
end

local function tolerance_bounds(value)
  if type(value) ~= "string" then return 0, 0 end
  local text=value:upper():gsub("%s+", "")
  if text=="" or text=="NONE" then return 0,0 end
  local kind,amount=text:match("^([A-Z]+)[_%-]?(%d+)$")
  amount=tonumber(amount)
  if not amount or (kind~="UP" and kind~="DOWN" and kind~="BOTH") then return 0,0 end
  if kind=="UP" then return 0,amount end
  if kind=="DOWN" then return amount,0 end
  return amount,amount
end

local function tolerance_width(value)
  local down,up=tolerance_bounds(value)
  return down+up
end

local function allele_climate(allele)
  if type(allele)~="table" then return nil,nil end
  local species=type(allele.species)=="table" and allele.species or nil
  return (species and species.temperature) or allele.temperature,
    (species and species.humidity) or allele.humidity
end

local function bee_alleles(target)
  if type(target)~="table" then return {} end
  local genome=type(target.genome)=="table" and target.genome or nil
  if genome then
    local out={}
    if type(genome.active)=="table" then out[#out+1]=genome.active end
    if type(genome.inactive)=="table" then out[#out+1]=genome.inactive end
    return out
  end
  if type(target.active)=="table" then return {target.active} end
  if target.temperatureTolerance~=nil or target.speed~=nil or target.species~=nil then return {target} end
  return {}
end

local function bee_species_name(allele)
  if type(allele) ~= "table" then return nil end
  local species = type(allele.species) == "table" and allele.species or nil
  return species and species.name or species and species.uid or nil
end

function Adapter:get_hive_climate()
  local role = self.config.roles.breeder or {}
  local temperature, humidity
  if type(role.climate) == "table" then
    temperature, humidity = role.climate.temperature, role.climate.humidity
  end
  if not temperature or not humidity then
    local address = role.component_address or role.address
    local proxy = address and self.proxies[address] or nil
    if proxy then
      if not temperature and Calls.exists(proxy, "getTemperature") then
        local value = self:invoke(address, "getTemperature")
        if type(value) == "string" and value ~= "" then temperature = value end
      end
      if not humidity and Calls.exists(proxy, "getHumidity") then
        local value = self:invoke(address, "getHumidity")
        if type(value) == "string" and value ~= "" then humidity = value end
      end
    end
  end
  return {
    temperature = type(temperature) == "string" and temperature or "Normal",
    humidity = type(humidity) == "string" and humidity or "Normal"
  }
end

function Adapter:climate_allowed(target)
  local alleles=bee_alleles(target)
  if #alleles==0 then return true,nil end
  local hive=self:get_hive_climate()
  for index,allele in ipairs(alleles) do
    local base_temperature,base_humidity=allele_climate(allele)
    local base_temp=climate_level(temperature_levels,base_temperature)
    local hive_temp=climate_level(temperature_levels,hive.temperature)
    if base_temp and hive_temp then
      local down,up=tolerance_bounds(allele.temperatureTolerance)
      if hive_temp<base_temp-down or hive_temp>base_temp+up then
        return false,string.format("%s allele: hive temperature %s is outside tolerance %s around %s (species %s)",
          index==1 and "active" or "inactive",tostring(hive.temperature),tostring(allele.temperatureTolerance or "NONE"),
          tostring(base_temperature),tostring(bee_species_name(allele) or "unknown"))
      end
    end
    local base_hum=climate_level(humidity_levels,base_humidity)
    local hive_hum=climate_level(humidity_levels,hive.humidity)
    if base_hum and hive_hum then
      local down,up=tolerance_bounds(allele.humidityTolerance)
      if hive_hum<base_hum-down or hive_hum>base_hum+up then
        return false,string.format("%s allele: hive humidity %s is outside tolerance %s around %s (species %s)",
          index==1 and "active" or "inactive",tostring(hive.humidity),tostring(allele.humidityTolerance or "NONE"),
          tostring(base_humidity),tostring(bee_species_name(allele) or "unknown"))
      end
    end
  end
  return true,nil
end

function Adapter:note_climate_blocked(decoded, reason)
  local key = tostring(decoded and decoded.active) .. "\0" .. tostring(decoded and decoded.inactive)
  if self.climate_blocked_notified[key] then return end
  self.climate_blocked_notified[key] = true
  print("[Climate] " .. tostring(decoded and decoded.caste or "bee") .. " "
    .. tostring((decoded and bee_species_name(bee_alleles(decoded)[1])) or (decoded and decoded.active) or "unknown")
    .. " is incompatible with the hive (" .. tostring(reason or "hostile environment")
    .. "); left in bee_storage and skipped for this session")
end

function Adapter:find_empty_slot(role_name)
  local role, err = self:role(role_name)
  if not role then return nil, err end
  local size, size_err = self:invoke(role.address, "getInventorySize", role.side)
  if not util.finite_integer(size, 1) then
    return nil, "cannot observe " .. role_name .. " inventory size: " .. tostring(size_err)
  end
  for slot = 1, size do
    local raw, raw_err = self:raw_stack(role_name, slot)
    if raw_err then return nil, raw_err end
    if not raw then return slot, size end
  end
  return nil, role_name .. " is full"
end

function Adapter:move_to_overflow(source_name, source_slot, count)
  local overflow, overflow_err = self:role("overflow_storage")
  if not overflow then return nil, overflow_err or "overflow_storage role is not configured" end
  local destination, find_err = self:find_empty_slot("overflow_storage")
  if not destination then return nil, find_err end
  local moved, move_err = self:transfer_verified(source_name, source_slot, "overflow_storage", destination, count or 1)
  if not moved then return nil, move_err end
  return destination
end

function Adapter:move_evidence_to_overflow(evidence)
  if type(evidence) ~= "table" then return nil, "bee return evidence is unavailable" end
  local locations = {}
  if type(evidence.locations) == "table" and #evidence.locations > 0 then
    for _, location in ipairs(evidence.locations) do
      if type(location) == "table" then locations[#locations + 1] = location end
    end
  elseif evidence.inventory and evidence.slot then
    locations[1] = {inventory=evidence.inventory, slot=evidence.slot, count=evidence.size or 1}
  end
  if #locations == 0 then return nil, "bee return evidence has no physical location" end
  local moved_locations = {}
  for _, location in ipairs(locations) do
    local remaining = tonumber(location.count) or 1
    while remaining > 0 do
      local destination, move_err = self:move_to_overflow(location.inventory, location.slot, remaining)
      if not destination then
        if #moved_locations > 0 then
          local updated = util.copy(evidence)
          updated.locations = moved_locations
          updated.slot = #moved_locations == 1 and moved_locations[1].slot or nil
          updated.inventory = "overflow_storage"
          -- Preserve the partially moved evidence so callers can still see it.
          evidence.partial_overflow = updated
        end
        return nil, move_err
      end
      moved_locations[#moved_locations + 1] = {inventory="overflow_storage", slot=destination, count=remaining}
      remaining = 0
    end
  end
  local moved = util.copy(evidence)
  moved.inventory = "overflow_storage"
  moved.slot = #moved_locations == 1 and moved_locations[1].slot or nil
  moved.locations = moved_locations
  return moved
end

function Adapter:redirect_climate_incompatible(evidence, decoded)
  local allowed, reason = self:climate_allowed(decoded)
  if allowed ~= false then return evidence, false, nil end
  local moved, move_err = self:move_evidence_to_overflow(evidence)
  if not moved then
    self:note_climate_blocked(decoded, reason .. "; overflow_storage unavailable: " .. tostring(move_err))
    return evidence, false, reason
  end
  print("[Climate] Moved " .. tostring(decoded.caste or "bee") .. " "
    .. tostring(bee_species_name(bee_alleles(decoded)[1]) or decoded.active or "unknown")
    .. " to overflow_storage (" .. tostring(reason) .. ")")
  return moved, true, reason
end

function Adapter.new(config, driver, runtime)
  assert(type(driver) == "table", "an official-API genetics driver is required")
  assert(type(config)=="table"and type(config.limits)=="table","finite hardware limits are required")
  for name,value in pairs(config.limits)do assert(util.finite_integer(value,1),"hardware limit '"..tostring(name).."' must be a finite positive integer")end
  local self = setmetatable({config=config, driver=driver, runtime=lazy_runtime(runtime), proxies={}, decoded={}, requires_mutation_surplus=true, climate_blocked_notified={}}, Adapter)
  local addresses = {}
  for _, role in pairs(config.roles) do
    addresses[role.address] = true
    if role.component_address then addresses[role.component_address] = true end
  end
  for address in pairs(addresses) do
    local ok, proxy = pcall(self.runtime.component.proxy, address)
    if not ok or not proxy then return nil, "component " .. tostring(address) .. " is unavailable" end
    self.proxies[address] = proxy
  end
  local ok, err = self:validate_topology()
  if not ok then return nil, err end
  return self
end

function Adapter:role(name)
  local role = self.config.roles[name]
  if not role then return nil, "hardware role '" .. name .. "' is not configured" end
  return role, self.proxies[role.address]
end

function Adapter:invoke(address, method, ...)
  local called, a, b, c, d = Calls.invoke(self.runtime.component, self.proxies[address], address, method, ...)
  if not called then return nil, a end
  return a, b, c, d
end

function Adapter:invoke_role(name, method, ...)
  local role, err = self:role(name)
  if not role then return nil, err end
  return self:invoke(role.component_address or role.address, method, ...)
end

function Adapter:wait_tick()
  if self.runtime.event and Calls.callable(self.runtime.event.pull) then self.runtime.event.pull(0.25) end
end

function Adapter:validate_topology()
  local storage = self.config.roles.bee_storage
  local inventory_roles = {"bee_storage", "breeder", "scanner", "recovery"}
  if self.config.roles.overflow_storage ~= nil then
    inventory_roles[#inventory_roles + 1] = "overflow_storage"
  end
  for _, name in ipairs(inventory_roles) do
    local role, proxy = self:role(name)
    if not role then return nil, proxy end
    if not util.finite_integer(role.side,0,5)then return nil,"inventory role '"..name.."' side must be a finite integer from 0 through 5"end
    if role.address ~= storage.address then return nil, "inventory role '" .. name .. "' is not on the configured storage transposer" end
    for _, method in ipairs({"getInventorySize", "getStackInSlot", "transferItem"}) do
      if not Calls.exists(proxy, method) and not Calls.callable(self.runtime.component.invoke) then
        return nil, "component for '" .. name .. "' does not expose documented transposer callback '" .. method .. "'"
      end
    end
    local size, size_err = self:invoke(role.address, "getInventorySize", role.side)
    if not util.finite_integer(size,1) then return nil, "inventory role '" .. name .. "' is absent or ambiguous on side " .. tostring(role.side) .. ": " .. tostring(size_err) end
    if name == "bee_storage" and role.reserved_slot ~= size then return nil, "bee_storage reserved_slot must be its physical final slot " .. tostring(size) end
    for _, slot in ipairs(role.output_slots or {}) do
      if not integer(slot) or slot > size then return nil, name .. " output slot is outside its observed inventory" end
    end
    if role.input_slot and (not integer(role.input_slot) or role.input_slot > size) then return nil, name .. " input_slot is outside its observed inventory" end
    for _, field in ipairs({"princess_slot", "drone_slot"}) do
      if role[field] and (not integer(role[field]) or role[field] > size) then return nil, name .. " " .. field .. " is outside its observed inventory" end
    end
  end
  local scanner_role=self.config.roles.scanner
  local scanner_proxy=scanner_role and self.proxies[scanner_role.component_address or scanner_role.address]
  if not scanner_proxy or not (Calls.exists(scanner_proxy,"isMachineActive")
    or Calls.exists(scanner_proxy,"getWorkProgress") or Calls.exists(scanner_proxy,"hasWork")) then
    return nil,"scanner component must expose a GT blockmachine status/progress callback"
  end
  for role_name, methods in pairs(self.driver.component_methods or {}) do
    local role = self.config.roles[role_name]
    if not role then return nil, "genetics driver requires missing hardware role '" .. role_name .. "'" end
    local address = role.component_address or role.address
    local proxy = self.proxies[address]
    for _, method in ipairs(methods) do
      if not Calls.exists(proxy, method) then return nil, "component for '" .. role_name .. "' lacks documented callback '" .. method .. "'" end
    end
  end
  for _, method in ipairs({"list_species", "list_mutations", "inspect_stack", "scan_generation", "breed_generation", "convert_generation", "imprint_generation"}) do
    if type(self.driver[method]) ~= "function" then return nil, "genetics driver lacks required contract method '" .. method .. "'" end
  end
  return true
end

function Adapter:list_species()
  local role, proxy = self:role("genetics")
  return self.driver.list_species(proxy, role, self)
end
function Adapter:list_mutations()
  local role, proxy = self:role("genetics")
  return self.driver.list_mutations(proxy, role, self)
end

local function decoded_location(role_name, slot)
  if type(role_name) ~= "string" or not integer(slot) then return nil end
  return role_name .. "\0" .. tostring(slot)
end

local function observed_stack(raw)
  if type(raw) ~= "table" then return nil end
  local identity = stack_identity(raw)
  if not identity then return nil end
  return {identity=identity, count=stack_size(raw)}
end

function Adapter:forget_decoded(role_name, slot)
  local key = decoded_location(role_name, slot)
  if key then self.decoded[key] = nil end
end

function Adapter:decoded_at(role_name, slot, raw)
  local key = decoded_location(role_name, slot)
  local observed = observed_stack(raw)
  local entry = key and self.decoded[key] or nil
  if not entry then return nil end
  if not observed then
    self.decoded[key] = nil
    return nil
  end
  if entry.identity ~= observed.identity or entry.count ~= observed.count then
    self.decoded[key] = nil
    return nil
  end
  return util.copy(entry.value)
end

function Adapter:remember(role_name, slot, raw, decoded)
  local key = decoded_location(role_name, slot)
  local observed = observed_stack(raw)
  if not key or not observed or type(decoded) ~= "table" then return end
  self.decoded[key] = {identity=observed.identity, count=observed.count, value=util.copy(decoded)}
end

function Adapter:raw_stack(role_name, slot)
  if not integer(slot)then return nil,"inventory slot must be a finite positive integer"end
  local role, err = self:role(role_name)
  if not role then return nil, err end
  local stack, detail = self:invoke(role.address, "getStackInSlot", role.side, slot)
  if stack == nil and detail then
    self:forget_decoded(role_name, slot)
    return nil, "cannot inspect " .. role_name .. " slot " .. tostring(slot) .. ": " .. tostring(detail)
  end
  if not stack then
    self:forget_decoded(role_name, slot)
  else
    local count,count_err=physical_count(stack)
    if not count then self:forget_decoded(role_name,slot);return nil,role_name.." slot "..slot..": "..count_err end
    if stack.maxSize~=nil then
      local maximum=tonumber(stack.maxSize)
      if not util.finite_integer(maximum,1)then self:forget_decoded(role_name,slot);return nil,role_name.." slot "..slot..": stack maximum size is not a finite positive integer"end
    end
    self:decoded_at(role_name, slot, stack)
  end
  return stack
end

function Adapter:decode(raw, context)
  local role_name = type(context) == "table" and context.role or nil
  local slot = type(context) == "table" and context.slot or nil
  local remembered = self:decoded_at(role_name, slot, raw)
  if remembered then
    local value = remembered; value.size = stack_size(raw)
    local maximum=raw.maxSize~=nil and tonumber(raw.maxSize)or value.maxSize
    if not util.finite_integer(value.size,1)or not util.finite_integer(maximum,1)then return nil,"remembered bee stack has invalid finite sizes"end
    value.maxSize = maximum
    return value
  end
  local decoded, err = self.driver.inspect_stack(raw, context, self)
  if decoded then self:remember(role_name, slot, raw, decoded) end
  return decoded, err
end

local function reserved(role, slot)
  return role and role.reserved_slot and slot == role.reserved_slot
end

function Adapter:transfer_verified(source_name, source_slot, destination_name, destination_slot, requested, allow_template_donor)
  requested = tonumber(requested)
  if not integer(requested) then return nil, "transfer count must be a positive integer" end
  if not integer(source_slot)or not integer(destination_slot)then return nil,"transfer slots must be finite positive integers"end
  if not util.finite_integer(self.config.limits.transfer,1)then return nil,"transfer retry limit must be a finite positive integer"end
  local source, source_proxy = self:role(source_name)
  local destination, destination_proxy = self:role(destination_name)
  if not source then return nil, source_proxy end
  if not destination then return nil, destination_proxy end
  local template_donor_transfer = allow_template_donor == true
    and source_name == "bee_storage"
    and reserved(source, source_slot)
    and destination_name == "breeder"
    and destination_slot == (self.config.roles.breeder and self.config.roles.breeder.drone_slot)
    and requested == 1
  local template_excess_transfer = allow_template_donor == "reserved_excess"
    and source_name == "bee_storage"
    and reserved(source, source_slot)
    and destination_name == "bee_storage"
    and not reserved(destination, destination_slot)
  if (reserved(source, source_slot) and not template_donor_transfer and not template_excess_transfer)
    or reserved(destination, destination_slot) then
    return nil, "transfer involving the reserved bee-storage template slot is forbidden"
  end
  if source.address ~= destination.address then return nil, "transfer endpoints are not on one transposer" end
  local initial_source, err = self:raw_stack(source_name, source_slot)
  if not initial_source then return nil, err or (source_name .. " source slot is empty") end
  local identity = stack_identity(initial_source)
  local moved_total = 0
  for attempt = 1, self.config.limits.transfer do
    local remaining = requested - moved_total
    if remaining <= 0 then return moved_total end
    local before_source, source_err = self:raw_stack(source_name, source_slot)
    if source_err then return nil, source_err end
    local before_destination, destination_err = self:raw_stack(destination_name, destination_slot)
    if destination_err then return nil, destination_err end
    if before_source and stack_identity(before_source) ~= identity then return nil, "source identity changed during transfer; run stopped safely" end
    if before_destination and stack_identity(before_destination) ~= identity then return nil, "destination contains an incompatible item; no transfer was attempted" end
    local source_evidence = self:decoded_at(source_name, source_slot, before_source)
    local destination_evidence = before_destination and self:decoded_at(destination_name, destination_slot, before_destination) or nil
    self:forget_decoded(source_name, source_slot)
    self:forget_decoded(destination_name, destination_slot)
    local callback_result, callback_err = self:invoke(source.address, "transferItem", source.side, destination.side, remaining, source_slot, destination_slot)
    if callback_result == nil and callback_err then return nil, "transfer callback failed: " .. tostring(callback_err) end
    local after_source, after_source_err = self:raw_stack(source_name, source_slot)
    if after_source_err then return nil, after_source_err end
    local after_destination, after_destination_err = self:raw_stack(destination_name, destination_slot)
    if after_destination_err then return nil, after_destination_err end
    local before_source_size,after_source_size=stack_size(before_source),stack_size(after_source)
    local before_destination_size,after_destination_size=stack_size(before_destination),stack_size(after_destination)
    if not before_source_size or not after_source_size or not before_destination_size or not after_destination_size then return nil,"transfer observation contains a non-finite stack count"end
    local drained = before_source_size - after_source_size
    local gained = after_destination_size - before_destination_size
    if after_destination and stack_identity(after_destination) ~= identity then return nil, "destination identity changed ambiguously; no retry was attempted" end
   -- if drained < 0 or gained < 0 or drained ~= gained or drained > remaining then return nil, "transfer observation is ambiguous; no retry was attempted" end
       local instant_consumed = (destination_name == "scanner" and drained == remaining and gained == 0)
    if not instant_consumed then
      if drained < 0 or gained < 0 or drained ~= gained or drained > remaining then
        return nil, "transfer observation is ambiguous; no retry was attempted"
      end
    end

 if drained == 0 then
      if attempt == self.config.limits.transfer then return nil, "blocked transfer reached its retry limit without draining extra items" end
    else
      if after_source and source_evidence then self:remember(source_name, source_slot, after_source, source_evidence) end
      if after_destination and source_evidence and
          (not before_destination or (destination_evidence and Inventory.stack_compatible(source_evidence, destination_evidence))) then
        self:remember(destination_name, destination_slot, after_destination, source_evidence)
      end
      moved_total = moved_total + drained
    end
  end
  return moved_total == requested and moved_total or nil, "transfer did not complete"
end

local function storage_snapshot(self, blocked_storage_slot, protect_non_bees)
  local role = assert(self.config.roles.bee_storage)
  local size, size_err = self:invoke(role.address, "getInventorySize", role.side)
  if not util.finite_integer(size,1) then return nil, size_err or"bee_storage inventory size is not a finite positive integer" end
  if blocked_storage_slot then
    if blocked_storage_slot > size then return nil, "blocked_storage_slot is outside the observed bee_storage inventory" end
    if blocked_storage_slot == role.reserved_slot then return nil, "blocked_storage_slot cannot be the reserved bee-storage template slot" end
  end

  local snapshot = {size=size, reserved_slot=role.reserved_slot, bees={}}
  for slot = 1, size do
        local raw, err = self:raw_stack("bee_storage", slot)
    if err then return nil, err end
    if slot == blocked_storage_slot then
      if not raw then return nil, "blocked_storage_slot " .. slot .. " is not physically occupied" end
      local count, count_err = physical_count(raw)
      if not count then return nil, "blocked_storage_slot " .. slot .. ": " .. count_err end
      snapshot.bees[#snapshot.bees + 1] = {slot=slot, size=count, maxSize=count, unavailable=true}
    elseif raw then
      local decoded, decode_err = self:decode(raw, {role="bee_storage", slot=slot})
      if decoded then
        local bee, bee_err = Inventory.bee(decoded, {inventory="bee_storage", slot=slot})
        if not bee then return nil, "bee_storage slot " .. slot .. ": " .. bee_err end
        local allowed, climate_reason
        if slot == role.reserved_slot then
          allowed = true
        else
          allowed, climate_reason = self:climate_allowed(decoded)
        end
        if allowed == false then
          self:note_climate_blocked(decoded, climate_reason)
          local count = tonumber(decoded.size) or stack_size(raw) or 1
          local maximum = tonumber(decoded.maxSize) or count
          snapshot.bees[#snapshot.bees + 1] = {
            slot=slot, size=count, maxSize=maximum, unavailable=true,
            climate_blocked=true, scanned=true, observed_bee=bee
          }
        else
          snapshot.bees[#snapshot.bees + 1] = bee
        end
      elseif decode_err == "not a bee" then
        if protect_non_bees then
          snapshot.bees[#snapshot.bees + 1] = {slot=slot, size=stack_size(raw), maxSize=stack_size(raw), unavailable=true}
        end
      else
        return nil, "bee_storage slot " .. slot .. ": " .. tostring(decode_err)
      end
    end
  end
  return snapshot
end

function Adapter:snapshot_storage()
  print("[Inventory] Starting bee_storage snapshot")
  local snapshot,err=storage_snapshot(self)
  if snapshot then
    self._last_snapshot=snapshot
    local physical_bees=0
    for _,bee in ipairs(snapshot.bees or {}) do
      physical_bees=physical_bees+(bee.size or (bee.observed_bee and bee.observed_bee.size) or 0)
    end
    print("[Inventory] Snapshot complete: "..#(snapshot.bees or {}).." stack(s), "
      ..physical_bees.." physical bee(s)")
  else
    print("[Inventory] Snapshot failed: "..tostring(err))
  end
  return snapshot,err
end

function Adapter:separate_template_excess(expected_count, template, snapshot)
  if not util.finite_integer(expected_count,0) or (expected_count>0 and type(template)~="table") then
    return nil,"reserved template baseline is invalid"
  end
  local role=self.config.roles.bee_storage
  local raw,read_err=self:raw_stack("bee_storage",role.reserved_slot)
  if read_err then return nil,read_err end
  if not raw then
    if expected_count==0 then return true end
    return nil,"reserved template slot became empty"
  end
  local current,decode_err=self:decode(raw,{role="bee_storage",slot=role.reserved_slot})
  if not current then return nil,"reserved template/output cannot be decoded: "..tostring(decode_err) end
  if expected_count>0 and not Inventory.stack_compatible(current,template) then
    return nil,"reserved template identity changed while Item Conduit was returning scanned bees"
  end
  local count,count_err=physical_count(raw)
  if not count then return nil,count_err end
  if count<expected_count then
    return nil,"reserved template stack lost items during scanner output routing"
  end
  local excess=count-expected_count
  if excess==0 then return true end

  local size,size_err=self:invoke(role.address,"getInventorySize",role.side)
  if not util.finite_integer(size,1) then return nil,"cannot inspect bee_storage for template excess: "..tostring(size_err) end
  local destination
  for slot=1,size do
    if slot~=role.reserved_slot then
      local occupied,occupied_err=self:raw_stack("bee_storage",slot)
      if occupied_err then return nil,occupied_err end
      if not occupied then destination=slot;break end
    end
  end
  if not destination then return nil,"no ordinary bee_storage slot is free to separate output from reserved template slot" end
  local moved,move_err=self:transfer_verified("bee_storage",role.reserved_slot,"bee_storage",destination,excess,"reserved_excess")
  if moved~=excess then return nil,move_err or "could not separate scanner output from reserved template slot" end

  local stored,stored_err=self:raw_stack("bee_storage",destination)
  if stored_err then return nil,stored_err end
  if not stored or physical_count(stored)~=excess then
    return nil,"separated output did not arrive in its ordinary storage slot"
  end
  local output=util.copy(current)
  output.size=excess
  output.inventory="bee_storage"
  output.slot=destination
  self:remember("bee_storage",destination,stored,output)
  if type(snapshot)=="table" then
    for index=#(snapshot.bees or {}),1,-1 do
      if snapshot.bees[index].slot==role.reserved_slot then
        if expected_count==0 then table.remove(snapshot.bees,index)
        else snapshot.bees[index].size=expected_count end
      end
    end
    local bee,bee_err=Inventory.bee(output,{inventory="bee_storage",slot=destination})
    if not bee then return nil,bee_err end
    snapshot.bees[#snapshot.bees+1]=bee
  end
  print("[Scanner] Moved "..excess.." output bee(s) out of reserved template slot")
  return true,destination
end


local function return_options(options)
  if options == nil then return {} end
  if type(options) ~= "table" then return nil, "return options must be a table" end
  for key in pairs(options) do
    if key ~= "blocked_storage_slot" then return nil, "unsupported return option '" .. tostring(key) .. "'" end
  end
  if options.blocked_storage_slot ~= nil and not integer(options.blocked_storage_slot) then
    return nil, "blocked_storage_slot must be a positive integer"
  end
  return options
end

function Adapter:return_output(role_name, slot, decoded_override, options)
  local option_err
  options, option_err = return_options(options)
  if not options then return nil, option_err end
  local raw, err = self:raw_stack(role_name, slot)
  if err then return nil, err end
  if not raw then return true end

  local count, count_err = physical_count(raw)
  if not count then return nil, role_name .. " slot " .. slot .. ": " .. count_err end
  local decoded, decode_err
  if decoded_override ~= nil then decoded = util.copy(decoded_override) else decoded, decode_err = self:decode(raw, {role=role_name, slot=slot}) end
  if not decoded then return nil, role_name .. " slot " .. slot .. " cannot be recovered automatically: " .. tostring(decode_err) end
  decoded.size = count
  local decoded_max=tonumber(raw.maxSize)or decoded.maxSize
  if not util.finite_integer(decoded_max,1)then return nil,role_name.." slot "..slot.." has an invalid finite maximum stack size"end
  decoded.maxSize = decoded_max
  self:remember(role_name, slot, raw, decoded)
  local bee, bee_err = Inventory.bee(decoded, {inventory=role_name, slot=slot})
  if not bee then return nil, bee_err end

  local snapshot, snapshot_err = storage_snapshot(self, options.blocked_storage_slot, true)
  if not snapshot then return nil, snapshot_err end
  local destinations, destination_err = Inventory.destinations(snapshot, bee, bee.size)
  if not destinations then return nil, destination_err .. "; bee remains in " .. role_name .. " slot " .. slot end
  for _, destination in ipairs(destinations) do
    local moved, move_err = self:transfer_verified(role_name, slot, "bee_storage", destination.slot, destination.count)
    if not moved then return nil, move_err .. "; remaining output stays in " .. role_name .. " slot " .. slot end
  end

  for _, destination in ipairs(destinations) do
    local stored, stored_err = self:raw_stack("bee_storage", destination.slot)
    if stored_err then return nil, stored_err .. "; returned output is in bee_storage slot " .. destination.slot end
    if not stored then return nil, "returned output disappeared from bee_storage slot " .. destination.slot end
    self:remember("bee_storage", destination.slot, stored, decoded)
  end

  local evidence = util.copy(bee)
  evidence.inventory = "bee_storage"
  evidence.slot = #destinations == 1 and destinations[1].slot or nil
  evidence.locations = {}
  for _, destination in ipairs(destinations) do
    evidence.locations[#evidence.locations + 1] = {inventory="bee_storage", slot=destination.slot, count=destination.count}
  end
  return true, evidence
end

local function role_slots(role)
  local slots, seen = {}, {}
  for _, slot in ipairs(role.output_slots or {}) do
    if not seen[slot] then slots[#slots + 1], seen[slot] = slot, true end
  end
  for _, field in ipairs({"input_slot", "princess_slot", "drone_slot"}) do
    local slot = role[field]
    if slot and not seen[slot] then slots[#slots + 1], seen[slot] = slot, true end
  end
  return slots
end

local identifiable_castes = {princess=true, drone=true, queen=true}

function Adapter:return_raw_one(role_name, slot)
  local source_location = role_name .. " slot " .. slot
  local raw, raw_err = self:raw_stack(role_name, slot)
  if raw_err then return nil, raw_err, source_location end
  if not raw then return true end
  local count, count_err = physical_count(raw)
  if not count then return nil, count_err, source_location end
  if type(self.driver.identify_stack) ~= "function" then
    return nil, "driver cannot identify an unanalyzed retained item without guessing", source_location
  end
  local transport, identify_err = self.driver.identify_stack(raw, {role=role_name, slot=slot}, self)
  if type(transport) ~= "table" or not identifiable_castes[util.lower(transport.caste or "")] or
      transport.inventory ~= role_name or transport.slot ~= slot then
    return nil, identify_err or "retained item is not an identifiable configured bee at its observed machine location",
      source_location
  end

  local storage = self.config.roles.bee_storage
  local size, size_err = self:invoke(storage.address, "getInventorySize", storage.side)
  if not integer(size) then
    return nil, "cannot observe bee_storage while recovering raw bee: " .. tostring(size_err), source_location
  end
  for destination = 1, size do
    if destination ~= storage.reserved_slot then
      local occupied, occupied_err = self:raw_stack("bee_storage", destination)
      if occupied_err then return nil, occupied_err, source_location end
      if not occupied then
        local moved, move_err = self:transfer_verified(role_name, slot, "bee_storage", destination, 1)
        if not moved then
          return nil, tostring(move_err), source_location .. " or bee_storage slot " .. destination
        end
        local evidence = util.copy(transport)
        evidence.inventory, evidence.slot = "bee_storage", destination
        evidence.size, evidence.scanned, evidence.analysis_required = 1, false, true
        evidence.raw = nil
        return true, evidence
      end
    end
  end
  return nil, "no empty ordinary bee_storage slot is available", source_location
end

local function recovered_location_list(recovered, current)
  local locations, seen = {}, {}
  local function add(value)
    if value and not seen[value] then
      locations[#locations + 1], seen[value] = value, true
    end
  end
  for _, evidence in ipairs(recovered) do
    if type(evidence) == "table" then
      if evidence.inventory and evidence.slot then
        add(evidence.inventory .. " slot " .. evidence.slot)
      end
      for _, location in ipairs(evidence.locations or {}) do
        if location.inventory and location.slot then add(location.inventory .. " slot " .. location.slot) end
      end
    end
  end
  add(current)
  return table.concat(locations, ", ")
end

function Adapter:recover_pending()
  local recovered = {}
  for _, name in ipairs({"scanner", "breeder", "recovery"}) do
    local role = self.config.roles[name]
    for _, slot in ipairs(role_slots(role)) do
      local initial, initial_err = self:raw_stack(name, slot)
      if initial_err then return nil, initial_err end
      if initial then
        local budget, count_err = physical_count(initial)
        if not budget then return nil, name .. " slot " .. slot .. ": " .. count_err end
        for _ = 1, budget do
          local raw, raw_err = self:raw_stack(name, slot)
          if raw_err then return nil, raw_err end
          if not raw then break end
          local decoded, decode_err = self:decode(raw, {role=name, slot=slot})
          local ok, value, known_locations
          if decoded then
            ok, value = self:return_output(name, slot, decoded)
          elseif decode_err == "not a bee" then
            ok, value, known_locations = nil, decode_err, name .. " slot " .. slot
          else
            ok, value, known_locations = self:return_raw_one(name, slot)
          end
          if not ok then
            known_locations = known_locations or
              (name .. " slot " .. slot .. " and any verified ordinary bee_storage returns")
            known_locations = recovered_location_list(recovered, known_locations)
            return nil, "recovery stopped safely after " .. #recovered .. " return(s); known recovery location(s): " ..
              known_locations .. ": " .. tostring(value or decode_err)
          end
          recovered[#recovered + 1] = value
        end
        local remaining, remaining_err = self:raw_stack(name, slot)
        if remaining_err then return nil, remaining_err end
        if remaining then
          return nil, "recovery reached the initial physical-bee bound; known recovery location(s): " ..
            recovered_location_list(recovered, name .. " slot " .. slot)
        end
      end
    end
  end
  return recovered
end

function Adapter:prepare_storage()
  local role = self.config.roles.bee_storage
  local size, size_err = self:invoke(role.address, "getInventorySize", role.side)
  if not integer(size) then return nil, "cannot observe bee_storage size: " .. tostring(size_err) end

  -- Read the chest once and remember the physical slots that need analysis.
  -- Scanning no longer triggers a complete 243-slot rescan after every bee.
  local pending = {}
  local initial_bee_count = 0
  local reserved_template,reserved_template_count=nil,0
  for slot=1,size do
    local raw,err=self:raw_stack("bee_storage",slot)
    if err then return nil,err end
    if raw then
      local decoded,decode_err=self:decode(raw,{role="bee_storage",slot=slot})
      if slot==role.reserved_slot then
        if not decoded or decoded.caste~="drone" or decoded.scanned~=true then
          return nil,"reserved template must be an analyzed drone: "..tostring(decode_err or "wrong caste or unscanned")
        end
        local count,count_err=physical_count(raw)
        if not count then return nil,"reserved template slot: "..count_err end
        initial_bee_count=initial_bee_count+count
        reserved_template=decoded
        reserved_template_count=count
      elseif not (decoded and decoded.scanned==true) then
        local transport,identify_err=self.driver.identify_stack(raw,{role="bee_storage",slot=slot},self)
        if not transport then
          if decode_err=="not a bee" then
            -- Non-bee items are left untouched in the storage chest.
          else
            return nil,"bee_storage slot "..slot..": "..tostring(identify_err or decode_err)
          end
        else
          pending[#pending+1]={slot=slot,size=transport.size,caste=transport.caste}
          initial_bee_count=initial_bee_count+(transport.size or 1)
        end
      elseif decoded and decoded.scanned==true then
        local count,count_err=physical_count(raw)
        if not count then return nil,"bee_storage slot "..slot..": "..count_err end
        initial_bee_count=initial_bee_count+count
      end
    end
  end

  for _,item in ipairs(pending) do
    local raw,read_err=self:raw_stack("bee_storage",item.slot)
    if read_err then return nil,read_err end
    if not raw then
      return nil,"pending bee_storage slot "..item.slot.." became empty before scanner submission"
    end
    local decoded,decode_err=self:decode(raw,{role="bee_storage",slot=item.slot})
    if decoded and decoded.scanned==true then
      -- A previous conduit return may already have completed this physical slot.
    else
      local transport,identify_err=self.driver.identify_stack(raw,{role="bee_storage",slot=item.slot},self)
      if not transport then
        return nil,"pending bee_storage slot "..item.slot.." is no longer an identifiable bee: "
          ..tostring(identify_err or decode_err)
      end
      local scanned,scan_err=self:scan_bee(transport)
      if not scanned then return nil,"scanning bee_storage slot "..item.slot.." failed: "..tostring(scan_err) end
      if scanned.safe~=true or scanned.complete~=true or scanned.scanned~=true
        or scanned.location~="bee_storage" then
        return nil,scanned.error or "storage analysis did not complete through the scanner and Item Conduit"
      end
    end
  end
  local final_snapshot,final_err=self:snapshot_storage()
  if not final_snapshot then return nil,"post-scan storage verification failed: "..tostring(final_err) end
  local final_bee_count=0
  for _,entry in ipairs(final_snapshot.bees or {}) do
    final_bee_count=final_bee_count+(entry.size or (entry.observed_bee and entry.observed_bee.size) or 0)
  end
  if final_bee_count~=initial_bee_count then
    return nil,"storage scan batch changed physical bee count from "..initial_bee_count.." to "..final_bee_count
  end
  local princess_count,queen_count=0,0
  for _,bee in ipairs(final_snapshot.bees or {}) do
    local count=bee.size or 1
    local caste=bee.caste or (bee.observed_bee and bee.observed_bee.caste)
    if caste=="princess" then princess_count=princess_count+count
    elseif caste=="queen" then queen_count=queen_count+count end
  end
  if princess_count+queen_count==0 then
    print("[Scanner] No princesses or queens found in bee_storage.")
  else
    print("[Scanner] Found "..princess_count.." princess(es) and "..queen_count.." queen(s) in bee_storage.")
  end
  self._last_snapshot=final_snapshot
  if #pending==0 then return true,nil,final_snapshot end
  local separated,separate_err=self:separate_template_excess(reserved_template_count,reserved_template,final_snapshot)
  if not separated then return nil,"reserved template protection failed: "..tostring(separate_err) end
  self._last_snapshot=final_snapshot
  print("[Scanner] Storage batch complete: "..#pending.." stack(s), "..final_bee_count.." physical bee(s) verified")
  return true,nil,final_snapshot
end

local function active_genome(bee)
  local genome = type(bee) == "table" and bee.genome or nil
  if type(genome) ~= "table" then return {} end
  if type(genome.active) == "table" then return genome.active end
  if type(genome.inactive) == "table" then return genome.inactive end
  return {}
end

local function drone_quality(bee)
  local genome = active_genome(bee)
  return {
    speed = tonumber(genome.speed) or 0,
    lifespan = tonumber(genome.lifespan) or 0,
    temp_tol = tolerance_width(genome.temperatureTolerance),
    hum_tol = tolerance_width(genome.humidityTolerance)
  }
end

local function better_drone(a, b)
  local x, y = a.quality, b.quality
  if x.speed ~= y.speed then return x.speed > y.speed end
  if x.lifespan ~= y.lifespan then return x.lifespan < y.lifespan end
  if x.temp_tol ~= y.temp_tol then return x.temp_tol > y.temp_tol end
  if x.hum_tol ~= y.hum_tol then return x.hum_tol > y.hum_tol end
  return a.slot < b.slot
end

function Adapter:sort_clean_storage(options)
  options = options or {}
  local storage, storage_err = self:role("bee_storage")
  if not storage then return nil, storage_err end
  local overflow, overflow_err = self:role("overflow_storage")
  if not overflow then
    return nil, "overflow_storage role is not configured: " .. tostring(overflow_err)
  end
  local keep_limit = tonumber(options.keep_per_species or storage.keep_per_species or 3)
  if not util.finite_integer(keep_limit, 1) then
    return nil, "keep_per_species must be a finite positive integer"
  end
  local size, size_err = self:invoke(storage.address, "getInventorySize", storage.side)
  if not util.finite_integer(size, 1) then
    return nil, "cannot observe bee_storage size: " .. tostring(size_err)
  end

  print("[Sort] Scanning bee_storage (" .. size .. " slots, keep max " .. keep_limit .. " pure drones per species)")

  local entries, owned_pure = {}, {}
  local total_bees = 0
  for slot = 1, size do
        if slot ~= storage.reserved_slot then
      local raw, raw_err = self:raw_stack("bee_storage", slot)
      if raw_err then return nil, raw_err end
      if raw then
        local decoded, decode_err = self:decode(raw, {role="bee_storage", slot=slot})
        if decoded then
          local bee, bee_err = Inventory.bee(decoded, {inventory="bee_storage", slot=slot})
          if not bee then return nil, "bee_storage slot " .. slot .. ": " .. bee_err end
          local count = tonumber(decoded.size) or stack_size(raw) or 1
          bee.size = count
          bee.maxSize = tonumber(decoded.maxSize) or math.max(count, 64)
          local allowed, climate_reason = self:climate_allowed(decoded)
          local entry = {
            slot=slot, bee=bee, decoded=decoded, size=count,
            allowed=allowed, climate_reason=climate_reason,
            quality=drone_quality(bee)
          }
          entries[#entries + 1] = entry
          total_bees = total_bees + count
          if decoded.active == decoded.inactive and type(decoded.active) == "string" then
            owned_pure[decoded.active] = true
          end
        elseif decode_err ~= "not a bee" then
          print("[Sort] Leaving bee_storage slot " .. slot .. " untouched: " .. tostring(decode_err))
        end
      end
    end
  end

  local known_species = options.known_species or options.collection or self._collection
  local explicit_needed = options.needed_species or self._needed_species
  local function is_needed(uid)
    if type(uid) ~= "string" then return false end
    if type(explicit_needed) == "table" then return explicit_needed[uid] == true end
    if type(known_species) == "table" then return known_species[uid] ~= true end
    return owned_pure[uid] ~= true
  end

  local to_move, pure_groups = {}, {}
  local kept_count = 0
  for _, entry in ipairs(entries) do
    local bee = entry.bee
    local move_reason
    if entry.allowed == false then
      move_reason = "climate incompatible: " .. tostring(entry.climate_reason)
    elseif bee.caste == "princess" or bee.caste == "queen" then
      -- Compatible princesses/queens are never moved.
      move_reason = nil
    elseif bee.caste == "drone" then
      if bee.active == bee.inactive then
        pure_groups[bee.active] = pure_groups[bee.active] or {}
        pure_groups[bee.active][#pure_groups[bee.active] + 1] = entry
      elseif not (is_needed(bee.active) or is_needed(bee.inactive)) then
        move_reason = "hybrid genes are not needed for undiscovered species"
      end
    end
    if move_reason then
      to_move[#to_move + 1] = {slot=entry.slot, count=entry.size, bee=bee, reason=move_reason}
    else
      kept_count = kept_count + entry.size
    end
  end

  for uid, group in pairs(pure_groups) do
    table.sort(group, better_drone)
    local kept_for_species = 0
    for _, entry in ipairs(group) do
      if kept_for_species >= keep_limit then
        to_move[#to_move + 1] = {
          slot=entry.slot, count=entry.size, bee=entry.bee,
          reason="pure drone quota exceeded for " .. tostring(uid)
        }
      elseif kept_for_species + entry.size > keep_limit then
        local excess = kept_for_species + entry.size - keep_limit
        to_move[#to_move + 1] = {
          slot=entry.slot, count=excess, bee=entry.bee,
          reason="pure drone quota exceeded for " .. tostring(uid)
        }
        print(string.format("[Sort] Keeping best pure %s drone in slot %d; moving %d excess",
          tostring(uid), entry.slot, excess))
        kept_for_species = keep_limit
      else
        kept_for_species = kept_for_species + entry.size
        print(string.format("[Sort] Keeping pure %s drone in slot %d (speed %.2f, lifespan %s)",
          tostring(uid), entry.slot, entry.quality.speed, tostring(entry.quality.lifespan)))
      end
    end
  end

  table.sort(to_move, function(a, b) return a.slot < b.slot end)
  local moved_total = 0
  for _, item in ipairs(to_move) do
    print(string.format("[Sort] Moving %s (active=%s inactive=%s) x%d from bee_storage slot %d to overflow_storage: %s",
      tostring(item.bee.caste), tostring(item.bee.active), tostring(item.bee.inactive),
      item.count, item.slot, item.reason))
    local destination, move_err = self:move_to_overflow("bee_storage", item.slot, item.count)
    if not destination then
      local message = "overflow_storage is full or unavailable: " .. tostring(move_err)
      print("[Sort] STOPPED: " .. message)
      return nil, message, {moved=moved_total, kept=kept_count, total=total_bees}
    end
    moved_total = moved_total + item.count
    kept_count = kept_count - item.count
  end

  print("[Sort] Done: kept " .. kept_count .. " bee(s), moved " .. moved_total
    .. " bee(s) to overflow_storage (checked " .. total_bees .. " bee(s))")
  return {moved=moved_total, kept=kept_count, total=total_bees, overflow_storage_moved=moved_total}
end

function Adapter:scan_bee(bee)
  local result, err = self.driver.scan_generation(self, bee, self.config.limits.scanning)
  if not result then return nil, "scan failed for bee in " .. tostring(bee.inventory) .. " slot " .. tostring(bee.slot) .. ": " .. tostring(err) end
  if type(result)=="table"and type(result.identity)=="table"and bee.active and(result.identity.caste~=bee.caste or result.identity.active~=bee.active or result.identity.inactive~=bee.inactive)then
    return nil,"scanner output identity does not match its input; reported location: "..tostring(result.location or"unknown")
  end
  return result
end

local function preflight_attestation(self, step, diagnostic, route_failure)
  for _, name in ipairs({"scanner", "breeder", "recovery"}) do
    local role = self.config.roles[name]
    for _, slot in ipairs(role_slots(role)) do
      local raw, read_err = self:raw_stack(name, slot)
      if read_err then
        return nil, diagnostic .. "; cannot prove preflight storage state: " .. tostring(read_err)
      end
      if raw then
        return nil, diagnostic .. "; cannot claim safe preflight rejection while a bee may remain in " .. name .. " slot " .. slot
      end
    end
  end
  return {
    operation="breeding", safe=true, complete=false, uid=step.uid,
    location="bee_storage", outputs={}, route_failure=route_failure or "deterministic",
    error=diagnostic, diagnostic=diagnostic
  }
end

function Adapter:produce_species(step, archive_minimum)
  local foundations, foundation_list = {}, {}
  for _, condition in ipairs(step.route.conditions or {}) do
    if not condition.satisfied then
      local description = tostring(condition.description or condition.identity or "unknown mutation condition")
      if not condition.foundation or not self.foundation then
        print("[Skip] Mutation " .. tostring(step.uid) .. " skipped: unmet mutation condition: " .. description)
        return preflight_attestation(self, step, "unmet mutation condition: " .. description)
      end
      if type(condition.foundation) ~= "string" or condition.foundation == "" then
        print("[Skip] Mutation " .. tostring(step.uid) .. " skipped: foundation condition has no exact block identity: " .. description)
        return preflight_attestation(self, step, "foundation mutation condition has no exact block identity: " .. description)
      end
      if not foundations[condition.foundation] then
        foundations[condition.foundation] = true
        foundation_list[#foundation_list + 1] = condition.foundation
      end
    end
  end
  table.sort(foundation_list)
  if #foundation_list > 1 then
    return preflight_attestation(self, step, "conflicting foundation mutation conditions require different blocks: " .. table.concat(foundation_list, ", "))
  end
  if foundation_list[1] then
    local ok, err, failure = self.foundation:request(foundation_list[1])
    if not ok then
      local classification=failure=="transient"and"transient"or"deterministic"
      return preflight_attestation(self, step, "foundation mutation condition failed: " .. tostring(err),classification)
    end
  end
  local snapshot, snapshot_err = self:snapshot_storage()
  if not snapshot then return nil, snapshot_err end
  local princesses = Inventory.find(snapshot, function(bee) return bee.caste == "princess" and bee.active == step.orientation.princess end)
  if not princesses[1] then return nil, "selected mutation princess is no longer in known storage" end
  local drone,drone_err=Inventory.spendable_drone(snapshot,step.orientation.drone,archive_minimum)
  if not drone then return preflight_attestation(self,step,"selected mutation drone is unavailable: "..tostring(drone_err))end
  step.princess, step.drone = princesses[1], drone
  return self.driver.breed_generation(self, step, self.config.limits.breeding)
end

function Adapter:expand_archive(uid, target, princess, drone)
  return self.driver.breed_generation(self, {uid=uid, archive_uid=uid, target=target, princess=princess, drone=drone}, self.config.limits.archive)
end
function Adapter:convert_one(uid, princess, drone)
  return self.driver.convert_generation(self, uid, princess, drone, self.config.limits.conversion)
end
function Adapter:imprint_one(uid, template, princess, donor)
  return self.driver.imprint_generation(self, uid, template, self.config.limits.imprint, princess, donor)
end

return Adapter