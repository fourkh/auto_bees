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
  -- First maximize the expected number of template alleles in the offspring.
  -- Species purity is deliberately secondary: a pure princess may be crossed
  -- with a pure non-target drone to improve traits, then crossed back later.
  if a.alleles_total~=b.alleles_total then return a.alleles_total>b.alleles_total end
  if a.minimum_alleles~=b.minimum_alleles then return a.minimum_alleles>b.minimum_alleles end
  if a.species_alleles~=b.species_alleles then return a.species_alleles>b.species_alleles end
  if a.total~=b.total then return a.total>b.total end
  if a.product~=b.product then return a.product>b.product end
  if a.count~=b.count then return a.count>b.count end
  return a.bee.slot<b.bee.slot
end

function M.rank(snapshot,princess,template,target_uid,archive_minimum)
  if type(snapshot)~="table" or type(princess)~="table" or type(template)~="table" then
    return nil,"imprint ranking lacks a verified snapshot or parent genome"
  end
  local princess_is_pure_target=princess.active==target_uid and princess.inactive==target_uid
  local pure_target_count=0
  for _,stored in ipairs(snapshot.bees or{})do
    if stored.slot~=snapshot.reserved_slot and stored.caste=="drone"
      and stored.active==target_uid and stored.inactive==target_uid then
      pure_target_count=pure_target_count+(stored.size or 0)
    end
  end
  local best,ranked=nil,{}
  for _,bee in ipairs(snapshot.bees or{})do
    local carries_target=bee.active==target_uid or bee.inactive==target_uid
    -- A pure target princess may use any donor. Otherwise the donor must
    -- carry the target UID so the offspring can retain or recover that species.
    -- Never consume the protected pure-target recovery archive.
    local species_compatible=princess_is_pure_target or carries_target
    local reserve_safe=not (bee.active==target_uid and bee.inactive==target_uid)
      or pure_target_count>(archive_minimum or 0)
    if species_compatible and reserve_safe and bee.slot~=snapshot.reserved_slot and bee.caste=="drone" and bee.scanned==true
      and bee.inventory=="bee_storage" and bee.size and bee.size>0 then
      local princess_target=transmission_probability(princess,"species",target_uid)
      local drone_target=transmission_probability(bee,"species",target_uid)
      local species=princess_target*drone_target
      local species_alleles=princess_target+drone_target
      local product,minimum,total=1,1,0
      local alleles_total,donor_alleles_total,minimum_alleles=0,0,2
      local per_trait,per_trait_alleles={},{}
      for _,field in ipairs(traits)do
        local t1,t2=allele(template,"active",field),allele(template,"inactive",field)
        if t1==nil or t2==nil then return nil,"template is missing selected allele '"..field.."'" end
        local probability=pair_probability(princess,bee,field,t1,t2)
        local p1a=transmission_probability(princess,field,t1)
        local p2a=transmission_probability(bee,field,t1)
        local allele_score,donor_allele_score
        if util.deep_equal(t1,t2) then
          donor_allele_score=p2a
          allele_score=p1a+p2a
        else
          local p1b=transmission_probability(princess,field,t2)
          local p2b=transmission_probability(bee,field,t2)
          donor_allele_score=p2a+p2b
          allele_score=p1a+p1b+p2a+p2b
        end
        per_trait[field]=probability
        per_trait_alleles[field]=allele_score
        product=product*probability
        if probability<minimum then minimum=probability end
        total=total+probability
        alleles_total=alleles_total+allele_score
        donor_alleles_total=donor_alleles_total+donor_allele_score
        if allele_score<minimum_alleles then minimum_alleles=allele_score end
      end
      local item={bee=bee,species=species,donor_species=drone_target,species_alleles=species_alleles,
        product=product,joint=species*product,minimum=minimum,total=total,
        alleles_total=alleles_total,donor_alleles_total=donor_alleles_total,
        minimum_alleles=minimum_alleles,count=bee.size,traits=per_trait,trait_alleles=per_trait_alleles}
      ranked[#ranked+1]=item
      if better(item,best)then best=item end
    end
  end
  table.sort(ranked,function(a,b)return better(a,b)end)
  if not best then
    if princess_is_pure_target then
      return nil,"no scanned ordinary drone is available for the pure target princess"
    end
    return nil,"no eligible scanned ordinary drone carries target species allele "..target_uid.." for the current princess"
  end
  return best.bee,best,ranked
end

return M
