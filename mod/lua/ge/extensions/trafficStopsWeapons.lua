-- Pistol and spike strips.
-- In a vehicle the pistol aims at the mouse cursor; on foot it aims at the center of the screen.

local M = {}

local im = ui_imgui

-- tunables
local magazine = 15
local reloadTime = 2
local fireDelay = 0.2
local maxRange = 250                 -- meters
local engineHits = 4                 -- hits to the front of a vehicle that disable its engine
local tireSurrender = 0.35           -- chance a fleeing suspect gives up after a tire is shot out
local bodySurrender = 0.15
local stopFleeChance = 0.5           -- chance a driver you pulled over runs if you shoot their vehicle
local stripHalfWidth = 3.5           -- meters
local stripTime = 180                -- seconds
local maxStrips = 3

local drawn = false
local ammo, reload, cooldown = magazine, 0, 0
local frontHits = {}                 -- [vehicle id] = hits
local surrendered = {}               -- [vehicle id] = true
local surrenderTimer = 0
local tracers = {}                   -- {from, to, time}
local strips = {}                    -- {a, b, center, age}

local function msg(text)
  ui_message(text, 4, 'trafficStopsWeapons', 'traffic')
end

local function sound(name)
  if trafficStopsDispatch then trafficStopsDispatch.sound(name) end
end

local function traffic()
  return gameplay_traffic and gameplay_traffic.getTrafficData() or {}
end

local function isWalking()
  return gameplay_walk and gameplay_walk.isWalking() or false
end

-- pistol

local function getAim()
  if isWalking() then
    return vec3(core_camera.getPosition()), vec3(core_camera.getForward()):normalized()
  end
  local ray = getCameraMouseRay()
  return vec3(ray.pos), vec3(ray.dir):normalized()
end

local function findHit(pos, dir)
  local best, bestId = castRayStatic(pos, dir, maxRange), nil
  local plId = be:getPlayerVehicleID(0)
  for _, obj in ipairs(getAllVehiclesByType()) do
    local id = obj:getId()
    if id ~= plId and be:getObjectActive(id) then
      local near, far = intersectsRay_OBB(pos, dir, vec3(be:getObjectOOBBCenterXYZ(id)), vec3(be:getObjectOOBBHalfAxisXYZ(id, 0)),
        vec3(be:getObjectOOBBHalfAxisXYZ(id, 1)), vec3(be:getObjectOOBBHalfAxisXYZ(id, 2)))
      if near and far and near <= far and near > 0 and near < best then best, bestId = near, id end
    end
  end
  return best, bestId
end

-- runs in the vehicle: pops the tire in the bullet's path, or reports a body hit
local hitCommand = [[
local o, d, entry = vec3(%f, %f, %f), vec3(%f, %f, %f), %f
local base, best, bestId = vec3(obj:getPosition()), nil, nil
for i, w in pairs(wheels.wheels) do
  if not w.isTireDeflated then
    local c = base + (vec3(obj:getNodePosition(w.node1)) + vec3(obj:getNodePosition(w.node2))) * 0.5
    local r = c - o
    local t = r:dot(d)
    if t > 0 and t < entry + 1.2 and (r - d * t):length() < (w.radius or 0.3) + 0.08 and (not best or t < best) then best, bestId = t, i end
  end
end
if bestId then beamstate.deflateTire(bestId) end
obj:queueGameEngineLua('if trafficStopsWeapons then trafficStopsWeapons.onHit(' .. obj:getId() .. ',' .. tostring(bestId ~= nil) .. ',%s) end')
]]

local function fire()
  if not drawn or cooldown > 0 or reload > 0 then return end
  local plId = be:getPlayerVehicleID(0)
  local plObj = plId and getObjectByID(plId)
  if not plObj then return end
  cooldown = fireDelay
  ammo = ammo - 1
  sound('gunshot')

  local pos, dir = getAim()
  local dist, id = findHit(pos, dir)
  local target = pos + dir * dist
  local muzzle = vec3(plObj:getPosition()) + vec3(0, 0, isWalking() and 1.4 or 1)
  table.insert(tracers, {from = muzzle, to = target, time = 0.25})

  if id then
    local obj = getObjectByID(id)
    local forward = (target - vec3(be:getObjectOOBBCenterXYZ(id))):dot(vec3(obj:getDirectionVector()))
    obj:queueLuaCommand(string.format(hitCommand, pos.x, pos.y, pos.z, dir.x, dir.y, dir.z, dist, tostring(forward > 0.8)))
  end
  if ammo <= 0 then
    reload = reloadTime
    sound('reload')
  end
end

local function giveUp(id)
  surrendered[id] = true
  msg('The suspect is giving up!')
end

local function onHit(id, tire, front)
  local veh = traffic()[id]
  if tire then
    msg('Tire hit')
  elseif front then
    frontHits[id] = (frontHits[id] or 0) + 1
    if frontHits[id] == engineHits then
      local obj = getObjectByID(id)
      if obj then obj:queueLuaCommand('for _, e in pairs(powertrain.getDevicesByCategory("engine") or {}) do if e.disable then e:disable() end end') end
      msg('Engine disabled')
    end
  end
  if not veh or not veh.isAi then return end
  if trafficStopsDispatch then trafficStopsDispatch.shotsFired() end
  if veh.role.name == 'police' then return end

  local stop = trafficStops and trafficStops.getStop()
  if veh.pursuit.mode >= 1 then
    if not surrendered[id] and math.random() < (tire and tireSurrender or bodySurrender) then giveUp(id) end
  elseif stop and stop.id == id then
    if stop.state ~= 'arrested' and math.random() < stopFleeChance then
      trafficStops.startPursuit('The driver panicked and is fleeing!')
    end
  elseif veh.role.name == 'standard' and veh.role.state == 'none' then
    veh.role:setAction('fleePostCrash', {})
  end
end

-- spike strips

local function ground(pos)
  return vec3(pos.x, pos.y, be:getSurfaceHeightBelow(pos + vec3(0, 0, 1.5)) + 0.04)
end

local function toggleStrip()
  local plId = be:getPlayerVehicleID(0)
  local plObj = plId and getObjectByID(plId)
  if not plObj then return end
  local pos, dir = vec3(plObj:getPosition()), vec3(plObj:getDirectionVector())
  for i, strip in ipairs(strips) do
    if strip.center:distance(pos) < 10 then
      table.remove(strips, i)
      msg('Spike strip picked up')
      return
    end
  end
  if #strips >= maxStrips then
    msg('No spike strips left. Pick one up first.')
    return
  end
  dir.z = 0
  dir:normalize()
  local center = pos - dir * (isWalking() and 2 or 5)
  local side = vec3(dir.y, -dir.x, 0) * stripHalfWidth
  table.insert(strips, {a = ground(center - side), b = ground(center + side), center = ground(center), age = 0})
  msg('Spike strip deployed behind you')
end

local stripCommand = [[
local a, b, base, popped = vec3(%f, %f, %f), vec3(%f, %f, %f), vec3(obj:getPosition()), false
for i, w in pairs(wheels.wheels) do
  if not w.isTireDeflated then
    local c = base + (vec3(obj:getNodePosition(w.node1)) + vec3(obj:getNodePosition(w.node2))) * 0.5
    local t = math.max(0, math.min(1, (c - a):dot(b - a) / (b - a):dot(b - a)))
    if (a + (b - a) * t - c):length() < (w.radius or 0.3) + 0.2 then beamstate.deflateTire(i) popped = true end
  end
end
if popped then obj:queueGameEngineLua('if trafficStopsWeapons then trafficStopsWeapons.onSpiked(' .. obj:getId() .. ') end') end
]]

local function onSpiked(id)
  local veh = traffic()[id]
  msg('Spike strip hit' .. (veh and veh.modelName and ': ' .. veh.modelName or ''))
  if veh and veh.pursuit.mode >= 1 and not surrendered[id] and math.random() < tireSurrender then giveUp(id) end
end

local function updateStrips(dtSim)
  local metal, spike = ColorF(0.15, 0.15, 0.15, 1), ColorF(0.8, 0.8, 0.8, 1)
  for i = #strips, 1, -1 do
    local strip = strips[i]
    strip.age = strip.age + dtSim
    if strip.age > stripTime then
      table.remove(strips, i)
    else
      debugDrawer:drawCylinder(strip.a, strip.b, 0.05, metal)
      for k = 0, 14 do
        local p = strip.a + (strip.b - strip.a) * (k / 14)
        debugDrawer:drawCylinder(p, p + vec3(0, 0, 0.1), 0.015, spike)
      end
      for id, veh in pairs(traffic()) do -- police and your own vehicle are never spiked
        if veh.isAi and veh.role and veh.role.name ~= 'police' and veh.speed > 0.5 and veh.pos:distance(strip.center) < 12 then
          local obj = getObjectByID(id)
          if obj then obj:queueLuaCommand(string.format(stripCommand, strip.a.x, strip.a.y, strip.a.z, strip.b.x, strip.b.y, strip.b.z)) end
        end
      end
    end
  end
end

-- display

local function drawCrosshair()
  local viewport = im.GetMainViewport()
  local center
  if isWalking() then
    center = im.ImVec2(viewport.Pos.x + viewport.Size.x * 0.5, viewport.Pos.y + viewport.Size.y * 0.5)
  else
    center = im.GetMousePos()
  end
  local list = im.GetForegroundDrawList2(viewport)
  local color = im.GetColorU322(reload > 0 and im.ImVec4(1, 0.6, 0.1, 0.9) or im.ImVec4(1, 0.2, 0.2, 0.9))
  im.ImDrawList_AddCircle(list, center, 12, color, 24, 2)
  im.ImDrawList_AddCircleFilled(list, center, 2, color, 8)
end

local function drawAmmo()
  local flags = im.flags(im.WindowFlags_NoTitleBar, im.WindowFlags_AlwaysAutoResize, im.WindowFlags_NoCollapse,
    im.WindowFlags_NoDocking, im.WindowFlags_NoFocusOnAppearing)
  im.SetNextWindowPos(im.ImVec2(40, 420), im.Cond_FirstUseEver)
  im.SetNextWindowBgAlpha(0.65)
  if im.Begin('Pistol##trafficStopsWeapons', nil, flags) then
    im.SetWindowFontScale(1.3)
    im.Text(reload > 0 and 'Reloading...' or string.format('Pistol %d / %d', ammo, magazine))
    im.SetWindowFontScale(1)
  end
  im.End()
end

local function onUpdate(dtReal, dtSim)
  cooldown = math.max(0, cooldown - dtReal)
  if reload > 0 then
    reload = reload - dtReal
    if reload <= 0 then reload, ammo = 0, magazine end
  end

  for i = #tracers, 1, -1 do
    local t = tracers[i]
    t.time = t.time - dtReal
    if t.time <= 0 then
      table.remove(tracers, i)
    else
      if t.time > 0.18 then debugDrawer:drawLine(t.from, t.to, ColorF(1, 0.9, 0.4, 1)) end
      debugDrawer:drawSphere(t.to, 0.05, ColorF(1, 0.7, 0.2, 1))
    end
  end
  if #strips > 0 then updateStrips(dtSim) end

  surrenderTimer = surrenderTimer - dtSim
  if surrenderTimer <= 0 then
    surrenderTimer = 1
    for id in pairs(surrendered) do
      local veh = traffic()[id]
      if veh and veh.pursuit.mode >= 1 then
        veh:setAiMode('stop') -- repeated because the game's pursuit logic can order it to flee again
      else
        surrendered[id] = nil
      end
    end
  end

  if drawn and be:getPlayerVehicleID(0) ~= -1 then
    drawCrosshair()
    drawAmmo()
  end
end

local function forget(id)
  frontHits[id], surrendered[id] = nil, nil
end

local function reset()
  frontHits, surrendered, tracers, strips, drawn = {}, {}, {}, {}, false
end

M.fire = fire
M.toggleDrawn = function()
  drawn = not drawn
  msg(drawn and 'Pistol drawn' or 'Pistol holstered')
end
M.toggleStrip = toggleStrip
M.onHit = onHit
M.onSpiked = onSpiked

M.onUpdate = onUpdate
M.onVehicleResetted = forget
M.onVehicleDestroyed = forget
M.onClientEndMission = reset

return M
