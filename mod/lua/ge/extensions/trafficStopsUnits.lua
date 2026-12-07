-- Gives AI police units something to do: traffic stops, speed traps and crash response.

local M = {}

-- tunables
local idleDelay = {20, 45}           -- seconds between jobs
local maxPlayerDist = 700            -- meters, jobs farther than this from you are dropped
local stopSearchDist = 150           -- meters, how far a unit looks for a vehicle to stop
local playerSpace = 35               -- meters, units leave vehicles this close to you for you to stop
local signalTimeout = 40             -- seconds for a vehicle to pull over
local stopTime = {30, 60}
local fleeChance = 0.12              -- chance that a vehicle stopped by AI police runs
local wantedFleeChance = 0.4
local radarTime = {60, 120}
local radarDist = 80
local crashDist = 600                -- meters, how close to you a crash must be
local crashTimeout = 90              -- seconds for a unit to reach a crash

local job                            -- {kind, unit, target, phase, timer, still}
local idle = idleDelay[1]
local handled = {}                   -- vehicles that police have already dealt with

local function getVeh(id)
  return id and gameplay_traffic and gameplay_traffic.getTrafficData()[id]
end

local function command(id, text)
  local obj = getObjectByID(id)
  if obj then obj:queueLuaCommand(text) end
end

local function playerPos()
  local id = be:getPlayerVehicleID(0)
  local obj = id and getObjectByID(id)
  return obj and vec3(obj:getPosition()), id
end

local function radio(line, veh, extra)
  if trafficStopsDispatch then trafficStopsDispatch.radio(job.unit, line, veh, extra) end
end

local function hold(id) -- keep a vehicle in the world during a job
  local veh = getVeh(id)
  job.respawn[id] = veh.enableRespawn
  veh.enableRespawn = false
end

local function release(id)
  local veh = getVeh(id)
  if not veh or not getObjectByID(id) then return end
  if job.respawn[id] ~= nil then veh.enableRespawn = job.respawn[id] end
  veh.role.lockAction = false
  command(id, 'ai.setPullOver(false)')
  if veh.role.flags.pursuit or veh.pursuit.mode ~= 0 then return end -- the game's pursuit logic is driving it
  veh.role:resetAction()
  veh.role:setAggression()
end

local function endJob()
  if not job then return end
  release(job.unit)
  if job.target and (job.kind == 'crash' or job.arrested) then
    local veh = getVeh(job.target) -- leave the vehicle where it is until traffic replaces it
    if veh and job.respawn[job.target] ~= nil then veh.enableRespawn = job.respawn[job.target] end
  elseif job.target then
    release(job.target)
  end
  job = nil
  idle = math.random(idleDelay[1], idleDelay[2])
end

local function isReserved(id) -- in use by the player's stop, call or backup
  local stop = trafficStops.getStop()
  return (stop and stop.id == id) or (trafficStopsDispatch and trafficStopsDispatch.isReserved(id)) or false
end

-- why police would stop this vehicle, or nil
local function stopReason(id)
  local violation = trafficStopsViolations.getViolation(id)
  if violation then return violation.type end
  local rec = trafficStops.getRecord(id)
  if not rec then return nil end
  if rec.stolen then return 'stolen' end
  if rec.warrant then return 'warrant' end
  if rec.registration ~= 'Valid' then return 'registration' end
end

local function findTarget(unitVeh, dist, violatorsOnly)
  local plPos, plId = playerPos()
  local bestId, bestScore
  for id, veh in pairs(gameplay_traffic.getTrafficData()) do
    if id ~= plId and veh.isAi and veh.state == 'active' and be:getObjectActive(id) and veh.role.name == 'standard'
    and veh.role.state == 'none' and veh.pursuit.mode == 0 and veh.speed > 3 and not handled[id] and not isReserved(id) then
      local d = veh.pos:distance(unitVeh.pos)
      local violator = trafficStopsViolations.getViolation(id) ~= nil
      if d <= dist and (violator or (not violatorsOnly and stopReason(id))) and plPos:distance(veh.pos) > playerSpace then
        local score = d - (violator and 1000 or 0)
        if not bestScore or score < bestScore then bestId, bestScore = id, score end
      end
    end
  end
  return bestId
end

local function newJob(kind, unit, phase, time)
  job = {kind = kind, unit = unit, phase = phase, timer = time, still = 0, respawn = {}}
  hold(unit)
end

-- traffic stop

local function startStop(unit, target)
  if job then endJob() end
  newJob('stop', unit, 'signal', signalTimeout)
  job.target = target
  job.reason = stopReason(target)
  handled[target] = true
  hold(target)
  trafficStopsViolations.clear(target)

  local unitVeh, veh = getVeh(unit), getVeh(target)
  veh.role:setAction('pullOver', {dist = math.max(15, veh:getBrakingDistance(veh.speed, 0.6)), useWarnSignal = false})
  veh.role.lockAction = true
  command(target, 'ai.setPullOver(true)')
  unitVeh:setAiMode('follow')
  command(unit, string.format('ai.setTargetObjectID(%d)', target))
  command(unit, 'ai.driveInLane("on")')
  command(unit, 'ai.setAvoidCars("on")')
  command(unit, 'electrics.set_lightbar_signal(1)')
  radio('stop_start', veh, {reason = job.reason})
end

local function suspectFlees()
  local target = job.target
  local veh = getVeh(target)
  radio('stop_flee', veh)
  endJob()
  gameplay_police.setPursuitMode(1, target) -- every unit joins, and the player can too
end

local function updateStop(dt)
  local veh, unitVeh = getVeh(job.target), getVeh(job.unit)
  if not veh or not getObjectByID(job.target) or isReserved(job.target) then return endJob() end

  if job.phase == 'signal' then
    job.still = veh.speed < 0.5 and job.still + dt or 0
    if job.timer < signalTimeout * 0.4 and not job.forced then
      job.forced = true
      veh:setAiMode('stop') -- the game's pull over logic sometimes never stops the vehicle
    end
    if job.still > 1.5 and unitVeh.speed < 1.5 and unitVeh.pos:distance(veh.pos) < 30 then
      job.phase = 'stopped'
      job.timer = math.random(stopTime[1], stopTime[2])
      local rec = trafficStops.getRecord(job.target)
      local wanted = rec and (rec.stolen or rec.warrant)
      job.flees = math.random() < (wanted and wantedFleeChance or fleeChance)
      veh:setAiMode('stop')
      unitVeh:setAiMode('stop')
      command(job.target, 'electrics.set_warn_signal(1)')
      command(job.unit, 'electrics.set_lightbar_signal(1)')
    elseif job.timer <= 0 then
      endJob()
    end
  elseif job.flees and job.timer < stopTime[1] - 10 then
    suspectFlees()
  elseif job.timer <= 0 then
    local rec = trafficStops.getRecord(job.target)
    if rec and (rec.stolen or rec.warrant) then
      radio('stop_arrest', veh, {reason = rec.stolen and 'stolen' or 'warrant'})
      job.arrested = true
      rec.created, rec.seen = 0, 0 -- next time this vehicle appears it has a new driver
      veh.role.lockAction = false
      command(job.target, 'ai.setPullOver(false)')
      veh.role:setAction('disabled')
    elseif job.reason or (rec and (rec.license ~= 'Valid' or rec.insurance ~= 'Insured')) then
      radio('stop_citation', veh)
    else
      radio('stop_warning', veh)
    end
    endJob()
  end
end

-- speed trap

local function startRadar(unit)
  newJob('radar', unit, 'parking', math.random(radarTime[1], radarTime[2]))
  local veh = getVeh(unit)
  veh.role:setAction('pullOver', {dist = math.max(15, veh:getBrakingDistance(veh.speed, 0.6)), useWarnSignal = false})
  veh.role.lockAction = true
  command(unit, 'ai.setPullOver(true)')
  job.parkTimer = 15
  radio('radar')
end

local function updateRadar(dt)
  local veh = getVeh(job.unit)
  if job.phase == 'parking' then
    job.parkTimer = job.parkTimer - dt
    if veh.speed < 0.5 or job.parkTimer <= 0 then
      job.phase = 'watching'
      veh:setAiMode('stop')
    end
    return
  end
  local target = findTarget(veh, radarDist, true)
  if target then
    startStop(job.unit, target)
  elseif job.timer <= 0 then
    endJob()
  end
end

-- crash response

local function findWreck()
  local plPos = playerPos()
  local highDamage = gameplay_traffic_trafficUtils.getBaseValues().highDamage
  local bestId, bestDist = nil, crashDist
  for id, veh in pairs(gameplay_traffic.getTrafficData()) do
    if veh.isAi and not handled[id] and be:getObjectActive(id) and veh.speed < 1 and veh.pursuit.mode == 0 and not isReserved(id)
    and (veh.role.state == 'disabled' or veh.damage > highDamage) then
      local dist = plPos:distance(veh.pos)
      if dist < bestDist then bestId, bestDist = id, dist end
    end
  end
  return bestId
end

local function startCrash(unit, target)
  newJob('crash', unit, 'driving', crashTimeout)
  job.target = target
  handled[target] = true
  hold(target)
  local unitVeh = getVeh(unit)
  unitVeh:setAiMode('follow')
  command(unit, string.format('ai.setTargetObjectID(%d)', target))
  command(unit, 'ai.setAggression(0.6)')
  command(unit, 'ai.driveInLane("on")')
  command(unit, 'ai.setAvoidCars("on")')
  command(unit, 'electrics.set_lightbar_signal(2)')
  radio('crash_run', getVeh(target))
end

local function updateCrash()
  local veh, unitVeh = getVeh(job.target), getVeh(job.unit)
  if not veh or not getObjectByID(job.target) then return endJob() end
  if job.phase == 'driving' then
    if unitVeh.speed < 2 and unitVeh.pos:distance(veh.pos) < 30 then
      job.phase = 'scene'
      job.timer = math.random(stopTime[1], stopTime[2])
      unitVeh:setAiMode('stop')
      command(job.unit, 'electrics.set_lightbar_signal(1)')
      radio('crash_scene', veh)
    elseif job.timer <= 0 then
      endJob()
    end
  elseif job.timer <= 0 then
    radio('crash_clear', veh)
    endJob()
  end
end

local function startJob()
  local plPos, plId = playerPos()
  if not plPos then return end
  local units = {}
  for id, veh in pairs(gameplay_police.getPoliceVehicles()) do
    if id ~= plId and veh.isAi and veh.state == 'active' and be:getObjectActive(id) and veh.role.state == 'none'
    and not veh.role.flags.pursuit and not isReserved(id) and plPos:distance(veh.pos) < maxPlayerDist then
      table.insert(units, id)
    end
  end
  if #units == 0 then return end
  local unit = units[math.random(#units)]
  local wreck = findWreck()
  if wreck and wreck ~= unit then return startCrash(unit, wreck) end
  local target = math.random() < 0.7 and findTarget(getVeh(unit), stopSearchDist)
  if target then
    startStop(unit, target)
  else
    startRadar(unit)
  end
end

local function pursuitActive()
  for _, veh in pairs(gameplay_traffic.getTrafficData()) do
    if veh.pursuit.mode > 0 then return true end
  end
  return false
end

local function onUpdate(dtReal, dtSim)
  if not gameplay_police or not gameplay_traffic or gameplay_traffic.getState() ~= 'on' then return end

  if not job then
    idle = idle - dtSim
    if idle <= 0 then
      idle = 10 -- retry soon if no job could be started
      if not pursuitActive() then startJob() end
    end
    return
  end

  local veh, plPos = getVeh(job.unit), playerPos()
  if not veh or not plPos or not getObjectByID(job.unit) or isReserved(job.unit) or veh.role.flags.pursuit
  or plPos:distance(veh.pos) > maxPlayerDist or pursuitActive() then
    endJob()
    return
  end
  job.timer = job.timer - dtSim
  if job.kind == 'stop' then
    updateStop(dtSim)
  elseif job.kind == 'radar' then
    updateRadar(dtSim)
  else
    updateCrash()
  end
end

local function getActivity(id)
  if not job or job.unit ~= id then return nil end
  if job.kind == 'stop' then return 'on a traffic stop' end
  if job.kind == 'radar' then return 'running radar' end
  return job.phase == 'scene' and 'at a crash' or 'responding to a crash'
end

M.dependencies = {'trafficStops', 'trafficStopsViolations'}
M.getActivity = getActivity
M.isTarget = function(id) return job ~= nil and job.target == id end
M.releaseUnit = function(id) if job and job.unit == id then endJob() end end

M.onUpdate = onUpdate
M.onVehicleResetted = function(id) handled[id] = nil end -- a respawned vehicle is a new driver
M.onClientEndMission = function() job, handled = nil, {} end
M.onTrafficStopped = function() job, handled = nil, {} end
M.onVehicleDestroyed = function(id)
  if job and (job.unit == id or job.target == id) then endJob() end
end

return M
