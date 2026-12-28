local M = {}

-- Shared chromosome set used by imprint scoring and both genome comparisons.
-- Diurnal is represented by the species allele in Forestry, not an independent
-- selected chromosome.
M.fields = {
  "lifespan",
  "speed",
  "temperatureTolerance",
  "humidityTolerance",
  "nocturnal",
  "tolerantFlyer",
  "caveDwelling"
}

return M
