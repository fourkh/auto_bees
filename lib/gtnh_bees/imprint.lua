local util = require("gtnh_bees.util")

local M = {}

-- Forestry has no independent DIURNAL chromosome: day/night preference belongs
-- to the species allele. The species-pair probability therefore covers diurnal;
-- these are the six independent selected trait chromosomes.
local traits = {
  "lifespan", "speed", "temperatureTolerance",
  "nocturnal", "tolerantFlyer", "caveDwelling"
}

local function allele(bee, side, field)
  local genome=type(bee)=="table" and bee.genome or nil
  local chromosome=type(genome)=="table" and genome[side] or nil
  if type(chromosome)=="table" then return rawget(chromosome,field) end
  return nil
end

local function transmission_probability(bee, field, target)
  local active,inactive
  if field=="species" then
    active,inactive=bee.active,bee.inactive
  else
    active,inactive=allele(bee,"active",field),allele(bee,"inactive",field)
  end
  local count=0
  if util.deep_equal(active,target) then count=count+1 end
  if util.deep_equal(inactive,target) then count=count+1 end
  return count/2
end

local function pair_probability(parent1,parent2,field,target1,target2)
  local p1a=transmission_probability(parent1,field,target1)
  local p2a=transmission_probability(parent2,field,target1)
  if util.deep_equal(target1,target2) then return p1a*p2a end
  local p1b=transmission_probability(parent1,field,target2)
  local p2b=transmission_probability(parent2,field,target2)
  return p1a*p2b+p1b*p2a
end

local function better(a,b)
  if not b then return true end
  if a.species~=b.species then return a.species>b.species end
  if a.product~=b.product then return a.product>b.product end
  if a.minimum~=b.minimum then return a.minimum>b.minimum end
  if a.total~=b.total then return a.total>b.total end
  if a.count~=b.count then return a.count>b.count end
  return a.bee.slot<b.bee.slot
end

function M.rank(snapshot,princess,template,target_uid,archive_minimum)
  if type(snapshot)~="table" or type(princess)~="table" or type(template)~="table" then
    return nil,"imprint ranking lacks a verified snapshot or parent genome"
  end
  local template_uid=template.active
  local allowed={[target_uid]=true,[template_uid]=true}
  local pure_counts={[target_uid]=0,[template_uid]=0}
  for _,bee in ipairs(snapshot.bees or{})do
    if bee.caste=="drone" and bee.slot~=snapshot.reserved_slot and bee.active==bee.inactive
      and pure_counts[bee.active]~=nil then
      pure_counts[bee.active]=pure_counts[bee.active]+(bee.size or 0)
    end
  end
  local has_target=princess.active==target_uid or princess.inactive==target_uid
  local has_template=princess.active==template_uid or princess.inactive==template_uid
  local best,ranked=nil,{}
  for _,bee in ipairs(snapshot.bees or{})do
    if bee.slot~=snapshot.reserved_slot and bee.caste=="drone" and bee.scanned==true
      and bee.inventory=="bee_storage" and bee.size and bee.size>0
      and allowed[bee.active] and allowed[bee.inactive] then
      local pure_protected=false
      if target_uid~=template_uid and bee.active==bee.inactive then
        if bee.active==target_uid and has_target and pure_counts[target_uid]<=(archive_minimum or 0) then pure_protected=true end
        if bee.active==template_uid and has_template and pure_counts[template_uid]<=(archive_minimum or 0) then pure_protected=true end
      end
      if not pure_protected then
      local species=pair_probability(princess,bee,"species",target_uid,template_uid)
      -- Chromosome.inheritChromosome randomizes primary/secondary order.
      if target_uid~=template_uid then species=species*0.5 end
      local product,minimum,total=1,1,0
      local per_trait={}
      for _,field in ipairs(traits)do
        local t1,t2=allele(template,"active",field),allele(template,"inactive",field)
        if t1==nil or t2==nil then return nil,"template is missing selected allele '"..field.."'" end
        local probability=pair_probability(princess,bee,field,t1,t2)
        per_trait[field]=probability
        product=product*probability
        if probability<minimum then minimum=probability end
        total=total+probability
      end
      local item={bee=bee,species=species,product=product,joint=species*product,minimum=minimum,total=total,count=bee.size,traits=per_trait}
      ranked[#ranked+1]=item
      if better(item,best)then best=item end
      end
    end
  end
  table.sort(ranked,function(a,b)return better(a,b)end)
  if not best or best.species<=0 then
    return nil,"no ordinary drone can produce the required target/template species pair ("..target_uid.." / "..template_uid..")"
  end
  return best.bee,best,ranked
end

return M
