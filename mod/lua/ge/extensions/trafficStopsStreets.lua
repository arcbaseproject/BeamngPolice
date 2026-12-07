-- Made-up street names. BeamNG maps have none, so roads are grouped into streets and named from the
-- road graph. The same map always gets the same names.

local M = {}

local im = ui_imgui
local placeColor = im.ImVec4(0.4, 0.8, 1, 1)

-- tunables
local maxTurn = 45                   -- degrees, a road bending more than this at a junction is a new street
local shortStreet = 80               -- meters, shorter pieces take the name of the street they join
local highwaySpeed = 22              -- m/s, long roads at least this fast are highways
local highwayLength = 800
local roadDist = 30                  -- meters from a road that still counts as on it
local crossDist = 1000               -- meters, how far ahead to look for the next cross street

local bases = {'Maple', 'Oak', 'Cedar', 'Pine', 'Elm', 'Walnut', 'Chestnut', 'Willow', 'Birch', 'Aspen', 'Main', 'Park',
  'Lake', 'Hill', 'River', 'Spring', 'Sunset', 'Highland', 'Valley', 'Mill', 'Church', 'School', 'Market', 'Union',
  'Franklin', 'Lincoln', 'Madison', 'Jefferson', 'Jackson', 'Monroe', 'Harrison', 'Grant', 'Cleveland', 'Wilson',
  'Garfield', 'Adams', 'Summit', 'Harbor', 'Bay', 'Ocean', 'Canyon', 'Ridge', 'Meadow', 'Orchard', 'Prospect', 'Center',
  'Liberty', 'Victoria', 'Mission', 'Pacific', 'Granite', 'Copper', 'Silver', 'Eagle', 'Falcon', 'Heron', 'Fox', 'Bear',
  'Juniper', 'Magnolia', 'Laurel', 'Hickory', 'Sycamore', 'Poplar', 'Railroad', 'Depot', 'Bridge', 'Quarry', 'Foothill',
  'Cypress', 'Coral', 'Delta', 'Baker', 'Carter', 'Fulton', 'Hudson', 'Mercer', 'Porter', 'Sutter', 'Turner'}
local suffixes = {'Street', 'Avenue', 'Road', 'Drive', 'Lane'}
local trailSuffixes = {'Trail', 'Track'}

local adjacent                       -- [node] = {node, ...}
local names                          -- [edge key] = street name
local visible = true
local current                        -- {street, heading, cross, crossDist}
local timer = 0
local place                          -- last location heard on the radio: {label, id, age, text}
local gps                            -- {id, label, pos, timer}
local placeTime = 180                -- seconds a radio location stays shown
local gpsArriveDist = 40             -- meters

local function edgeKey(a, b)
  a, b = tostring(a), tostring(b)
  return a < b and a .. '|' .. b or b .. '|' .. a
end

local function hash(text)
  local h = 7
  for i = 1, #text do h = (h * 31 + text:byte(i)) % 2147483647 end
  return h
end

local function pickName(street, used)
  local h = hash(street.key)
  if street.speed >= highwaySpeed and street.length >= highwayLength then
    for i = 0, 88 do
      local name = 'Highway ' .. (h + i) % 89 + 10
      if not used[name] then return name end
    end
  end
  local ends = street.drivability < 0.5 and trailSuffixes or suffixes
  -- every base once before any is repeated with another suffix, so names are easy to tell apart by ear
  for round = 0, #ends - 1 do
    local suffix = ends[(h + round) % #ends + 1]
    for i = 0, #bases - 1 do
      local base = bases[(h + i) % #bases + 1]
      local name = base .. ' ' .. suffix
      if not used[name] and (round > 0 or not used[base]) then
        used[base] = true
        return name
      end
    end
  end
  local n = 1
  while used['County Road ' .. n] do n = n + 1 end
  return 'County Road ' .. n
end

local function build()
  local nodes = map.getMap() and map.getMap().nodes
  if not nodes or not next(nodes) then return end
  adjacent, names = {}, {}

  -- undirected edges
  local edges, parent = {}, {}
  for a, node in pairs(nodes) do
    for b, link in pairs(node.links or {}) do
      local key = edgeKey(a, b)
      if nodes[b] and a ~= b and not edges[key] then
        edges[key] = {a = a, b = b, length = node.pos:distance(nodes[b].pos), speed = link.speedLimit or 0, drivability = link.drivability or 1}
        parent[key] = key
        adjacent[a], adjacent[b] = adjacent[a] or {}, adjacent[b] or {}
        table.insert(adjacent[a], b)
        table.insert(adjacent[b], a)
      end
    end
  end

  local function find(key)
    while parent[key] ~= key do
      parent[key] = parent[parent[key]]
      key = parent[key]
    end
    return key
  end

  -- join edges that continue through each node, straightest pair first
  local cosTurn = math.cos(math.rad(maxTurn))
  for id, list in pairs(adjacent) do
    table.sort(list, function(x, y) return tostring(x) < tostring(y) end)
    local pairsHere, dirs = {}, {}
    for i, other in ipairs(list) do
      dirs[i] = nodes[other].pos - nodes[id].pos
      dirs[i]:normalize()
    end
    for i = 1, #list do
      for j = i + 1, #list do
        local straight = -dirs[i]:dot(dirs[j])
        if straight >= cosTurn or (#list == 2 and straight > -0.2) then
          table.insert(pairsHere, {i = i, j = j, straight = straight})
        end
      end
    end
    table.sort(pairsHere, function(x, y)
      if x.straight ~= y.straight then return x.straight > y.straight end
      if x.i ~= y.i then return x.i < y.i end
      return x.j < y.j
    end)
    local taken = {}
    for _, p in ipairs(pairsHere) do
      if not taken[p.i] and not taken[p.j] then
        taken[p.i], taken[p.j] = true, true
        parent[find(edgeKey(id, list[p.i]))] = find(edgeKey(id, list[p.j]))
      end
    end
  end

  -- collect streets
  local byRoot, streets = {}, {}
  for key, edge in pairs(edges) do
    local root = find(key)
    local street = byRoot[root]
    if not street then
      street = {key = key, length = 0, speed = 0, drivability = 0, edges = {}}
      byRoot[root] = street
      table.insert(streets, street)
    end
    if key < street.key then street.key = key end
    street.length = street.length + edge.length
    street.speed = street.speed + edge.speed * edge.length
    street.drivability = street.drivability + edge.drivability * edge.length
    table.insert(street.edges, key)
  end
  for _, street in ipairs(streets) do
    local length = math.max(street.length, 0.01)
    street.speed, street.drivability = street.speed / length, street.drivability / length
  end
  table.sort(streets, function(x, y)
    if math.floor(x.length) ~= math.floor(y.length) then return x.length > y.length end
    return x.key < y.key
  end)

  -- longest first, so short pieces can borrow a name from a longer street they touch
  local used = {}
  for _, street in ipairs(streets) do
    local name
    if street.length < shortStreet then
      table.sort(street.edges)
      for _, key in ipairs(street.edges) do
        for _, id in ipairs({edges[key].a, edges[key].b}) do
          for _, other in ipairs(adjacent[id]) do name = name or names[edgeKey(id, other)] end
        end
      end
    end
    if not name then
      name = pickName(street, used)
      used[name] = true
    end
    for _, key in ipairs(street.edges) do names[key] = name end
  end
  log('I', 'trafficStopsStreets', string.format('Named %d streets', #streets))
end

local function ready()
  if not names then build() end
  return names ~= nil
end

local function getStreet(pos, dist)
  if not ready() then return nil end
  local a, b, d = map.findClosestRoad(pos)
  if not a or not b or d > (dist or roadDist) + 0.001 then return nil end
  return names[edgeKey(a, b)], a, b
end

-- follows the street in the driving direction until it meets another one
local function findCross(street, a, b, pos, dir)
  local nodes = map.getMap().nodes
  if (nodes[b].pos - nodes[a].pos):dot(dir) < 0 then a, b = b, a end
  local dist = pos:distance(nodes[b].pos)
  for _ = 1, 100 do
    if dist > crossDist then return nil end
    local nextNode, bestStraight
    local along = nodes[b].pos - nodes[a].pos
    along:normalize()
    for _, other in ipairs(adjacent[b] or {}) do
      if other ~= a then
        local name = names[edgeKey(b, other)]
        if name ~= street then return name, dist end
        local to = nodes[other].pos - nodes[b].pos
        to:normalize()
        local straight = to:dot(along)
        if not bestStraight or straight > bestStraight then nextNode, bestStraight = other, straight end
      end
    end
    if not nextNode then return nil end
    dist = dist + nodes[b].pos:distance(nodes[nextNode].pos)
    a, b = b, nextNode
  end
end

-- a point on the road behind, and the road nodes around it (far, near); nil if the road ends too soon
local function getRoadBehind(pos, dir, wantDist)
  if not ready() then return nil end
  local nodes = map.getMap().nodes
  local a, b
  for _, back in ipairs({0, 12, 25, 40}) do -- at a junction the closest road can be the cross street
    local _, n1, n2 = getStreet(pos - dir * back)
    if n1 then
      local along = nodes[n2].pos - nodes[n1].pos
      along:normalize()
      if math.abs(along:dot(dir)) > 0.7 then
        a, b = n1, n2
        break
      end
    end
  end
  if not a then return nil end
  if (nodes[b].pos - nodes[a].pos):dot(dir) < 0 then a, b = b, a end -- a is behind
  local dist = pos:distance(nodes[a].pos)
  for _ = 1, 100 do
    local back = nodes[a].pos - nodes[b].pos
    back:normalize()
    local far, bestStraight
    for _, other in ipairs(adjacent[a] or {}) do
      if other ~= b then
        local to = nodes[other].pos - nodes[a].pos
        to:normalize()
        local straight = to:dot(back)
        if straight > 0.3 and (not bestStraight or straight > bestStraight) then far, bestStraight = other, straight end
      end
    end
    if not far then return nil end
    local length = nodes[a].pos:distance(nodes[far].pos)
    if dist + length >= wantDist then
      local t = math.max(0, math.min(1, (wantDist - dist) / math.max(length, 0.01)))
      return nodes[a].pos + (nodes[far].pos - nodes[a].pos) * t, far, a
    end
    dist = dist + length
    a, b = far, a
  end
end

local function compass(dir)
  local list = {'north', 'northeast', 'east', 'southeast', 'south', 'southwest', 'west', 'northwest'}
  return list[math.floor((math.deg(math.atan2(dir.x, dir.y)) % 360) / 45 + 0.5) % 8 + 1]
end

local function updateCurrent()
  current = nil
  local id = be:getPlayerVehicleID(0)
  local obj = id and getObjectByID(id)
  if not obj then return end
  local pos, dir = vec3(obj:getPosition()), vec3(obj:getDirectionVector())
  local street, a, b = getStreet(pos)
  current = {street = street, heading = compass(dir)}
  if street then
    current.cross, current.crossDist = findCross(street, a, b, pos, dir)
  else
    current.near = getStreet(pos, 200)
  end
end

local function getLocationText()
  updateCurrent()
  if not current then return nil end
  if not current.street then return current.near and 'off road near ' .. current.near or nil end
  local text = current.street
  if current.cross then text = text .. ' approaching ' .. current.cross end
  return text .. ', heading ' .. current.heading
end

local function formatDist(meters)
  if settings.getValue('uiUnitLength') == 'imperial' then
    if meters < 320 then return string.format('%d ft', math.floor(meters * 3.28 / 50 + 0.5) * 50) end
    return string.format('%.1f mi', meters / 1609)
  end
  return string.format('%d m', math.floor(meters / 10 + 0.5) * 10)
end

-- where something is, as seen from the driver's seat
local function relative(id)
  local obj = id and getObjectByID(id)
  local plId = be:getPlayerVehicleID(0)
  local plObj = plId and getObjectByID(plId)
  if not obj or not plObj then return nil end
  local pos, plPos = vec3(obj:getPosition()), vec3(plObj:getPosition())
  local rel, dir = pos - plPos, vec3(plObj:getDirectionVector())
  local angle = math.deg(math.atan2(rel.x * dir.y - rel.y * dir.x, rel.x * dir.x + rel.y * dir.y)) -- right is positive
  local side = angle > 0 and 'right' or 'left'
  local where
  if math.abs(angle) < 30 then
    where = 'ahead'
  elseif math.abs(angle) < 70 then
    where = 'ahead ' .. side
  elseif math.abs(angle) < 120 then
    where = 'to your ' .. side
  elseif math.abs(angle) < 155 then
    where = 'behind ' .. side
  else
    where = 'behind you'
  end
  local dist = pos:distance(plPos)
  return {pos = pos, dist = dist, text = formatDist(dist) .. ' ' .. where}
end

local function setPlace(label, id)
  place = {label = label, id = id, age = 0}
end

local function stopGps()
  gps = nil
  core_groundMarkers.setPath(nil)
end

local function startGps()
  local target = place and relative(place.id)
  if not target then
    ui_message('No radio location to go to', 4, 'trafficStopsGps', 'traffic')
    return
  end
  gps = {id = place.id, label = place.label, pos = target.pos, timer = 0}
  core_groundMarkers.setPath(target.pos, {async = true})
  ui_message('GPS set: ' .. place.label, 4, 'trafficStopsGps', 'traffic')
end

local function toggleGps()
  if gps and (not place or place.id == gps.id) then
    stopGps()
    ui_message('GPS off', 4, 'trafficStopsGps', 'traffic')
  else
    startGps()
  end
end

local function updatePlace(dt)
  if place then
    place.age = place.age + dt
    local target = relative(place.id)
    if not target or place.age > placeTime then
      place = nil
    else
      local street = getStreet(target.pos)
      place.text = (street and street .. ', ' or '') .. target.text
    end
  end
  if gps then
    gps.timer = gps.timer + dt
    local target = relative(gps.id)
    if not target or target.dist < gpsArriveDist then
      ui_message(target and 'Arrived: ' .. gps.label or 'GPS target lost', 4, 'trafficStopsGps', 'traffic')
      stopGps()
    elseif gps.timer > 5 and target.pos:distance(gps.pos) > 60 then -- the target is driving
      gps.timer, gps.pos = 0, target.pos
      core_groundMarkers.setPath(target.pos, {async = true})
    end
  end
end

local function draw()
  local flags = im.flags(im.WindowFlags_NoTitleBar, im.WindowFlags_AlwaysAutoResize, im.WindowFlags_NoCollapse,
    im.WindowFlags_NoDocking, im.WindowFlags_NoFocusOnAppearing)
  im.SetNextWindowPos(im.ImVec2(40, 110), im.Cond_FirstUseEver)
  im.SetNextWindowBgAlpha(0.65)
  if im.Begin('Street##trafficStopsStreets', nil, flags) then
    im.SetWindowFontScale(1.6)
    im.Text(current.street or (current.near and 'Near ' .. current.near) or 'Off road')
    im.SetWindowFontScale(1.1)
    im.Text('Heading ' .. current.heading)
    if current.cross then im.Text(string.format('Next: %s (%s)', current.cross, formatDist(current.crossDist))) end
    if place and place.text then
      im.Separator()
      im.TextColored(placeColor, place.label)
      im.Text(place.text)
    end
    im.SetWindowFontScale(1)
  end
  im.End()
end

local function onUpdate(dtReal)
  timer = timer - dtReal
  if timer <= 0 then
    timer = 0.3
    updatePlace(0.3)
    if visible then updateCurrent() end
  end
  if visible and current then draw() end
end

local function reset()
  names, adjacent, current = nil, nil, nil
end

M.getStreet = function(pos) return (getStreet(pos)) end
M.getLocationText = getLocationText
M.getRoadBehind = getRoadBehind
M.setPlace = setPlace
M.startGps = startGps
M.toggleGps = toggleGps
M.toggle = function() visible = not visible end

M.onUpdate = onUpdate
M.onNavgraphReloaded = reset
M.onClientEndMission = function()
  reset()
  place, gps = nil, nil
end

return M
