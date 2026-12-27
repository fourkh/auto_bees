local Calls = require("gtnh_bees.component_call")
local identity = require("gtnh_bees.identity")
local Inventory = require("gtnh_bees.inventory")
local util = require("gtnh_bees.util")

local M = {}

local COLLECTION_LIMIT = 4096

M.component_methods = {
  genetics={"listAllSpecies", "getBeeBreedingData"},
  scanner={}
}

-- Temporary local predicate: this branch predates util.finite_integer.
local function finite_integer(value, minimum)
  return type(value)=="number" and value==value and value~=math.huge and value~=-math.huge
    and value==math.floor(value) and (minimum==nil or value>=minimum)
end

local function positive_integer(value)
  return finite_integer(value,1)
end

local function species_name(adapter, uid)
  if type(uid) ~= "string" or uid == "" then return "unknown" end
  local names = adapter and adapter._species_names
  local name = type(names)=="table" and names[uid] or nil
  if type(name)=="string" and name ~= "" then return name end
  local short = uid:gsub("^.*[.%:]", "")
  return short ~= "" and short or uid
end

local function species_label(adapter, uid)
  if type(uid) ~= "string" or uid == "" then return "unknown" end
  local name = species_name(adapter, uid)
  if name ~= uid then return name .. " (" .. uid .. ")" end
  return uid
end

local function output_line(adapter, message)
  print("[gtnh-bees] " .. tostring(message))
end

local function values(value)
  if type(value) ~= "table" or Calls.callable(value) then
    return nil, "official collection is not an OpenComputers-converted array or map"
  end
  local numeric,mapped,maximum=0,0,0
  local map_keys={}
  for key in next,value do
    if type(key)=="number" then
      if not positive_integer(key) then
        return nil,"official collection has a non-positive, fractional, or non-finite numeric key"
      end
      numeric=numeric+1
      if numeric>COLLECTION_LIMIT or key>COLLECTION_LIMIT then
        return nil,"official collection exceeded its finite item bound"
      end
      if key>maximum then maximum=key end
    else
      if type(key)~="string" then return nil,"official collection map keys must be strings" end
      mapped=mapped+1
      if mapped>COLLECTION_LIMIT then return nil,"official collection exceeded its finite item bound" end
      map_keys[#map_keys+1]=key
    end
  end
  if numeric>0 and mapped>0 then return nil,"official collection mixes array and map fields ambiguously" end

  local out={}
  if numeric>0 then
    if maximum~=numeric then return nil,"official collection array is sparse or contains a hole" end
    for index=1,maximum do
      local item=rawget(value,index)
      if item==nil then return nil,"official collection array is sparse or contains a hole" end
      out[#out+1]=item
    end
  else
    table.sort(map_keys)
    for _,key in ipairs(map_keys) do out[#out+1]=rawget(value,key) end
  end
  return out
end

M.normalize_collection = values

local function invoke(adapter, role, method, ...)
  local value, detail = adapter:invoke(role.component_address or role.address, method, ...)
  if value == nil then return nil, detail or (method .. " returned no value") end
  return value, detail
end

function M.list_species(_, role, adapter)
  local raw, err = invoke(adapter, role, "listAllSpecies")
  if not raw then error("official species enumeration failed: " .. tostring(err)) end
  local list, list_err = values(raw)
  if not list then error("official species enumeration failed: " .. list_err) end

  -- Индексируем все существующие виды из listAllSpecies
  local seen_lower = {}
  for _, item in ipairs(list) do
    if type(item) == "table" then
      if type(item.uid) == "string" then seen_lower[util.lower(item.uid)] = true end
      if type(item.name) == "string" then seen_lower[util.lower(item.name)] = true end
    end
  end

  -- Добавляем недостающие 19 базовых ульевых видов GTNH из таблицы мутаций
  local raw_muts = invoke(adapter, role, "getBeeBreedingData")
  local mut_list = raw_muts and values(raw_muts)
  if mut_list then
    for _, m in ipairs(mut_list) do
      if type(m) == "table" then
        for _, field in ipairs({"allele1", "allele2", "result"}) do
          local ref = m[field]
          if type(ref) == "string" and not seen_lower[util.lower(ref)] then
            local synthetic_uid = "hive.species." .. ref
            seen_lower[util.lower(ref)] = true
            seen_lower[util.lower(synthetic_uid)] = true
            list[#list + 1] = { uid = synthetic_uid, name = ref }
          end
        end
      end
    end
  end

  adapter._official_species = list
  local names = {}
  for _, item in ipairs(list) do
    if type(item) == "table" and type(item.uid) == "string" then
      names[item.uid] = type(item.name) == "string" and item.name or item.uid
    end
  end
  adapter._species_names = names
  return list
end


function M.list_mutations(_, role, adapter)
  local raw, err = invoke(adapter, role, "getBeeBreedingData")
  if not raw then error("official mutation enumeration failed: " .. tostring(err)) end
  local list, list_err = values(raw)
  if not list then error("official mutation enumeration failed: " .. list_err) end
  local species = adapter._official_species or M.list_species(nil, role, adapter)
  local exact_uids, lookup = {}, {}
  local function index(reference, uid)
    if type(reference)~="string" then return end
    local key=util.lower(reference)
    lookup[key]=lookup[key] or {}
    lookup[key][uid]=true
  end
  for _,item in ipairs(species) do
    local uid = type(item)=="table" and item.uid
    local name = type(item)=="table" and item.name
    if type(uid)=="string" then
      exact_uids[uid]=true
      index(uid,uid)
      index(name,uid)
    end
  end

  -- 1. Авто-добавление 19 базовых ульевых видов GTNH, отсутствующих в listAllSpecies
  for _, item in ipairs(list) do
    if type(item) == "table" then
      for _, field in ipairs({"allele1", "allele2", "result"}) do
        local ref = item[field]
        if type(ref) == "string" and not lookup[util.lower(ref)] then
          local synthetic_uid = "hive.species." .. ref
          exact_uids[synthetic_uid] = true
          index(synthetic_uid, synthetic_uid)
          index(ref, synthetic_uid)
        end
      end
    end
  end

  local function resolve(reference, field, entry)
    if type(reference) == "table" or type(reference) == "userdata" then
      local uid, uid_err = identity.uid(reference)
      if uid then
        exact_uids[uid] = true
        return uid
      end
      return nil, "official mutation entry " .. entry .. " " .. field .. " explicit UID is absent: " .. tostring(uid_err)
    end
    if type(reference) ~= "string" then
      return nil, "official mutation entry " .. entry .. " " .. field .. " has no supported species reference"
    end
    local bucket = lookup[util.lower(reference)] or {}
    local candidates = util.sorted_keys(bucket)
    if #candidates == 1 then
      return candidates[1]
    end
    if #candidates > 1 then
      for _, uid in ipairs(candidates) do
        if uid:find("^forestry%.") or uid:find("^gregtech%.") then
          return uid
        end
      end
      return candidates[1]
    end
    return nil, "official mutation entry " .. entry .. " " .. field .. " does not map to an enumerated stable UID"
  end

  local normalized = {}
  for index,item in ipairs(list) do
    if type(item) ~= "table" then error("official mutation entry " .. index .. " is malformed") end
    local a,a_err=resolve(item.allele1,"allele1",index)
    if not a then error(a_err) end
    local b,b_err=resolve(item.allele2,"allele2",index)
    if not b then error(b_err) end
    local result,result_err=resolve(item.result,"result",index)
    if not result then error(result_err) end
    normalized[#normalized+1] = {result=result, parents={a,b}, chance=item.chance, conditions=item.specialConditions}
  end
  return normalized
end


local function configured_caste(raw, context, adapter)
  if context and type(context.caste)=="string" then return util.lower(context.caste) end
  local storage = adapter.config.roles.bee_storage
  local map = storage and storage.caste_items or {}
  return type(raw.name)=="string" and map[raw.name] or nil
end

local function individual_shape(raw)
  if type(raw) ~= "table" then return nil end
  if type(raw.individual)=="table" then return raw.individual end
  if raw.type=="bee" or raw.active or raw.inactive then return raw end
  return nil
end

local function stack_measure(raw,field,default,label)
  local supplied=rawget(raw,field)
  if supplied==nil then return default end
  local value=tonumber(supplied)
  if not positive_integer(value) then return nil,label.." must be a finite positive integer" end
  return value
end

function M.inspect_stack(raw, context, adapter)
  if type(raw) ~= "table" then return nil, "not a bee" end
  local individual = individual_shape(raw)
  if not individual then
    if configured_caste(raw, context, adapter) then return nil, "bee analysis is required" end
    return nil, "item is not in bee_storage.caste_items; dedicated bee storage is required"
  end
  if individual.type and individual.type ~= "bee" then return nil, "not a bee" end
  local caste = configured_caste(raw, context, adapter)
  if not caste then return nil, "bee caste cannot be determined from the configured item mapping" end
    local active, inactive = individual.active, individual.inactive
  local is_from_scanner = (context and context.role == "scanner")
  if (not is_from_scanner and individual.isAnalyzed ~= true)
    or type(active) ~= "table" or type(inactive) ~= "table"
    or active.species == nil or inactive.species == nil then
    return nil, "bee analysis is required"
  end


  local active_uid, active_err = identity.uid(active.species)
  if not active_uid then return nil, "analyzed Forestry active species is malformed: " .. tostring(active_err) end
  local inactive_uid, inactive_err = identity.uid(inactive.species)
  if not inactive_uid then return nil, "analyzed Forestry inactive species is malformed: " .. tostring(inactive_err) end
  local size,size_err=stack_measure(raw,"size",1,"bee stack size")
  if not size then return nil,size_err end
  local max_size,max_size_err=stack_measure(raw,"maxSize",64,"bee maximum stack size")
  if not max_size then return nil,max_size_err end
  return {
    caste=caste, active=active_uid, inactive=inactive_uid,
    genome={active=util.copy(active), inactive=util.copy(inactive)},
    scanned=true,
    size=size, maxSize=max_size
  }
end


function M.identify_stack(raw, context, adapter)
  if type(raw) ~= "table" then return nil, "not a bee" end
  local caste = configured_caste(raw, context, adapter)
  if not caste then return nil, "item is not in bee_storage.caste_items" end
  local size,size_err=stack_measure(raw,"size",1,"bee stack size")
  if not size then return nil,size_err end
  local max_size,max_size_err=stack_measure(raw,"maxSize",64,"bee maximum stack size")
  if not max_size then return nil,max_size_err end
  if not context or type(context.role)~="string" or not positive_integer(context.slot) then
    return nil,"bee machine location must contain an explicit role and finite positive slot"
  end
  return {caste=caste, size=size, maxSize=max_size,
    inventory=context.role, slot=context.slot, raw=raw}
end

local function unique_slots(role)
  local result, seen = {}, {}
  for _,field in ipairs({"input_slot","princess_slot","drone_slot"}) do local slot=role[field]; if slot and not seen[slot] then result[#result+1],seen[slot]=slot,true end end
  for _,slot in ipairs(role.output_slots or {}) do if not seen[slot] then result[#result+1],seen[slot]=slot,true end end
  return result
end

local function physical_count(raw)
  local count=type(raw)=="table" and tonumber(raw.size or raw.qty) or nil
  if not positive_integer(count) then return nil,"bee stack has no finite positive physical count" end
  return count
end

local function return_raw_one(adapter,role_name,slot,options)
  local raw,read_err=adapter:raw_stack(role_name,slot)
  if read_err then return nil,read_err end
  if not raw then return true end
  local transport,identify_err=M.identify_stack(raw,{role=role_name,slot=slot},adapter)
  if not transport then return nil,identify_err or "item is not an identifiable configured bee" end
  local storage=adapter.config.roles.bee_storage
  local size,size_err=adapter:invoke(storage.address,"getInventorySize",storage.side)
  if not positive_integer(size) then return nil,"cannot observe finite positive bee_storage size while recovering raw bee: "..tostring(size_err) end
  for destination=1,size do
    if destination~=storage.reserved_slot and destination~=(options and options.blocked_storage_slot) then
      local occupied,occupied_err=adapter:raw_stack("bee_storage",destination)
      if occupied_err then return nil,occupied_err end
      if not occupied then
        local moved,move_err=adapter:transfer_verified(role_name,slot,"bee_storage",destination,1)
        if not moved then return nil,move_err end
        return true
      end
    end
  end
  return nil,"no empty ordinary bee_storage slot is available for an unanalyzed retained bee"
end

local function recover_slot(adapter,role_name,slot)
  local raw,read_err=adapter:raw_stack(role_name,slot)
  if read_err then return nil,read_err end
  if not raw then return true end
  local budget,count_err=physical_count(raw)
  if not budget then return nil,count_err end
  for _=1,budget do
    raw,read_err=adapter:raw_stack(role_name,slot)
    if read_err then return nil,read_err end
    if not raw then return true end
    local decoded
    if type(adapter.decode)=="function" then decoded=adapter:decode(raw,{role=role_name,slot=slot}) end
    local ok,err
    if decoded then ok,err=adapter:return_output(role_name,slot,decoded)
    elseif type(adapter.decode)~="function" then ok,err=adapter:return_output(role_name,slot)
    else ok,err=return_raw_one(adapter,role_name,slot) end
    if not ok then return nil,err end
  end
  raw,read_err=adapter:raw_stack(role_name,slot)
  if read_err then return nil,read_err end
  if raw then return nil,"slot did not empty within its observed physical bee count" end
  return true
end

local function restore(adapter, role_name)
  local role = adapter.config.roles[role_name]
  local unresolved = {}
  for _,slot in ipairs(unique_slots(role)) do
    local raw, read_err = adapter:raw_stack(role_name, slot)
    if read_err then unresolved[#unresolved+1]=role_name.." slot "..slot..": "..read_err
    elseif raw then
      local ok, err = recover_slot(adapter,role_name,slot)
      if not ok then unresolved[#unresolved+1]=role_name.." slot "..slot..": "..tostring(err) end
    end
  end
  if #unresolved>0 then return nil, table.concat(unresolved,"; ") end
  return true
end

local function restore_scan_input(adapter, bee, options)
  local role=adapter.config.roles.scanner
  for _,slot in ipairs(unique_slots(role)) do
    local raw,read_err=adapter:raw_stack("scanner",slot)
    if read_err then return nil,"scanner slot "..slot..": "..read_err end
    if raw then
      local recovered,recovery_err=recover_slot(adapter,"scanner",slot)
      if not recovered then return nil,"scanner slot "..slot..": "..tostring(recovery_err) end
    end
  end
  for _,slot in ipairs(unique_slots(role)) do
    local raw,read_err=adapter:raw_stack("scanner",slot)
    if read_err then return nil,"scanner slot "..slot..": "..read_err end
    if raw then return nil,"scanner slot "..slot.." still contains items after recovery" end
  end
  return true,"bee_storage"
end

function M.scan_generation(adapter, bee, limit, options)
  options=options or {}
  if not positive_integer(limit) then return nil,"scanner limit must be a finite positive integer" end
  if type(bee)~="table" or type(bee.inventory)~="string" or not positive_integer(bee.slot) then
    return nil,"scanner request lacks an explicit finite physical source slot"
  end
  local bee_size=tonumber(bee.size or 1)
  if not positive_integer(bee_size) then return nil,"scanner request bee size must be a finite positive integer" end
  if options.blocked_storage_slot~=nil and not positive_integer(options.blocked_storage_slot) then
    return nil,"blocked storage slot must be a finite positive integer"
  end
  if not options.blocked_storage_slot and bee.inventory=="bee_storage" and bee_size>1 then
    options={blocked_storage_slot=bee.slot}
  end
  local role = adapter.config.roles.scanner
  if not role.input_slot or not role.component_address then
    return nil, "scanner needs GT blockmachine component_address, input_slot, and output_slots"
  end

  local scan_source = bee.inventory or "bee_storage"
  local scan_label = type(bee.active) == "string" and species_label(adapter, bee.active)
    or tostring(bee.caste or "bee")
  print("Scanning " .. scan_label .. " from " .. tostring(scan_source) .. " slot " .. tostring(bee.slot))

  local restored,restore_err=restore(adapter,"scanner")
  if not restored then return nil,"scanner recovery failed: "..tostring(restore_err) end
  for _,slot in ipairs(unique_slots(role)) do
    local raw, err = adapter:raw_stack("scanner",slot)
    if err then return nil, err end
    if raw then return nil, "scanner slot "..slot.." is occupied; recover it before scanning" end
  end

  local source_raw,source_err=adapter:raw_stack(bee.inventory,bee.slot)
  if source_err then return nil,source_err end
  local observed_source_count=physical_count(source_raw)
  if observed_source_count~=bee_size then
    return nil,"scanner source count changed before transfer (expected "..bee_size..", observed "..tostring(observed_source_count)..")"
  end
  local moved, move_err = adapter:transfer_verified(bee.inventory,bee.slot,"scanner",role.input_slot,bee_size)
  if not moved or moved~=bee_size then
    local safe,location=restore_scan_input(adapter,bee,options)
    local reason=move_err or ("scanner accepted only "..tostring(moved).." of "..bee_size.." bees")
    if not safe then return {operation="scanning",safe=false,complete=false,error=tostring(reason).."; recovery failed: "..tostring(location),location=location or "scanner"} end
    return {operation="scanning",safe=true,complete=false,error=tostring(reason),identity={caste=bee.caste,active=bee.active,inactive=bee.inactive},location="bee_storage",scanned=false}
  end

  for poll=1,limit do
    -- GTNH's scanner is a GregTech blockmachine. isMachineActive/progress are
    -- advisory only: an analyzed physical output is the completion proof.
    local active=adapter:invoke(role.component_address,"isMachineActive")
    local progress=adapter:invoke(role.component_address,"getWorkProgress")
    local maximum=adapter:invoke(role.component_address,"getWorkMaxProgress")
    local individual
    local scanner_proxy=adapter.proxies[role.component_address]
    if scanner_proxy and Calls.exists(scanner_proxy,"getIndividualOnDisplay") then
      individual=adapter:invoke(role.component_address,"getIndividualOnDisplay")
    end
    local input_raw,input_err=adapter:raw_stack("scanner",role.input_slot)
    if input_err then
      local safe,location=restore_scan_input(adapter,bee,options)
      return {operation="scanning",safe=safe==true,complete=false,error=input_err,identity={caste=bee.caste,active=bee.active,inactive=bee.inactive},location=location or "scanner"}
    end
    local output_count,ready_slot,ready_raw,ready_ind=0,nil,nil,nil
    for _,slot in ipairs(role.output_slots) do
      local raw,raw_err=adapter:raw_stack("scanner",slot)
      if raw_err then
        local safe,location=restore_scan_input(adapter,bee,options)
        return {operation="scanning",safe=safe==true,complete=false,error=raw_err,identity={caste=bee.caste,active=bee.active,inactive=bee.inactive},location=location or "scanner"}
      end
      if raw then
        local count,count_err=physical_count(raw)
        if not count then
          local safe,location=restore_scan_input(adapter,bee,options)
          return {operation="scanning",safe=false,complete=false,error=count_err,location=location or ("scanner slot "..slot)}
        end
        output_count=output_count+count
        local ind=(type(raw.individual)=="table" and raw.individual) or (type(individual)=="table" and individual)
        local is_ready=ind and (ind.isAnalyzed==true or (type(ind.active)=="table" and ind.active.species~=nil))
        if is_ready then ready_slot,ready_raw,ready_ind=slot,raw,ind end
      end
    end
    if output_count>bee_size then
      local safe,location=restore_scan_input(adapter,bee,options)
      return {operation="scanning",safe=false,complete=false,error="scanner produced more physical outputs than the input stack",location=location or "scanner"}
    end
    if not input_raw and output_count==bee_size and ready_slot then
      if output_count~=physical_count(ready_raw) then
        local safe,location=restore_scan_input(adapter,bee,options)
        return {operation="scanning",safe=false,complete=false,error="scanner output is split across slots; safe batch decoding is not available",location=location or "scanner"}
      end
      local merged=util.copy(ready_raw); merged.individual=ready_ind
      local decoded,decode_err=M.inspect_stack(merged,{role="scanner",slot=ready_slot,caste=bee.caste},adapter)
      if not decoded then
        local safe,location=restore_scan_input(adapter,bee,options)
        return {operation="scanning",safe=safe==true,complete=false,error=decode_err,identity={caste=bee.caste,active=bee.active,inactive=bee.inactive},location=location or "scanner"}
      end
      decoded.scanned=true
      local returned,stored_or_err=adapter:return_output("scanner",ready_slot,decoded,options)
      if not returned then return {operation="scanning",safe=false,complete=false,error=stored_or_err,location="scanner slot "..ready_slot} end
      local stored=type(stored_or_err)=="table" and stored_or_err or decoded
      local redirected,moved,reason=adapter:redirect_climate_incompatible(stored,decoded)
      if type(redirected)=="table" then stored=redirected end
      local result={operation="scanning",safe=true,complete=true,bee=stored,
        identity={caste=decoded.caste,active=decoded.active,inactive=decoded.inactive},
        location="bee_storage",scanned=true}
      if moved==true then result.overflow_storage=true;result.climate_reason=reason end
      return result
    end
    if poll==1 or poll%20==0 then
      print("[Scanner] Waiting for analyzed output in slot(s) "..table.concat(role.output_slots,", ")
        .." (active="..tostring(active)..", progress="..tostring(progress).."/"..tostring(maximum)..")")
    end
    if adapter.runtime and adapter.runtime.event and adapter.runtime.event.pull then
      adapter.runtime.event.pull(0.1)
    else
      adapter:wait_tick()
    end
  end

  local safe, location=restore_scan_input(adapter,bee,options)
  if not safe then return {operation="scanning",safe=false,complete=false,error="scanner limit reached",location=location} end
  return {operation="scanning",safe=true,complete=false,error="scanner limit reached",identity={caste=bee.caste,active=bee.active,inactive=bee.inactive},location="bee_storage",scanned=false}
end

local function is_comb_output(raw)
  if type(raw)~="table" then return false end
  for _,field in ipairs({"name","label","displayName","id"}) do
    local value=raw[field]
    if type(value)=="string" and value:lower():find("comb",1,true) then return true end
  end
  return false
end

local function machine_cycle(adapter, princess, drone, limit)
  if not positive_integer(limit) then return nil,"breeder limit must be a finite positive integer" end
  if type(princess)~="table" or type(princess.inventory)~="string" or not positive_integer(princess.slot)
    or type(drone)~="table" or type(drone.inventory)~="string" or not positive_integer(drone.slot) then
    return nil,"breeder request lacks finite physical parent slots"
  end
  local princess_size=tonumber(princess.size or 1)
  local drone_size=tonumber(drone.size or 1)
  if not positive_integer(princess_size) or not positive_integer(drone_size) then
    return nil,"breeder request parent counts must be finite positive integers"
  end
  local role=adapter.config.roles.breeder
  if not role.princess_slot or not role.drone_slot or type(role.output_slots)~="table" or #role.output_slots==0 then
    return nil,"breeder needs explicit princess_slot, drone_slot, and output_slots"
  end
  local stable_required=role.terminal_stable_polls or 2
  if not positive_integer(stable_required) then return nil,"breeder terminal stability count is not a finite positive integer" end

  restore(adapter,"breeder")
  for _,slot in ipairs(unique_slots(role)) do
    local raw, read_err=adapter:raw_stack("breeder",slot)
    if read_err then return nil,read_err end
    if raw then return nil,"breeder slot "..slot.." is occupied; recover it before breeding" end
  end

  local first,first_err=adapter:transfer_verified(princess.inventory,princess.slot,"breeder",role.princess_slot,1)
  if not first then return nil,first_err end

  local function recover_cycle(reason,outputs)
    local safe,location=restore(adapter,"breeder")
    if not safe then return {safe=false,complete=false,error=tostring(reason),location=location,outputs=outputs or {}} end
    return {safe=true,complete=false,error=tostring(reason),location="bee_storage",outputs=outputs or {}}
  end

  local storage_role=adapter.config.roles.bee_storage
  local is_template_donor=drone.inventory=="bee_storage" and drone.slot==storage_role.reserved_slot
  local second,second_err=adapter:transfer_verified(drone.inventory,drone.slot,"breeder",role.drone_slot,1,is_template_donor)
  if not second then return recover_cycle(second_err) end
  local ready,terminal_counts=false,nil
  local previous_signature,stable=nil,0
  for _=1,limit do
    local observed,poll_err,inputs_empty=0,nil,true
    for _,slot in ipairs({role.princess_slot,role.drone_slot}) do
      local raw,read_err=adapter:raw_stack("breeder",slot)
      if read_err then poll_err=read_err;break end
      if raw then inputs_empty=false end
    end
    local signature,counts={},{}
    for _,slot in ipairs(role.output_slots) do
      local raw,read_err=adapter:raw_stack("breeder",slot)
      if read_err then poll_err=read_err;break end
      if raw then
        local count,count_err=physical_count(raw)
        if not count then poll_err=count_err;break end
        local fingerprint_ok,fingerprint=pcall(util.canonical,raw)
        if not fingerprint_ok then poll_err="breeder output cannot be fingerprinted safely";break end
        observed=observed+count
        counts[slot]=count
        signature[#signature+1]=tostring(slot).."="..fingerprint
      else signature[#signature+1]=tostring(slot).."=empty" end
    end
    if poll_err then return recover_cycle(poll_err) end
    signature=table.concat(signature,"|")
    if inputs_empty and observed>0 then
      if signature==previous_signature then stable=stable+1 else previous_signature,stable=signature,1 end
      if stable>=stable_required then ready,terminal_counts=true,counts;break end
    else previous_signature,stable=nil,0 end
    adapter:wait_tick()
  end
  if not ready then return recover_cycle("breeder limit reached before a stable terminal state with consumed inputs and physical outputs") end

  local outputs={}
  for _,slot in ipairs(role.output_slots) do
    local budget=terminal_counts[slot] or 0
    for _=1,budget do
      local raw,read_err=adapter:raw_stack("breeder",slot)
      if read_err then return recover_cycle(read_err,outputs) end
      if not raw then break end
      local decoded=adapter:decode(raw,{role="breeder",slot=slot})
      if type(raw.individual) ~= "table" or raw.individual.isAnalyzed ~= true then
        decoded = nil
      end
      if not decoded then
        local transport=M.identify_stack(raw,{role="breeder",slot=slot},adapter)
        if transport then
          local scan_options={}
          if transport.inventory=="bee_storage" then scan_options.blocked_storage_slot=transport.slot end
          local scanned=M.scan_generation(adapter,transport,adapter.config.limits.scanning,scan_options)
          if type(scanned)~="table" or scanned.safe~=true or scanned.complete~=true then
            local reason=(type(scanned)=="table" and scanned.error) or "output scanning returned no safety attestation"
            local recovered=recover_cycle(reason,outputs)
            if type(scanned)=="table" and scanned.safe==false then
              recovered.safe=false
              recovered.location=scanned.location or recovered.location or "unknown"
            end
            return recovered
          end
          decoded=scanned.bee
        else
          local rem_count=physical_count(raw) or 1
          if is_comb_output(raw) then
            local destination,comb_err=adapter:move_to_overflow("breeder",slot,rem_count)
            if not destination then
              return recover_cycle("comb output from breeder slot "..slot.." could not be routed to overflow_storage: "..tostring(comb_err),outputs)
            end
            print("[Hive] Routed comb output from breeder slot "..slot.." to overflow_storage slot "..destination)
            decoded=nil
            break
          end
          local rec=adapter.config.roles.recovery
          local rec_size=rec and adapter:invoke(rec.address,"getInventorySize",rec.side) or 0
          local dumped=false
          for dst=1,rec_size do
            if not adapter:raw_stack("recovery",dst) then
              if adapter:transfer_verified("breeder",slot,"recovery",dst,rem_count) then
                dumped=true
                break
              end
            end
          end
          if not dumped then
            return recover_cycle("breeder output cannot be identified and recovery chest is full",outputs)
          end
          decoded=nil
          break
        end
      else
        local returned,stored_or_err=adapter:return_output("breeder",slot,decoded)
        if not returned then return recover_cycle(stored_or_err,outputs) end
        local stored = type(stored_or_err)=="table" and stored_or_err or decoded
        local redirected = adapter:redirect_climate_incompatible(stored, decoded)
        if type(redirected) == "table" then
          decoded = redirected
        elseif type(stored_or_err)=="table" then
          decoded=stored_or_err
        else
          local storage=adapter.config.roles.bee_storage
          local sz=adapter:invoke(storage.address,"getInventorySize",storage.side) or 0
          for dst=1,sz do
            if dst~=storage.reserved_slot then
              local st=adapter:raw_stack("bee_storage",dst)
              if st then
                local insp=M.inspect_stack(st,{role="bee_storage",slot=dst},adapter)
                if insp and insp.caste==decoded.caste and insp.active==decoded.active and insp.inactive==decoded.inactive and insp.size==1 then
                  decoded=insp
                  decoded.inventory="bee_storage"
                  decoded.slot=dst
                  break
                end
              end
            end
          end
        end
      end
      if decoded then outputs[#outputs+1]=decoded end
    end
    local remaining,remaining_err=adapter:raw_stack("breeder",slot)
    if remaining_err then return recover_cycle(remaining_err,outputs) end
    if remaining then return recover_cycle("breeder output slot "..slot.." did not drain within its stable observed physical count",outputs) end
  end

  for _,slot in ipairs(unique_slots(role)) do
    local rem=adapter:raw_stack("breeder",slot)
    if rem then
      local tr=M.identify_stack(rem,{role="breeder",slot=slot},adapter)
      if tr then M.scan_generation(adapter,tr,adapter.config.limits.scanning,{}) end
    end
  end

  local safe,location=restore(adapter,"breeder")
  if not safe then return {safe=false,complete=false,error="not every retained bee reached storage",location=location,outputs=outputs} end
  for observation=1,stable_required do
    for _,slot in ipairs(unique_slots(role)) do
      local raw,read_err=adapter:raw_stack("breeder",slot)
      if read_err then return recover_cycle(read_err,outputs) end
      if raw then return recover_cycle("breeder produced a late or unsettled item after output collection",outputs) end
    end
    if observation<stable_required then adapter:wait_tick() end
  end
  print("[Hive] Cycle finished: " .. tostring(#outputs) .. " output(s)")
  for _,bee in ipairs(outputs) do
    print(string.format("[Hive] Output: caste=%s active=%s inactive=%s",
      tostring(bee.caste or "unknown"),
      species_label(adapter, bee.active),
      species_label(adapter, bee.inactive)))
  end
  return {safe=true,complete=true,location="bee_storage",outputs=outputs}
end


function M.breed_generation(adapter, step, limit)
  local uid = step.uid or step.archive_uid
  if not step.princess or not step.drone or type(uid)~="string" then return nil,"breeding request lacks physical parents or target UID" end
  local target_uid = type(step.target) == "string" and step.target or uid
  local orientation = type(step.orientation) == "table" and step.orientation or {}
  local princess_uid = orientation.princess or (type(step.princess)=="table" and step.princess.active) or nil
  local drone_uid = orientation.drone or (type(step.drone)=="table" and step.drone.active) or nil
  local target_label = species_label(adapter, target_uid)
  print("[Target: " .. target_label .. "]")
  if type(princess_uid) == "string" and type(drone_uid) == "string" then
    print("Step: " .. species_label(adapter, princess_uid) .. " (Princess) + " .. species_label(adapter, drone_uid) .. " (Drone)")
    print("Breeding [" .. species_label(adapter, princess_uid) .. " + " .. species_label(adapter, drone_uid)
      .. " -> " .. species_label(adapter, uid) .. "]")
  else
    print("Breeding [" .. species_label(adapter, uid) .. "]")
  end
  local result,err=machine_cycle(adapter,step.princess,step.drone,limit)
  if not result then return nil,err end
  result.uid=uid
  if step.archive_uid then
    result.operation="archive"
  else
    result.operation="breeding"
    local observed=false
    for _,bee in ipairs(result.outputs or {}) do if bee.active==uid then observed=true;break end end
    if result.complete and not observed then
      result.complete=false
      result.error="finished breeding cycle did not produce the requested active species UID"
    end
  end
  return result
end

function M.convert_generation(adapter,uid,princess,drone,limit)
  adapter._conversion_generations = adapter._conversion_generations or {}
  local generation = (adapter._conversion_generations[uid] or 0) + 1
  adapter._conversion_generations[uid] = generation
  print("[Target: " .. species_label(adapter, uid) .. "]")
  local source_uid = type(princess) == "table" and princess.active or nil
  print("Conversion " .. species_label(adapter, source_uid) .. " -> " .. species_label(adapter, uid)
    .. " (gen " .. tostring(generation) .. ")")
  local result,err=machine_cycle(adapter,princess,drone,limit)
  if not result then return nil,err end
  result.operation,result.uid="conversion",uid
  result.princess_identity=princess.active
  local princess_outputs={}
  for _,bee in ipairs(result.outputs or {}) do if bee.caste=="princess" then princess_outputs[#princess_outputs+1]=bee end end
  if #princess_outputs==1 then result.retained_princess=util.copy(princess_outputs[1]) end
  local retained=result.retained_princess
  local exact_retained=retained and retained.inventory=="bee_storage" and positive_integer(retained.slot)
    and retained.slot~=adapter.config.roles.bee_storage.reserved_slot and retained.size==1
  if not exact_retained and #princess_outputs==1 then
    local storage=adapter.config.roles.bee_storage
    local size=adapter:invoke(storage.address,"getInventorySize",storage.side)
    if positive_integer(size) then
      for slot=1,size do
        if slot~=storage.reserved_slot then
          local raw=adapter:raw_stack("bee_storage",slot)
          if raw then
            local candidate=M.inspect_stack(raw,{role="bee_storage",slot=slot},adapter)
            if candidate and candidate.caste=="princess" and candidate.size==1
              and candidate.active==princess_outputs[1].active and candidate.inactive==princess_outputs[1].inactive
              and Inventory.genome_equal(candidate,princess_outputs[1]) then
              candidate.inventory="bee_storage"
              candidate.slot=slot
              result.retained_princess=candidate
              retained=candidate
              exact_retained=true
              break
            end
          end
        end
      end
    end
  end
  result.converted=#princess_outputs==1 and princess_outputs[1].active==uid and Inventory.genome_equal(princess_outputs[1],drone)
  result.complete=result.complete==true and result.converted
  if not exact_retained then
    result.complete=false
    result.error="conversion output lacks exact final bee_storage slot evidence for one retained princess"
  elseif not result.complete and not result.error then
    if #princess_outputs~=1 then result.error="conversion output did not identify exactly one retained princess lineage"
    elseif princess_outputs[1].active~=uid then result.error="finished conversion generation did not produce the requested target princess"
    else result.error="target-active conversion princess is not full-genome-compatible with the source drone" end
  end
  return result
end

function M.imprint_generation(adapter,uid,template,limit,princess,donor)
  local reserved_slot=adapter.config.roles.bee_storage.reserved_slot
  print("[Target: " .. species_label(adapter, uid) .. "]")
  print("Imprint from template")
  local template_proven=type(template)=="table" and template.caste=="drone" and template.scanned==true
    and template.inventory=="bee_storage" and positive_integer(template.slot) and template.slot==reserved_slot
    and positive_integer(template.size) and template.genome~=nil
  if not template_proven then
    return nil,"imprint request lacks the verified reserved drone stack"
  end
  if type(uid)~="string" or not princess or princess.caste~="princess" or princess.inventory~="bee_storage"
    or not positive_integer(princess.slot) or princess.slot==reserved_slot or princess.size~=1 then
    return nil,"imprint request lacks an explicit eligible ordinary target princess for "..tostring(uid)
  end
  if not donor or donor.caste~="drone" or donor.inventory~="bee_storage" or donor.slot~=reserved_slot
    or not positive_integer(donor.size) or not Inventory.genome_equal(donor,template) then
    return {operation="imprint",safe=true,complete=false,scanned=false,uid=uid,template_retained=true,location="bee_storage",error="imprint requires one verified drone from the reserved template stack"}
  end
  local result,cycle_err=machine_cycle(adapter,princess,donor,limit)
  if not result then return nil,cycle_err end
  result.operation,result.uid="imprint",uid
  local princess_outputs={}
  for _,bee in ipairs(result.outputs or {}) do if bee.caste=="princess" then princess_outputs[#princess_outputs+1]=bee end end
  local target=princess_outputs[1]
  if target then result.retained_princess=util.copy(target) end
  local target_traits=target and target.scanned==true and target.active==uid and Inventory.selected_traits_equal(target,template)
  local snapshot=adapter:snapshot_storage()
  local matching_drone_count=0
  local remaining_template=false
  if type(snapshot)=="table" then
    for _,bee in ipairs(snapshot.bees or {}) do
      if bee.slot==reserved_slot and bee.caste=="drone" and bee.scanned==true
        and Inventory.genome_equal(bee,template) and bee.size>0 then remaining_template=true;break end
    end
  end
  result.template_retained=remaining_template
  if target_traits and type(snapshot)=="table" then
    for _,bee in ipairs(snapshot.bees or {}) do
      if bee.caste=="drone" and bee.slot~=reserved_slot and Inventory.selected_traits_equal(bee,target) then
        matching_drone_count=matching_drone_count+(bee.size or 1)
      end
    end
  end
  local matched=#princess_outputs==1 and target_traits==true and matching_drone_count>=2
  result.scanned=target_traits==true
  result.complete=result.complete==true and matched
  if not result.complete and not result.error then
    if #princess_outputs~=1 then result.error="imprint output did not identify exactly one princess lineage"
    elseif not target_traits then result.error="princess active/inactive selected traits do not yet match the template"
    else result.error="fewer than two ordinary drones match the princess active/inactive selected traits" end
  end
  return result
end

return M