-- Gives the traffic "police" role to any vehicle that Improved Siren Mod treats as police
-- (electrics.values.isPolice), so AI police recognise player police cars even after
-- the config was edited in the parts menu (the game then loses the config's "Config Type").
local M = {}
local timer = 0

local function report(id, isPolice)
  if not isPolice or not gameplay_traffic then return end
  local veh = gameplay_traffic.getTrafficData()[id]
  if veh and veh.roleName ~= 'police' and veh.roleName ~= 'suspect' then
    veh:setRole('police')
    log('I', 'policeRoleFix', 'police role set for vehicle ' .. tostring(id))
  end
end

local function onUpdate(dtReal)
  timer = timer + (dtReal or 0)
  if timer < 2 then return end
  timer = 0
  if not gameplay_traffic or not gameplay_traffic.getTrafficData then return end
  for id, veh in pairs(gameplay_traffic.getTrafficData()) do
    if veh.roleName ~= 'police' and veh.roleName ~= 'suspect' then
      local obj = getObjectByID(id)
      if obj then
        obj:queueLuaCommand(string.format(
          'obj:queueGameEngineLua("if policeRoleFix then policeRoleFix.report(%d, " .. tostring(electrics.values.isPolice == true or electrics.values.isPolice == 1) .. ") end")', id))
      end
    end
  end
end

M.report = report
M.onUpdate = onUpdate
return M
