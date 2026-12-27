local M={}
local pinned={
  ["bin/bees"]={size=139,sha256="e6e5810722449d0a4c45d356f04e069adb9e272f7596cfd8d0f212cc74390f2f"},
  ["bin/bees-robot"]={size=164,sha256="01262337e521434542e3d8a9d56b774366aa85008e370dc7cb058a4fc5bca8c6"},
  ["lib/gtnh_bees/application.lua"]={size=4586,sha256="c6d8c66bd129a392b99b9552df197a5cfe9b3ff1ab862410c64fb4cbf16176fe"},
  ["lib/gtnh_bees/bounded.lua"]={size=1117,sha256="a2a8369a94906e01cf32b4bda8b502115d7d13741d532fff545208f8c268fb9c"},
  ["lib/gtnh_bees/catalog.lua"]={size=12423,sha256="b20dbe631ec6aaf9394388a8acb437c59d24e19533d7bf89e99ab698fd497008"},
  ["lib/gtnh_bees/command.lua"]={size=4040,sha256="991370243b5e8b2ee39a3d8572272d0301fd4dd84fb25ac743de5aca239b1b98"},
  ["lib/gtnh_bees/component_call.lua"]={size=1258,sha256="a5e5be25631e3e96791d7042646dde8488a5d16f8cc49608d813f38077599f09"},
  ["lib/gtnh_bees/config.lua"]={size=14301,sha256="e7c474a32ed17f1e4e96593f5b2c09e0a6965b1044864a74b23a1e875778788d"},
  ["lib/gtnh_bees/foundation.lua"]={size=7360,sha256="8e1ca2fd251ab6bfb98a100d6edeaa30c89a0ac011339b2da2e81191b50a3904"},
  ["lib/gtnh_bees/hardware.lua"]={size=53952,sha256="fddacb43eef0d0cddc53b89329df7d4070a5d3d38a76fb4e3866877cce745d51"},
  ["lib/gtnh_bees/identity.lua"]={size=2820,sha256="7c2d571640b7025ba6c40348f11fd985f5a37db6a7d814dd01777b75b13a0613"},
  ["lib/gtnh_bees/inventory.lua"]={size=9151,sha256="ed9aaa6f9daf3c0f736b1a43f2b3d20db6aef13dee58e304833fb56f39185995"},
  ["lib/gtnh_bees/imprint.lua"]={size=4616,sha256="04990168439d8e64ae2363e4466e2baf2f3b85f68978f0d3a56758a667298c90"},
  ["lib/gtnh_bees/main.lua"]={size=2526,sha256="ca9413d9ec60106cb32803542be5582f03b9e81ff389faae37c95e76dc07bb73"},
  ["lib/gtnh_bees/menu.lua"]={size=4142,sha256="8f4019c8be61ccb1a6368f5ccbc64a7af9f4a0e40affc14bd9397cee190a2422"},
  ["lib/gtnh_bees/official_driver.lua"]={size=40285,sha256="d5a7e7b5b2ac750d58d70084d1a5d07d1dba54a50dc22d2f594e0a3c0565884e"},
  ["lib/gtnh_bees/operations.lua"]={size=37551,sha256="e32bce75bfd3cfb90bdc73d718df00ee74bcc1ca2133dab3553d401581861f9b"},
  ["lib/gtnh_bees/planner.lua"]={size=7789,sha256="4d043d5fa9a6a89a00533ff4e460c8eb60143f64db1dbaae97aa0562d43c2e17"},
  ["lib/gtnh_bees/robot_main.lua"]={size=4182,sha256="115a473753f63edd73914a55b87eae3cd5163011956e28f8c63a63c94d57c7c6"},
  ["lib/gtnh_bees/robot_service.lua"]={size=27728,sha256="6691f7238b41a78f75dba9f7dfadec0b47e9f02cf40461d85ed11c4be911c943"},
  ["lib/gtnh_bees/transaction.lua"]={size=17999,sha256="60f5965fcf55bd0ef981ad333b6f86be40502fcd051cfd4939a2028d3856f74a"},
  ["lib/gtnh_bees/util.lua"]={size=2120,sha256="1ca3a14769012fed5e62235828406aaafaab3586095e666ee5724a7ffbd47836"}
}
local shared={"util.lua","identity.lua","bounded.lua","component_call.lua","inventory.lua","foundation.lua"}
local computer={"catalog.lua","planner.lua","command.lua","menu.lua","config.lua","transaction.lua","hardware.lua","operations.lua","application.lua","official_driver.lua","imprint.lua","main.lua"}
local robot={"robot_service.lua","robot_main.lua"}
local function entry(base,source,destination)
  local pin=assert(pinned[source],"release manifest pin missing for "..source)
  return {url=base..source,path=destination,size=pin.size,sha256=pin.sha256}
end
local function build(base,executable,modules)
  local source="bin/"..executable;local manifest={entry(base,source,"usr/bin/"..executable)}
  for _,name in ipairs(modules)do source="lib/gtnh_bees/"..name;manifest[#manifest+1]=entry(base,source,"usr/lib/gtnh_bees/"..name)end
  return manifest
end
function M.computer(base)local modules={}for _,name in ipairs(shared)do modules[#modules+1]=name end for _,name in ipairs(computer)do modules[#modules+1]=name end return build(base,"bees",modules)end
function M.robot(base)local modules={}for _,name in ipairs(shared)do modules[#modules+1]=name end for _,name in ipairs(robot)do modules[#modules+1]=name end return build(base,"bees-robot",modules)end
return M
