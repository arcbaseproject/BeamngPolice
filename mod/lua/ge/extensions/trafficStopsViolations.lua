-- Makes some AI traffic break the law so there is a reason to pull it over.

local M = {}

-- tunables
local violatorShare = 0.2            -- chance for each traffic vehicle to be a violator
local guaranteeTime = 45             -- seconds without a violator nearby before one is created
local guaranteeDist = 300            -- meters
local observeDist = 80               -- meters, how close you must be to notice a violation
local showAlerts = true              -- message when you notice a violation

local tickTime = 1.5
local timer, quietTime = 0, 0
local checked = {}                   -- vehicles that already had their roll
local violators = {}                 -- [id] = {type, reason, overBy}

local function getVeh(id)
  return gameplay_traffic and gameplay_traffic.getTrafficData()[id]
end

local function formatSpeed(ms)
  if settings.getValue('uiUnitLength') == 'imperial' then
    return string.format('%d mph', math.floor(ms * 2.23694 + 0.5))
  end
  return string.format('%d km/h', math.floor(ms * 3.6 + 0.5))
end

local function canViolate(id, veh)
  return id ~= be:getPlayerVehicleID(0) and veh.isAi and veh.state == 'active' and be:getObjectActive(id)
    and veh.role and veh.role.name == 'standard' and veh.role.state == 'none' and veh.pursuit.mode == 0
end

local function randomType(veh)
  if veh.headlights and math.random() < 0.3 then return 'lights' end
  local r = math.random()
  return r < 0.55 and 'speeding' or (r < 0.8 and 'swerving' or 'reckless')
end

-- keepDriving skips restoring the AI, for when something else has taken control of the vehicle
local function clear(id, keepDriving)
  local data = violators[id]
  if not data then return end
  violators[id] = nil
  local veh, obj = getVeh(id), getObjectByID(id)
  if not veh then return end
  veh.ignorePolice = data.prevIgnore
  if not obj or keepDriving then return end
  obj:queueLuaCommand('ai.setSpeedMode("legal")')
  veh.role:setAggression()
  if data.type == 'lights' and veh.headlights then obj:queueLuaCommand('electrics.setLightsState(1)') end
end

local function make(id, kind)
  local veh, obj = getVeh(id), getObjectByID(id)
  if not veh or not obj then return end
  clear(id)
  checked[id] = true
  violators[id] = {type = kind or randomType(veh), prevIgnore = veh.ignorePolice}
  veh.ignorePolice = true -- otherwise the game's own police logic starts a chase before you can stop it
  if violators[id].type == 'reckless' then
    obj:queueLuaCommand('ai.setAggression(0.9)')
    obj:queueLuaCommand('ai.setSpeedMode("off")')
  elseif violators[id].type == 'speeding' then
    obj:queueLuaCommand('ai.setAggression(0.5)')
  end
end

local function drive(id, veh, data)
  local obj = getObjectByID(id)
  local limit = veh.tracking.speedLimit
  if data.type == 'speeding' then
    obj:queueLuaCommand('ai.setSpeedMode("limit")')
    obj:queueLuaCommand(string.format('ai.setSpeed(%.2f)', limit * 1.35 + 3))
  elseif data.type == 'swerving' then
    data.side = -(data.side or 1)
    obj:queueLuaCommand(string.format('ai.laneChange(nil, 15, %.2f)', data.side * (1 + math.random())))
  elseif data.type == 'lights' then
    obj:queueLuaCommand('electrics.setLightsState(0)')
  end
end

local function observe(id, veh, data)
  local first = not data.reason
  local limit = veh.tracking.speedLimit
  local over = veh.speed - limit
  if data.type == 'speeding' or data.type == 'reckless' then
    if limit > 5 and over > 3 and over > (data.overBy or 0) then
      data.overBy = over
      data.reason = string.format('%s: %s in a %s zone', data.type == 'reckless' and 'Reckless driving' or 'Speeding',
        formatSpeed(veh.speed), formatSpeed(limit))
    end
  elseif veh.speed > 3 then
    if data.type == 'swerving' then
      data.reason = 'Swerving: possible impaired driver'
    elseif veh.headlights then
      data.reason = 'Driving without headlights'
    end
  end
  if first and data.reason and showAlerts then
    ui_message(string.format('%s (%s)', data.reason, veh.modelName or 'vehicle'), 6, 'trafficStopsViolation', 'traffic')
  end
end

local function tick()
  local plId = be:getPlayerVehicleID(0)
  local plObj = plId and getObjectByID(plId)
  if not plObj then return end
  local plPos = vec3(plObj:getPosition())
  local nearViolator, candidate, candidateDist = false, nil, guaranteeDist

  for id, veh in pairs(gameplay_traffic.getTrafficData()) do
    local ok = canViolate(id, veh)
    if violators[id] and not ok then
      clear(id, true)
    elseif ok then
      if not checked[id] then
        checked[id] = true
        if math.random() < violatorShare then make(id) end
      end
      local dist = plPos:distance(veh.pos)
      local data = violators[id]
      if data then
        drive(id, veh, data)
        if dist <= observeDist then observe(id, veh, data) end
        if dist <= guaranteeDist then nearViolator = true end
      elseif dist > 30 and dist < candidateDist then
        candidate, candidateDist = id, dist
      end
    end
  end

  if nearViolator or (trafficStops and trafficStops.getStop()) then
    quietTime = 0
  else
    quietTime = quietTime + tickTime
    if quietTime >= guaranteeTime and candidate then
      make(candidate)
      quietTime = 0
    end
  end
end

local function onUpdate(dtReal, dtSim)
  if not gameplay_traffic or gameplay_traffic.getState() ~= 'on' then return end
  timer = timer + dtSim
  if timer < tickTime then return end
  timer = 0
  tick()
end

local function onVehicleResetted(id) -- a respawned vehicle is a new driver
  clear(id)
  checked[id] = nil
end

local function onVehicleDestroyed(id)
  violators[id], checked[id] = nil, nil
end

local function reset()
  violators, checked, quietTime = {}, {}, 0
end

M.make = make
M.clear = clear
M.getViolation = function(id) return violators[id] end

M.onUpdate = onUpdate
M.onVehicleResetted = onVehicleResetted
M.onVehicleDestroyed = onVehicleDestroyed
M.onClientEndMission = reset
M.onTrafficStopped = reset

return M
