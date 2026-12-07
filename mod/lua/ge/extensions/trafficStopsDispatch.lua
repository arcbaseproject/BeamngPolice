-- Dispatch radio for Traffic Stops.
-- Exchanges JSON over localhost UDP with the dispatch helper, which handles speech and the language model.
-- This side owns all game facts. The helper can only request the actions listed in `actions`.

local M = {}

local socket = require('socket')

local port = 28765
local nearbyDist = 120               -- meters, vehicles whose plates dispatch can look up
local maxNearby = 8
local callDelay = {180, 360}         -- seconds between automatic calls while available
local callTimeout = 600              -- seconds before an unhandled call is dropped
local callMinDist, callMaxDist = 100, 1500
local backupTimeout = 30             -- seconds you wait, stopped, before backup is placed right behind you
local backupStartDist = 220          -- meters behind you
local backupGap = 9                  -- meters between you and parked backup, center to center, plus braking distance
local backupArriveDist = 30

local callsigns = {'2-Adam-12', '3-Boy-7', '4-Lincoln-20', '5-David-3', '6-King-9', '7-Mary-15'}
local chatterDelay = {150, 300}      -- seconds between routine radio exchanges while on duty
local pursuitDelay = {18, 28}        -- seconds between pursuit updates from AI units
local pursuitSightDist = 150         -- meters, how close a unit must be to the suspect to call out updates

local udp
local pingTimer = 0
local status = 'off duty'            -- off duty, available, busy
local callTimer
local call                           -- {id, type, age, hadStop}
local backup                         -- {id, delay, state}
local chase                          -- {id, unit, timer, gone}
local unitNames = {}                 -- [vehicle id] = callsign
local chatterOn = true
local shotsTimer = 0                 -- seconds until shots fired is called in again
local chatterTimer = chatterDelay[1]

local function msg(text)
  ui_message(text, 5, 'trafficStopsDispatch', 'traffic')
end

local function send(data)
  if not udp then
    udp = socket.udp()
    udp:settimeout(0)
    udp:setpeername('127.0.0.1', port)
  end
  udp:send(jsonEncode(data))
end

local function traffic()
  return gameplay_traffic and gameplay_traffic.getTrafficData() or {}
end

local function player()
  local id = be:getPlayerVehicleID(0)
  local obj = id and getObjectByID(id)
  if obj then return id, vec3(obj:getPosition()), vec3(obj:getDirectionVector()) end
end

local function isCivilian(id, veh, playerId)
  return id ~= playerId and veh.isAi and veh.role and veh.role.name ~= 'police' and be:getObjectActive(id)
end

local function compass(from, to)
  local names = {'north', 'northeast', 'east', 'southeast', 'south', 'southwest', 'west', 'northwest'}
  local angle = math.deg(math.atan2(to.x - from.x, to.y - from.y)) % 360
  return names[math.floor(angle / 45 + 0.5) % 8 + 1]
end

local function location(pos)
  local _, plPos = player()
  if not plPos then return {} end
  return {
    distanceMeters = math.floor(plPos:distance(pos)), directionFromOfficer = compass(plPos, pos),
    street = trafficStopsStreets and trafficStopsStreets.getStreet(pos) or nil
  }
end

-- only what a dispatcher could look up
local function lookup(id, veh)
  local rec = trafficStops.getRecord(id)
  if not rec then return nil end
  return tableMerge(location(veh.pos), {
    vehicle = rec.model, plate = rec.plate, stolen = rec.stolen, registration = rec.registration,
    insurance = rec.insurance, owner = rec.name, dob = rec.dob, license = rec.license, warrant = rec.warrant
  })
end

local function findBackup()
  local playerId, plPos = player()
  if not plPos or not gameplay_police then return nil end
  local bestId, bestDist
  for id, veh in pairs(gameplay_police.getPoliceVehicles()) do
    if id ~= playerId and veh.isAi and be:getObjectActive(id) and veh.role.state ~= 'disabled' then
      local dist = plPos:distance(veh.pos)
      if not bestDist or dist < bestDist then bestId, bestDist = id, dist end
    end
  end
  return bestId, bestDist
end

local function findPursuit()
  for id, veh in pairs(traffic()) do
    if veh.pursuit and veh.pursuit.mode > 0 then return id, veh end
  end
end

-- other police units

local function unitName(id)
  if not unitNames[id] then
    local used = {}
    for _, name in pairs(unitNames) do used[name] = true end
    for _, name in ipairs(callsigns) do
      if not used[name] then
        unitNames[id] = name
        break
      end
    end
    unitNames[id] = unitNames[id] or 'Unit ' .. id
  end
  return unitNames[id]
end

local function getUnits() -- AI police units, nearest first
  local playerId, plPos = player()
  local list = {}
  if not plPos or not gameplay_police then return list end
  for id, veh in pairs(gameplay_police.getPoliceVehicles()) do
    if id ~= playerId and veh.isAi and be:getObjectActive(id) then
      table.insert(list, {id = id, veh = veh, dist = plPos:distance(veh.pos)})
    end
  end
  table.sort(list, function(a, b) return a.dist < b.dist end)
  return list
end

local function unitInfo()
  local list = {}
  for _, unit in ipairs(getUnits()) do
    local info = location(unit.veh.pos)
    info.callsign = unitName(unit.id)
    info.activity = trafficStopsUnits and trafficStopsUnits.getActivity(unit.id) or 'on patrol'
    if backup and backup.id == unit.id then
      info.activity = 'backing up the officer, ' .. backup.state
    elseif unit.veh.role.flags.pursuit then
      info.activity = 'in pursuit'
    elseif unit.veh.role.state == 'disabled' then
      info.activity = 'out of service'
    end
    table.insert(list, info)
  end
  return list
end

-- the helper turns these into prewritten lines, without using the language model
local function radio(id, line, veh, extra)
  local data = {type = 'radio', unit = unitName(id), line = line}
  data.units = settings.getValue('uiUnitLength') == 'imperial' and 'imperial' or 'metric'
  local unitVeh = traffic()[id]
  data.street = trafficStopsStreets and unitVeh and trafficStopsStreets.getStreet((veh or unitVeh).pos) or nil
  if veh then
    data.vehicle = veh.modelName or 'vehicle'
    data.speed = veh.speed
    data.direction = veh.vel and compass(veh.pos, veh.pos + veh.vel)
  end
  send(extra and tableMerge(data, extra) or data)
  if trafficStopsStreets and line ~= 'clear' then
    -- a lookout is about the other vehicle; otherwise the unit is where the action is
    trafficStopsStreets.setPlace(data.unit .. (line == 'lookout' and ' lookout: ' .. data.vehicle or ''), line == 'lookout' and veh.id or id)
  end
end

local function callInfo()
  local veh = call and traffic()[call.id]
  local info = veh and lookup(call.id, veh)
  if info then info.type = call.type end
  return info
end

local function getState()
  local state = {
    officerStatus = status,
    officerLocation = trafficStopsStreets and trafficStopsStreets.getLocationText() or nil,
    units = settings.getValue('uiUnitLength') == 'imperial' and 'imperial' or 'metric',
    backupAvailable = findBackup() ~= nil and not backup,
    backupStatus = backup and backup.state or 'none',
    activeCall = callInfo(),
    policeUnits = unitInfo(),
  }

  local stop = trafficStops.getStop()
  local stopVeh = stop and traffic()[stop.id]
  if stopVeh then
    state.trafficStop = lookup(stop.id, stopVeh)
    if state.trafficStop then
      state.trafficStop.state = stop.state
      state.trafficStop.reason = stop.rec.reason
    end
  end

  local hitId, hitStatus = nil, nil
  if trafficStopsAlpr then hitId, hitStatus = trafficStopsAlpr.getHitId() end
  local hitObj = hitId and getObjectByID(hitId)
  if hitObj then
    state.alprHit = lookup(hitId, {pos = vec3(hitObj:getPosition())})
    if state.alprHit then state.alprHit.status = hitStatus end
  end

  local pursuitId, pursuitVeh = findPursuit()
  if pursuitId then
    state.pursuit = lookup(pursuitId, pursuitVeh)
    if state.pursuit then state.pursuit.speedMetersPerSecond = math.floor(pursuitVeh.speed) end
  end

  local playerId, plPos, plDir = player()
  if not plPos then return state end
  local near = {}
  for id, veh in pairs(traffic()) do
    if isCivilian(id, veh, playerId) then
      local dist = plPos:distance(veh.pos)
      if dist <= nearbyDist then table.insert(near, {id = id, veh = veh, dist = dist}) end
    end
  end
  table.sort(near, function(a, b) return a.dist < b.dist end)
  state.nearbyVehicles = {}
  local foundAhead = false
  for i = 1, math.min(#near, maxNearby) do
    local info = lookup(near[i].id, near[i].veh)
    if info then
      local rel = near[i].veh.pos - plPos
      rel:normalize()
      if not foundAhead and rel:dot(plDir:normalized()) > 0.8 then
        info.directlyAhead = true
        foundAhead = true
      end
      table.insert(state.nearbyVehicles, info)
    end
  end
  return state
end

local function sendEvent(text)
  send({type = 'event', text = text, state = getState()})
end

-- calls

local function scheduleCall()
  callTimer = status == 'available' and math.random(callDelay[1], callDelay[2]) or nil
end

local function endCall()
  if not call then return end
  local veh = traffic()[call.id]
  if veh then
    veh.enableRespawn = call.prevRespawn
    if call.type == 'reckless driver' then trafficStopsViolations.clear(call.id, veh.role.state ~= 'none') end
  end
  call = nil
  scheduleCall()
end

local function startCall()
  if call then return end
  local playerId, plPos = player()
  local stop = trafficStops.getStop()
  local options = {}
  if plPos then
    for id, veh in pairs(traffic()) do
      local dist = plPos:distance(veh.pos)
      if isCivilian(id, veh, playerId) and veh.state == 'active' and veh.pursuit.mode == 0
      and not (trafficStopsUnits and trafficStopsUnits.isTarget(id)) and not (stop and stop.id == id)
      and dist >= callMinDist and dist <= callMaxDist then
        table.insert(options, id)
      end
    end
  end
  if #options == 0 then return false end

  local id = options[math.random(#options)]
  local veh = traffic()[id]
  local rec = trafficStops.getRecord(id)
  if not rec then return false end
  call = {id = id, age = 0, prevRespawn = veh.enableRespawn, type = math.random() < 0.4 and 'stolen vehicle' or 'reckless driver'}
  veh.enableRespawn = false -- keep the vehicle in the world while the call is open
  if call.type == 'stolen vehicle' then
    rec.stolen = true
    rec.created = os.time() -- keep the record for the length of the call
  else
    trafficStopsViolations.make(id, 'reckless')
  end
  callTimer = nil
  if trafficStopsStreets then trafficStopsStreets.setPlace('Call: ' .. call.type, id) end
  sendEvent('New call. Assign the activeCall to the officer.')
  return true
end

-- backup

local function driveBackup()
  local playerId = be:getPlayerVehicleID(0)
  local veh, obj = traffic()[backup.id], getObjectByID(backup.id)
  if not veh or not obj then return end
  backup.prevRespawn = veh.enableRespawn
  veh.enableRespawn = false
  veh:setAiMode('follow')
  obj:queueLuaCommand(string.format('ai.setTargetObjectID(%d)', playerId))
  obj:queueLuaCommand('ai.driveInLane("on")')
  obj:queueLuaCommand('ai.setAvoidCars("on")')
  obj:queueLuaCommand('electrics.set_lightbar_signal(2)')
  backup.state = 'en route'
  radio(backup.id, 'en_route')
end

local function releaseBackup()
  if not backup then return end
  local veh, obj = traffic()[backup.id], getObjectByID(backup.id)
  if veh and obj then
    if not veh.role.flags.pursuit then radio(backup.id, 'clear') end
    if backup.prevRespawn ~= nil then veh.enableRespawn = backup.prevRespawn end
    if not veh.role.flags.pursuit then
      veh:setAiMode('traffic')
      obj:queueLuaCommand('electrics.set_lightbar_signal(0)')
    end
  end
  backup = nil
end

local function requestBackup()
  if backup then return end
  local id, dist = findBackup()
  if not id then
    sendEvent('Backup request failed: no police units are available.')
    return
  end

  local pursuitId, pursuitVeh = findPursuit()
  if pursuitId then
    -- the game's own pursuit logic drives the unit
    if trafficStopsUnits then trafficStopsUnits.releaseUnit(id) end
    radio(id, 'en_route')
    gameplay_police.setPursuitMode(math.max(2, pursuitVeh.pursuit.mode), pursuitId, {id})
    return
  end

  if trafficStopsUnits then trafficStopsUnits.releaseUnit(id) end -- before the unit's AI gets new orders
  backup = {id = id, delay = 0, state = 'assigned'}
  local _, plPos, plDir = player()
  local veh = traffic()[id]
  local lane = veh.pos - plPos
  local ahead = lane:dot(plDir)
  local offset = (lane - plDir * ahead):length()
  local alreadyBehind = ahead < -15 and ahead > -150 and offset < 6 and vec3(getObjectByID(id):getDirectionVector()):dot(plDir) > 0.8
  if not alreadyBehind then
    local pos, far, near
    if trafficStopsStreets then pos, far, near = trafficStopsStreets.getRoadBehind(plPos, plDir, backupStartDist) end
    if pos then
      -- in your lane and facing you, so it arrives from behind
      local newPos, newDir = gameplay_traffic_trafficUtils.finalizeSpawnPoint(pos, nil, far, near, {legalDirection = true, roadDir = 1})
      gameplay_traffic.respawnVehicle(id, newPos, quatFromDir(newDir, map.surfaceNormal(newPos)))
      backup.delay = 2 -- let the respawn finish before sending AI commands
    elseif dist > 500 then
      gameplay_traffic.forceTeleport(id, plPos, -plDir, 200, 450)
      backup.delay = 2
    end
  end
end

-- last resort when the AI can't get there by itself
local function placeBackup(plPos, plDir)
  local pos = plPos - plDir * backupGap
  gameplay_traffic.respawnVehicle(backup.id, pos, quatFromDir(plDir, map.surfaceNormal(pos)))
  backup.state, backup.delay = 'parking', 1.5
end

local function updateBackup(dtSim)
  local veh = traffic()[backup.id]
  local playerId, plPos, plDir = player()
  if not veh or not plPos or not getObjectByID(backup.id) then
    backup = nil
    return
  end
  if veh.role.flags.pursuit then
    releaseBackup()
  elseif backup.state == 'assigned' then
    backup.delay = backup.delay - dtSim
    if backup.delay <= 0 then driveBackup() end
  elseif backup.state == 'en route' then
    local dist = plPos:distance(veh.pos)
    local behind = (veh.pos - plPos):normalized():dot(plDir) < -0.8
    local playerStopped = vec3(getObjectByID(playerId):getVelocity()):length() < 1
    local sameWay = vec3(getObjectByID(backup.id):getDirectionVector()):dot(plDir) > 0.7
    if not playerStopped then
      backup.wait = 0
      return
    end
    backup.wait = (backup.wait or 0) + dtSim
    if behind and sameWay and (dist < backupGap + veh.speed * veh.speed / 8 or (dist < backupArriveDist and veh.speed < 0.5)) then
      backup.state, backup.delay = 'parking', 0
      veh:setAiMode('stop')
    elseif backup.wait > backupTimeout then
      placeBackup(plPos, plDir)
    end
  elseif backup.state == 'parking' then
    backup.delay = backup.delay - dtSim
    if backup.delay > 0 or veh.speed > 0.5 then return end
    backup.state = 'on scene'
    veh:setAiMode('stop')
    getObjectByID(backup.id):queueLuaCommand('electrics.set_lightbar_signal(1)')
    radio(backup.id, 'on_scene')
  end
end

local function updateChase(dtSim)
  local id, veh = findPursuit()
  local unit
  if id then
    local bestDist = math.huge
    for _, u in ipairs(getUnits()) do
      local dist = u.veh.pos:distance(veh.pos)
      if u.veh.role.flags.pursuit and u.veh.role.targetId == id and u.veh.role.state ~= 'disabled' and dist < bestDist then
        unit, bestDist = u.id, dist
      end
    end
    if bestDist > pursuitSightDist then unit = nil end
  end

  if chase and chase.id ~= id then
    chase.gone = (chase.gone or 0) + dtSim -- short wait so onPursuitAction can announce the outcome
    if chase.gone > 2 then chase = nil end
  elseif unit then
    if not chase then
      chase = {id = id, unit = unit, timer = math.random(pursuitDelay[1], pursuitDelay[2])}
      radio(unit, 'pursuit_join', veh)
    else
      chase.unit, chase.gone = unit, nil
      chase.timer = chase.timer - dtSim
      if chase.timer <= 0 then
        chase.timer = math.random(pursuitDelay[1], pursuitDelay[2])
        radio(unit, veh.speed < 3 and 'pursuit_stopped' or 'pursuit_update', veh)
      end
    end
  end
end

local function onPursuitAction(id, action)
  if not chase or chase.id ~= id then return end
  if action == 'arrest' or action == 'evade' then
    radio(chase.unit, 'pursuit_' .. action, traffic()[id])
    chase = nil
  end
end

-- a vehicle breaking the law right now within sight of a unit
local function findLookout(unitVeh)
  if not trafficStopsViolations then return nil end
  local stop = trafficStops.getStop()
  for id, veh in pairs(traffic()) do
    local violation = trafficStopsViolations.getViolation(id)
    if violation and veh.pos:distance(unitVeh.pos) < 120 and not (stop and stop.id == id) and not (call and call.id == id) then
      local kind = violation.type
      local speeding = veh.speed > veh.tracking.speedLimit + 3
      if ((kind == 'speeding' or kind == 'reckless') and speeding) or (kind == 'swerving' and veh.speed > 3)
      or (kind == 'lights' and veh.headlights and veh.speed > 3) then
        return id, veh, kind
      end
    end
  end
end

local function updateChatter(dtSim)
  if not chatterOn or status == 'off duty' then return end
  chatterTimer = chatterTimer - dtSim
  if chatterTimer > 0 then return end
  chatterTimer = math.random(chatterDelay[1], chatterDelay[2])
  if findPursuit() then return end
  local options = {}
  for _, unit in ipairs(getUnits()) do
    if unit.veh.role.state ~= 'disabled' and not unit.veh.role.flags.pursuit and not (backup and backup.id == unit.id) then table.insert(options, unit) end
  end
  if #options == 0 then return end

  local unit = options[math.random(#options)]
  local activity = trafficStopsUnits and trafficStopsUnits.getActivity(unit.id)
  local id, veh, kind = findLookout(unit.veh)
  if id and not activity then
    local rec = trafficStops.getRecord(id)
    radio(unit.id, 'lookout', veh, {reason = kind, plate = rec and rec.plate})
  else
    radio(unit.id, 'status', unit.veh, {activity = activity})
  end
end

local function toggleChatter()
  chatterOn = not chatterOn
  msg(chatterOn and 'Radio chatter on' or 'Radio chatter off')
end

local function shotsFired()
  if shotsTimer > 0 then return end
  shotsTimer = 60
  local id = findBackup()
  if not id then return end
  radio(id, 'shots_fired')
  if not backup then requestBackup() end
end

local function setStatus(value)
  status = value
  if not call then scheduleCall() end
end

local actions = {
  set_available = function() setStatus('available') end,
  set_busy = function() setStatus('busy') end,
  set_off_duty = function() endCall() setStatus('off duty') end,
  request_call = function()
    if startCall() == false then sendEvent('There are no pending calls right now.') end
  end,
  close_call = endCall,
  request_backup = requestBackup,
  navigate = function() if trafficStopsStreets then trafficStopsStreets.startGps() end end,
  release_backup = releaseBackup,
}

-- radio

local function radioDown()
  send({type = 'ptt_down'})
end

local function radioUp()
  send({type = 'ptt_up', state = getState()})
end

local function receive()
  if not udp then return end
  for _ = 1, 10 do
    local packet = udp:receive()
    if not packet then return end
    local ok, data = pcall(jsonDecode, packet)
    if ok and type(data) == 'table' then
      if type(data.text) == 'string' then msg(data.text) end
      local action = actions[data.action or '']
      if action then action() end
    end
  end
end

local function onUpdate(dtReal, dtSim)
  receive()
  pingTimer = pingTimer - dtReal
  if pingTimer <= 0 then
    pingTimer = 1
    send({type = 'ping'}) -- the helper goes quiet when these stop
  end
  if backup then updateBackup(dtSim) end
  shotsTimer = math.max(0, shotsTimer - dtSim)
  updateChase(dtSim)
  updateChatter(dtSim)

  if call then
    call.age = call.age + dtSim
    local stop = trafficStops.getStop()
    if stop and stop.id == call.id then
      call.hadStop = true
    elseif call.hadStop or call.age > callTimeout or not traffic()[call.id] then
      endCall()
    end
  elseif callTimer then
    callTimer = callTimer - dtSim
    if callTimer <= 0 and not trafficStops.getStop() and not findPursuit() then
      if not startCall() then scheduleCall() end
    end
  end
end

local function reset()
  call, backup, chase = nil, nil, nil
  unitNames = {}
  scheduleCall()
end

M.dependencies = {'trafficStops', 'trafficStopsViolations'}
M.radioDown = radioDown
M.radioUp = radioUp
M.radio = radio
M.shotsFired = shotsFired
M.sound = function(name) send({type = 'sound', name = name}) end
M.isReserved = function(id) return (call and call.id == id) or (backup and backup.id == id) or false end
M.toggleChatter = toggleChatter
M.onPursuitAction = onPursuitAction
M.onVehicleDestroyed = function(id) unitNames[id] = nil end
M.onUpdate = onUpdate
M.onClientEndMission = reset
M.onTrafficStopped = reset

return M
