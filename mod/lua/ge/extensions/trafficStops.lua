-- Traffic Stops
-- Pull over AI traffic as police, run the plate and license, then warn, cite, arrest or release.
-- Requires AI traffic to be running. The player vehicle must have its lightbar on to start a stop.

local M = {}

local im = ui_imgui
local random = math.random
local max = math.max
local floor = math.floor

-- tunables
local searchDist = 80          -- meters, how far ahead to look for a vehicle to stop
local searchCone = 0.8         -- dot product, how centered in front the vehicle must be
local stopSpeed = 0.5          -- m/s, below this the vehicle counts as stopped
local stopHoldTime = 1.5       -- seconds below stopSpeed before the stop is confirmed
local pullOverTimeout = 45     -- seconds before a vehicle that won't stop starts fleeing
local approachDist = 10        -- meters, distance at which the driver may decide to run
local menuDist = 25            -- meters, menu only shows within this distance
local arrestCleanupDist = 150  -- meters, arrested vehicle is released back to traffic past this

local stop = nil               -- current stop data
local menuOpen = true
local stats = {stops = 0, warnings = 0, citations = 0, arrests = 0, pursuits = 0}

local firstNames = {'James', 'Maria', 'Robert', 'Linda', 'Michael', 'Sarah', 'David', 'Jennifer', 'Daniel', 'Ashley',
  'Chris', 'Emily', 'Kevin', 'Jessica', 'Brian', 'Amanda', 'Tyler', 'Megan', 'Jose', 'Nicole', 'Anthony', 'Rachel',
  'Marcus', 'Laura', 'Eric', 'Hannah', 'Jason', 'Olivia', 'Ryan', 'Samantha'}
local lastNames = {'Smith', 'Johnson', 'Williams', 'Brown', 'Jones', 'Garcia', 'Miller', 'Davis', 'Martinez', 'Wilson',
  'Anderson', 'Taylor', 'Thomas', 'Moore', 'Jackson', 'Martin', 'Lee', 'Thompson', 'White', 'Harris', 'Clark',
  'Lewis', 'Walker', 'Hall', 'Young', 'King', 'Wright', 'Scott', 'Green', 'Baker'}

local colors = {
  ok = im.ImVec4(0.4, 1, 0.4, 1),
  bad = im.ImVec4(1, 0.35, 0.35, 1),
  warn = im.ImVec4(1, 0.8, 0.2, 1),
  dim = im.ImVec4(0.7, 0.7, 0.7, 1)
}

-- helpers

local function msg(text, time)
  ui_message(text, time or 5, 'trafficStops', 'traffic')
end

local function pick(list)
  return list[random(#list)]
end

local function roll(chance)
  return random() < chance
end

local function isImperial()
  return settings.getValue('uiUnitLength') == 'imperial'
end

local function formatSpeed(ms)
  if isImperial() then
    return string.format('%d mph', floor(ms * 2.23694 + 0.5))
  end
  return string.format('%d km/h', floor(ms * 3.6 + 0.5))
end

local function randomPlate()
  local letters = 'ABCDEFGHJKLMNPRSTUVWXYZ'
  local s = ''
  for _ = 1, 3 do
    local i = random(#letters)
    s = s .. letters:sub(i, i)
  end
  return string.format('%s-%04d', s, random(0, 9999))
end

local function getTrafficVeh(id)
  if not gameplay_traffic or not id then return nil end
  return gameplay_traffic.getTrafficData()[id]
end

local function getPlayer()
  local id = be:getPlayerVehicleID(0)
  local obj = id and getObjectByID(id)
  return id, obj
end

local function playerLightbarOn(playerId)
  local o = map.objects[playerId]
  return o and o.states and o.states.lightbar and o.states.lightbar > 0
end

-- records are kept per plate, because traffic keeps its plates when it respawns
local records = {}
local recordTime = 600         -- seconds before a vehicle that has been out of sight gets a new driver
local recordUnseenTime = 60

-- driver and vehicle record; the stop reason is set by setStopReason
local function generateRecord(veh, obj)
  local plate = obj and obj:getDynDataFieldbyName('licenseText', 0)
  local hasPlate = plate and plate ~= ''
  local key = hasPlate and plate .. '|' .. (veh.modelName or '') or 'id' .. veh.id
  local old, now = records[key], os.time()
  if old then
    local expired = now - old.created > recordTime and now - old.seen > recordUnseenTime
    if not expired or (stop and stop.rec == old) then
      old.seen = now
      return old
    end
  end
  if not hasPlate then plate = randomPlate() end

  local r = random()
  local license = r < 0.82 and 'Valid' or (r < 0.90 and 'Suspended' or (r < 0.96 and 'Expired' or 'None on file'))

  local year = tonumber(os.date('%Y')) - random(17, 80)
  local rec = {
    name = pick(firstNames) .. ' ' .. pick(lastNames),
    dob = string.format('%04d-%02d-%02d', year, random(1, 12), random(1, 28)),
    license = license,
    warrant = roll(0.05),
    plate = plate,
    model = veh.modelName or 'Unknown vehicle',
    registration = roll(0.9) and 'Valid' or 'Expired',
    insurance = roll(0.92) and 'Insured' or 'No insurance',
    stolen = roll(0.02),
    overBy = 0,
  }
  rec.created, rec.seen = now, now
  records[key] = rec
  return rec
end

local function setStopReason(rec, veh)
  rec.moving = false
  local violation = trafficStopsViolations and trafficStopsViolations.getViolation(veh.id)
  if violation and violation.reason then
    rec.reason = violation.reason
    rec.overBy = violation.overBy or 0
    rec.moving = violation.type ~= 'speeding' -- speeding is already fined by overBy
    return
  end

  -- reason for the stop: speed against the posted limit at the moment the stop was started
  local limit = veh.tracking and veh.tracking.speedLimit
  if limit and limit > 0 and veh.speed > limit + 1.4 then
    rec.reason = string.format('Speeding: %s in a %s zone', formatSpeed(veh.speed), formatSpeed(limit))
    rec.overBy = veh.speed - limit
  else
    rec.reason = trafficStopsAlpr and trafficStopsAlpr.getReason(veh.id) or 'Officer discretion (no recorded speeding)'
    rec.overBy = 0
  end
end

local function citationAmount(rec)
  local amount = 0
  local over = rec.overBy * 3.6 -- km/h
  if over > 30 then amount = amount + 400
  elseif over > 15 then amount = amount + 250
  elseif over > 0 then amount = amount + 150 end
  if rec.moving then amount = amount + 200 end
  if rec.license ~= 'Valid' then amount = amount + 300 end
  if rec.registration ~= 'Valid' then amount = amount + 100 end
  if rec.insurance ~= 'Insured' then amount = amount + 250 end
  if amount == 0 then amount = 100 end
  return amount
end

-- stop control

local function clearStop()
  if not stop then return end
  local veh = getTrafficVeh(stop.id)
  local obj = getObjectByID(stop.id)
  if obj then
    obj:queueLuaCommand('ai.setPullOver(false)')
    obj:queueLuaCommand('electrics.set_warn_signal(0)')
    obj:queueLuaCommand('controller.setFreeze(0)')
  end
  if veh and veh.role then
    veh.role.lockAction = false
    veh.role:resetAction()
    if stop.prevRespawn ~= nil then veh.enableRespawn = stop.prevRespawn end
  end
  stop = nil
end

local function startPursuit(reason)
  if not stop then return end
  local id = stop.id
  local veh = getTrafficVeh(id)
  local obj = getObjectByID(id)
  if obj then
    obj:queueLuaCommand('ai.setPullOver(false)')
    obj:queueLuaCommand('electrics.set_warn_signal(0)')
    obj:queueLuaCommand('controller.setFreeze(0)')
  end
  if veh and veh.role then
    veh.role.lockAction = false
    if stop.prevRespawn ~= nil then veh.enableRespawn = stop.prevRespawn end
  end
  stop = nil
  stats.pursuits = stats.pursuits + 1
  msg(reason or 'The vehicle is fleeing!', 6)
  if gameplay_police then
    gameplay_police.setPursuitMode(1, id)
  end
end

local function initiateStop()
  if stop then
    msg('A traffic stop is already active. Release it first.')
    return
  end
  if not gameplay_traffic or gameplay_traffic.getState() ~= 'on' then
    msg('Start AI traffic first.')
    return
  end

  local playerId, plObj = getPlayer()
  if not plObj then return end
  if not playerLightbarOn(playerId) then
    msg('Turn on your lightbar to start a traffic stop.')
    return
  end

  local plPos = vec3(plObj:getPosition())
  local plDir = vec3(plObj:getDirectionVector())
  plDir:normalize()

  local bestId, bestDist
  for id, veh in pairs(gameplay_traffic.getTrafficData()) do
    if id ~= playerId and veh.isAi and veh.state == 'active' and veh.role and veh.role.name ~= 'police'
    and veh.role.state ~= 'flee' and veh.role.state ~= 'disabled'
    and not (trafficStopsUnits and trafficStopsUnits.isTarget(id)) then
      local rel = veh.pos - plPos
      local dist = rel:length()
      if dist > 1 and dist <= searchDist then
        rel:normalize()
        if rel:dot(plDir) >= searchCone and (not bestDist or dist < bestDist) then
          bestId, bestDist = id, dist
        end
      end
    end
  end

  if not bestId then
    msg('No vehicle in front of you to pull over.')
    return
  end

  local veh = getTrafficVeh(bestId)
  local obj = getObjectByID(bestId)
  local rec = generateRecord(veh, obj)
  setStopReason(rec, veh)
  if trafficStopsViolations then trafficStopsViolations.clear(bestId) end

  stop = {
    id = bestId,
    state = 'pullingOver',
    timer = 0,
    stillTimer = 0,
    rec = rec,
    ranPlate = false,
    ranLicense = false,
    approached = false,
    prevRespawn = veh.enableRespawn,
  }
  stats.stops = stats.stops + 1
  menuOpen = true

  -- some drivers run right away; wanted drivers are far more likely to
  local fleeChance = 0.05
  if rec.warrant then fleeChance = fleeChance + 0.35 end
  if rec.stolen then fleeChance = fleeChance + 0.5 end
  if rec.license ~= 'Valid' then fleeChance = fleeChance + 0.1 end
  if roll(fleeChance) then
    startPursuit('The ' .. rec.model .. ' is not stopping. Pursuit started!')
    return
  end

  veh.role:setAction('pullOver', {dist = max(15, veh:getBrakingDistance(veh.speed, 0.6)), useWarnSignal = false})
  veh.role.lockAction = true -- keep traffic logic from cancelling the stop
  veh.enableRespawn = false
  veh:modifyRespawnValues(800, 40)
  obj:queueLuaCommand('ai.setPullOver(true)')
  msg('Pulling over: ' .. rec.model)
end

local function releaseVehicle(text)
  if not stop then return end
  clearStop()
  msg(text or 'Traffic stop ended. Vehicle released.')
end

local function finish(outcome)
  if not stop then return end
  local rec = stop.rec
  if outcome == 'warning' then
    stats.warnings = stats.warnings + 1
    releaseVehicle('Warning issued to ' .. rec.name .. '. Vehicle released.')
  elseif outcome == 'citation' then
    stats.citations = stats.citations + 1
    releaseVehicle(string.format('Citation issued to %s: $%d. Vehicle released.', rec.name, citationAmount(rec)))
  elseif outcome == 'arrest' then
    local resistChance = (rec.warrant or rec.stolen) and 0.25 or 0.08
    if roll(resistChance) then
      startPursuit(rec.name .. ' is fleeing arrest!')
      return
    end
    stats.arrests = stats.arrests + 1
    rec.created, rec.seen = 0, 0 -- next time this vehicle appears it has a new driver
    stop.state = 'arrested'
    local obj = getObjectByID(stop.id)
    if obj then obj:queueLuaCommand('controller.setFreeze(1)') end
    msg(rec.name .. ' is under arrest. Drive away to clear the scene.', 6)
  end
end

-- menu

local function statusText(label, value, good)
  im.Text(label .. ': ')
  im.SameLine()
  im.TextColored(good and colors.ok or colors.bad, value)
end

local function drawMenu()
  local rec = stop.rec
  im.SetNextWindowPos(im.ImVec2(40, 200), im.Cond_FirstUseEver)
  if im.Begin('Traffic Stop', nil, im.WindowFlags_AlwaysAutoResize) then
    if stop.state == 'pullingOver' then
      im.TextColored(colors.warn, 'Vehicle is pulling over...')
      im.Text(rec.model)
    elseif stop.state == 'arrested' then
      im.TextColored(colors.warn, 'Suspect in custody')
      im.Text(rec.name .. ' - ' .. rec.model)
      im.TextColored(colors.dim, 'Drive away to clear the scene.')
      if im.Button('Clear scene now') then releaseVehicle('Scene cleared.') end
    else
      im.Text(rec.model)
      im.TextColored(colors.dim, 'Reason: ' .. rec.reason)
      im.Separator()

      if not stop.ranPlate then
        if im.Button('Run plate') then stop.ranPlate = true end
      else
        im.Text('Plate: ' .. rec.plate)
        if rec.stolen then
          im.TextColored(colors.bad, 'REPORTED STOLEN')
        end
        statusText('Registration', rec.registration, rec.registration == 'Valid')
        statusText('Insurance', rec.insurance, rec.insurance == 'Insured')
      end

      if not stop.ranLicense then
        if im.Button('Check driver license') then stop.ranLicense = true end
      else
        im.Text('Driver: ' .. rec.name)
        im.Text('DOB: ' .. rec.dob)
        statusText('License', rec.license, rec.license == 'Valid')
        statusText('Warrants', rec.warrant and 'ACTIVE WARRANT' or 'None', not rec.warrant)
      end

      im.Separator()
      if im.Button('Warning') then finish('warning') end
      im.SameLine()
      if im.Button(string.format('Citation ($%d)', citationAmount(rec))) then finish('citation') end
      im.SameLine()
      if im.Button('Arrest') then finish('arrest') end
      im.SameLine()
      if im.Button('Release') then releaseVehicle() end
    end

    im.Separator()
    im.TextColored(colors.dim, string.format('Session: %d stops, %d warnings, %d citations, %d arrests, %d pursuits',
      stats.stops, stats.warnings, stats.citations, stats.arrests, stats.pursuits))
  end
  im.End()
end

-- update loop

local function onUpdate(dtReal, dtSim)
  if not stop then return end

  local veh = getTrafficVeh(stop.id)
  if not veh or not getObjectByID(stop.id) then
    stop = nil
    msg('Traffic stop ended: vehicle lost.')
    return
  end

  local _, plObj = getPlayer()
  local dist = plObj and vec3(plObj:getPosition()):distance(veh.pos) or math.huge

  if stop.state == 'pullingOver' then
    stop.timer = stop.timer + dtSim
    if veh.speed < stopSpeed then
      stop.stillTimer = stop.stillTimer + dtSim
      if stop.stillTimer >= stopHoldTime then
        stop.state = 'stopped'
        veh:setAiMode('stop')
        getObjectByID(stop.id):queueLuaCommand('electrics.set_warn_signal(1)')
        msg('Vehicle stopped. Approach the driver.')
      end
    else
      stop.stillTimer = 0
      if stop.timer > pullOverTimeout then
        startPursuit('The ' .. stop.rec.model .. ' refused to stop. Pursuit started!')
        return
      end
    end
  elseif stop.state == 'stopped' then
    if not stop.approached and dist <= approachDist then
      stop.approached = true
      local rec = stop.rec
      local runChance = 0.02
      if rec.warrant then runChance = runChance + 0.3 end
      if rec.stolen then runChance = runChance + 0.4 end
      if roll(runChance) then
        startPursuit(rec.model .. ' took off as you approached!')
        return
      end
    end
  elseif stop.state == 'arrested' then
    if dist > arrestCleanupDist then
      clearStop()
      return
    end
  end

  if menuOpen and dist <= menuDist then
    drawMenu()
  end
end

local function toggleMenu()
  menuOpen = not menuOpen
end

local function onClientEndMission()
  stop = nil
  records = {}
end

local function onVehicleDestroyed(id)
  if stop and stop.id == id then stop = nil end
end

local function onTrafficStopped()
  stop = nil
end

M.initiateStop = initiateStop
M.releaseVehicle = function() releaseVehicle() end
M.toggleMenu = toggleMenu
M.startPursuit = startPursuit
M.getStats = function() return stats end

M.getStop = function() return stop end
M.getRecord = function(id)
  local veh, obj = getTrafficVeh(id), getObjectByID(id)
  if not veh and obj and gameplay_parking and (gameplay_parking.getParkedCarsData() or {})[id] then
    local data = core_vehicles.getModel(obj.jbeam)
    local model = data and data.model
    local name = model and model.Name or obj.jbeam
    veh = {id = id, modelName = model and model.Brand and model.Brand .. ' ' .. name or name}
  end
  return veh and obj and generateRecord(veh, obj)
end

M.onUpdate = onUpdate
M.onClientEndMission = onClientEndMission
M.onVehicleDestroyed = onVehicleDestroyed
M.onTrafficStopped = onTrafficStopped

return M
