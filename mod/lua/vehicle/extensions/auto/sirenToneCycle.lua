-- Siren controls on top of Improved Siren Mod (sirenmodVE):
--   cycle():         off -> Wail -> Yelp -> Phaser -> Wail ...
--   rumblerToggle(): switches every tone to its Whelen Cencom rumbler version and back.
-- Rumbler works by swapping the vehicle's Improved Siren Mod preset between the normal and the rumbler set,
-- then restarting whichever tone was playing so it picks up the new sound.
local M = {}

local NORMAL  = "/presets/America/Whelen CenCom Sapphire.json"
local RUMBLER = "/presets/America/Whelen CenCom Sapphire Rumbler.json"
local TONES = {"sSiren", "sRumbler1", "sRumbler2", "sWarning"}

local rumblerOn = false
local restartTone, restartFrames = nil, 0

local function cycle()
  local s = sirenmodVE
  if not s then return end
  local e = electrics.values
  if e.isPolice ~= true and e.isPolice ~= 1 then return end
  if (e.sChaseMode or 0) == 0 then
    s.sirenToggle() -- shows the mod's "enable chase mode" message
    return
  end
  if e.sSiren == 1 then
    s.rumblerToggle(1, nil, 1)
  elseif e.sRumbler1 == 1 then
    s.rumblerToggle(1, nil, 2)
  else
    s.sirenToggle() -- from Phaser (or anything else / off): Wail
  end
end

local function rumblerToggle()
  local e = electrics.values
  if not sirenmodVE or (e.isPolice ~= true and e.isPolice ~= 1) then return end
  local preset = jsonReadFile(rumblerOn and NORMAL or RUMBLER)
  if not preset then return end
  rumblerOn = not rumblerOn
  restartTone = nil
  for _, t in ipairs(TONES) do
    if e[t] == 1 then restartTone = t; e[t] = 0 end
  end
  e.sConfig = preset -- Improved Siren Mod reloads its sounds when this changes
  restartFrames = 3
  sounds.playSoundOnceFollowNode("click", v.data.refNodes[0].ref, 0.45, 1)
  ui_message("Rumbler " .. (rumblerOn and "ON" or "OFF"), 2, 0, 1)
end

local function updateGFX(dt)
  if restartFrames > 0 then
    restartFrames = restartFrames - 1
    if restartFrames == 0 and restartTone then
      local e = electrics.values
      if (e.sChaseMode or 0) == 1 then e[restartTone] = 1 end
      restartTone = nil
    end
  end
end

local function onReset()
  restartTone, restartFrames = nil, 0
end

M.cycle = cycle
M.rumblerToggle = rumblerToggle
M.updateGFX = updateGFX
M.onReset = onReset
return M
