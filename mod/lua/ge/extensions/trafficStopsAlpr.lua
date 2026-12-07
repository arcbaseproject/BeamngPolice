-- Automatic license plate reader. Cameras on your car read the plates of traffic and parked vehicles.

local M = {}

local im = ui_imgui

-- tunables
local range = 30                     -- meters
local cameraCone = 0.5               -- how far off straight ahead or behind the cameras see (dot product)
local plateAngle = 0.35              -- how squarely a plate must face the camera (dot product)
local rereadTime = 90                -- seconds before the same vehicle is read again
local switchDist = 5                 -- meters closer another car must be to replace the one shown
local holdTime = 4                   -- seconds a car stays shown after leaving the camera's view
local hitTime = 60                   -- seconds a hit stays at the top of the window

local colors = {
  ok = im.ImVec4(0.4, 1, 0.4, 1),
  flag = im.ImVec4(1, 0.8, 0.2, 1),
  hit = im.ImVec4(1, 0.3, 0.3, 1),
  dim = im.ImVec4(0.7, 0.7, 0.7, 1)
}

local enabled = true
local timer, now = 0, 0
local lastRead = {}                  -- [vehicle id] = time
local known = {}                     -- [vehicle id] = latest read: {plate, model, level, status}
local shown = {}                     -- [camera] = {id, time}
local hits = {}                      -- [vehicle id] = reason, for the traffic stop
local hit                            -- latest hit: {id, time, read}

-- hits sound an alert, flags are only listed
local function check(rec)
  if rec.stolen then return 'hit', 'STOLEN' end
  if rec.warrant then return 'hit', 'WARRANT' end
  if rec.license ~= 'Valid' then return 'flag', 'LICENSE ' .. rec.license:upper() end
  if rec.registration ~= 'Valid' then return 'flag', 'REG EXPIRED' end
  if rec.insurance ~= 'Insured' then return 'flag', 'NO INSURANCE' end
  return 'ok', 'CLEAR'
end

local function read(id, camera)
  local rec = trafficStops.getRecord(id)
  if not rec then return end
  lastRead[id] = now
  local level, status = check(rec)
  local entry = {plate = rec.plate, model = rec.model, level = level, status = status}
  known[id] = entry

  hits[id] = level ~= 'ok' and 'ALPR: ' .. status:lower() or nil
  if level == 'hit' then
    hit = {id = id, time = now, read = entry}
    Engine.Audio.playOnce('AudioGui', 'event:UI_CountdownGo')
    ui_message(string.format('ALPR HIT: %s - %s %s (%s camera)', status, rec.model, rec.plate, camera), 8, 'trafficStopsAlpr', 'traffic')
  end
end

local function scan()
  local plId = be:getPlayerVehicleID(0)
  local plObj = plId and getObjectByID(plId)
  if not plObj then return end
  local plPos, plDir = vec3(plObj:getPosition()), vec3(plObj:getDirectionVector())

  local nearest = {}                 -- every plate is checked, but only the closest car per camera is shown

  local function try(id)
    local obj = id ~= plId and getObjectByID(id)
    if not obj or not be:getObjectActive(id) then return end
    local rel = vec3(obj:getPosition()) - plPos
    local dist = rel:length()
    if dist < 1 or dist > range then return end
    rel:normalize()
    local side = rel:dot(plDir)
    if math.abs(side) < cameraCone or math.abs(rel:dot(vec3(obj:getDirectionVector()))) < plateAngle then return end
    if castRayStatic(plPos + vec3(0, 0, 1), rel, dist) < dist - 2 then return end -- a wall is in the way
    local camera = side > 0 and 'front' or 'rear'
    if not lastRead[id] or now - lastRead[id] >= rereadTime then read(id, camera) end
    if known[id] then
      if shown[camera] and shown[camera].id == id then dist = dist - switchDist end
      if not nearest[camera] or dist < nearest[camera].dist then nearest[camera] = {id = id, dist = dist} end
    end
  end

  if gameplay_traffic then
    for id, veh in pairs(gameplay_traffic.getTrafficData()) do
      if veh.isAi and veh.role and veh.role.name ~= 'police' then try(id) end
    end
  end
  if gameplay_parking then
    for id in pairs(gameplay_parking.getParkedCarsData() or {}) do try(id) end
  end

  for _, camera in ipairs({'front', 'rear'}) do
    if nearest[camera] then
      shown[camera] = {id = nearest[camera].id, time = now}
    elseif shown[camera] and now - shown[camera].time > holdTime then
      shown[camera] = nil
    end
  end
end

local function draw()
  local flags = im.flags(im.WindowFlags_AlwaysAutoResize, im.WindowFlags_NoCollapse, im.WindowFlags_NoDocking,
    im.WindowFlags_NoFocusOnAppearing)
  im.SetNextWindowPos(im.ImVec2(420, 110), im.Cond_FirstUseEver)
  im.SetNextWindowBgAlpha(0.65)
  if im.Begin('ALPR##trafficStopsAlpr', nil, flags) then
    if hit then
      im.SetWindowFontScale(1.4)
      im.TextColored(colors.hit, hit.read.status .. ': ' .. hit.read.plate)
      im.SetWindowFontScale(1)
      im.TextColored(colors.hit, hit.read.model .. (hit.where or ''))
      im.Separator()
    end
    for _, camera in ipairs({'front', 'rear'}) do
      local entry = shown[camera] and known[shown[camera].id]
      im.TextColored(colors.dim, camera == 'front' and 'FRONT' or 'REAR')
      im.SameLine(70)
      if entry then
        im.TextColored(colors[entry.level], entry.plate .. '  ' .. entry.status)
        im.TextColored(colors.dim, entry.model)
      else
        im.TextColored(colors.dim, '---')
        im.Text(' ') -- keeps the window the same height
      end
    end
  end
  im.End()
end

local function updateHit()
  if not hit then return end
  local obj, plObj = getObjectByID(hit.id), getObjectByID(be:getPlayerVehicleID(0) or -1)
  if not hits[hit.id] or not obj or not plObj or now - hit.time > hitTime then
    hit = nil
    return
  end
  local rel = vec3(obj:getPosition()) - vec3(plObj:getPosition())
  local dist = rel:length()
  local ahead = rel:dot(vec3(plObj:getDirectionVector())) > 0 and 'ahead' or 'behind'
  if settings.getValue('uiUnitLength') == 'imperial' then
    hit.where = string.format(', %d ft %s', math.floor(dist * 3.28 / 10 + 0.5) * 10, ahead)
  else
    hit.where = string.format(', %d m %s', math.floor(dist + 0.5), ahead)
  end
end

local function onUpdate(dtReal, dtSim)
  if not enabled or not trafficStops then return end
  now = now + dtSim
  timer = timer + dtReal
  if timer >= 0.4 then
    timer = 0
    scan()
    updateHit()
  end
  if getObjectByID(be:getPlayerVehicleID(0) or -1) then draw() end
end

local function forget(id) 
  lastRead[id], hits[id], known[id] = nil, nil, nil
  if hit and hit.id == id then hit = nil end
end

local function reset()
  lastRead, known, shown, hits, hit = {}, {}, {}, {}, nil
end

M.toggle = function()
  enabled = not enabled
  ui_message(enabled and 'ALPR on' or 'ALPR off', 3, 'trafficStopsAlpr', 'traffic')
end
M.getReason = function(id) return hits[id] end
M.getHitId = function() return hit and hit.id, hit and hit.read.status end

M.onUpdate = onUpdate
M.onVehicleResetted = forget
M.onVehicleDestroyed = forget
M.onClientEndMission = reset

return M
