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
  -- Preserve the princess's target species before optimizing the six
  -- independent loci. The joint all-six probability is an endpoint metric,
  -- not a useful primary ranking: one impossible locus would make it zero
  -- even when the cross can improve the other five.
  if a.species~=b.species then return a.species>b.species end
  if a.minimum~=b.minimum then return a.minimum>b.minimum end
  if a.total~=b.total then return a.total>b.total end
  if a.product~=b.product then return a.product>b.product end
  if a.count~=b.count then return a.count>b.count end
  return a.bee.slot<b.bee.slot
end

function M.rank(snapshot,princess,template,target_uid)
  if type(snapshot)~="table" or type(princess)~="table" or type(template)~="table" then
    return nil,"imprint ranking lacks a verified snapshot or parent genome"
  end
  local best,ranked=nil,{}
  for _,bee in ipairs(snapshot.bees or{})do
    if bee.slot~=snapshot.reserved_slot and bee.caste=="drone" and bee.scanned==true
      and bee.inventory=="bee_storage" and bee.size and bee.size>0
      and (bee.active==target_uid or bee.inactive==target_uid) then
      -- Both parents must transmit the target species allele to produce a
      -- pure target-species offspring. Template species is irrelevant here.
      local species=transmission_probability(princess,"species",target_uid)
        * transmission_probability(bee,"species",target_uid)
      -- Chromosome.inheritChromosome randomizes primary/secondary order.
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
  table.sort(ranked,function(a,b)return better(a,b)end)
  if not best or best.species<=0 then
    return nil,"no ordinary drone carries the target species allele "..target_uid.." and can produce a pure target-species offspring"
  end
  return best.bee,best,ranked
end

return M
