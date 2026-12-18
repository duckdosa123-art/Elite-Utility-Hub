-- Part.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local StarterGui = game:GetService("StarterGui")

local function Notify(title, text, duration)
   local rf = rawget(_G, "Rayfield") or (type(Rayfield) == "table" and Rayfield) or nil
   if rf and type(rf.Notify) == "function" then
      pcall(function()
         rf:Notify({
            Title = title,
            Content = text,
            Duration = duration or 3,
            Image = 4483362458,
         })
      end)
   else
      pcall(function()
         StarterGui:SetCore("SendNotification", {
            Title = title,
            Text = text,
            Duration = duration or 3,
         })
      end)
   end
end
local LP = Players.LocalPlayer
local Tab = _G.PartTab
if not Tab then return warn("Elite-Hub: PartTab not found!") end

-- Clean up previous execution on reload
if type(_G._ElitePartCleanup) == "function" then
   pcall(_G._ElitePartCleanup)
end

local function Log(msg, level)
   if type(_G.EliteLog) == "function" then
      pcall(_G.EliteLog, msg, level)
   end
end

local function GetGuiParent()
   return (gethui and gethui()) or CoreGui
end

local globalConns = {}

-- [ 1. KILL-BRICK IMMUNITY (FULL-BODY SENSOR + CUSTOM SAFE TAGS) ]
local KillBrickLoop = nil
local _killBrickEnabled = false
local DefaultSafeTags = { "checkpoint", "spawn", "stage", "reset", "teleport", "pad", "flag", "win", "end" }
local CustomSafeTags = {}
local origCharTouch = setmetatable({}, { __mode = "k" })

local function RestoreCharTouch()
   for part, wasTouch in pairs(origCharTouch) do
      if part and part.Parent then
         part.CanTouch = wasTouch
      end
   end
   table.clear(origCharTouch)
end

local function SetCharTouch(state)
   local char = LP.Character
   if not char then return end
   for _, p in ipairs(char:GetDescendants()) do
      if p:IsA("BasePart") then
         if origCharTouch[p] == nil then
            origCharTouch[p] = p.CanTouch
         end
         p.CanTouch = state
      end
   end
end

local function IsSafePart(part)
   if part:IsA("SpawnLocation") then return true end
   local lowerName = string.lower(part.Name)
   for _, tag in ipairs(DefaultSafeTags) do
      if string.find(lowerName, tag, 1, true) then return true end
   end
   for _, tag in ipairs(CustomSafeTags) do
      if tag ~= "" and string.find(lowerName, tag, 1, true) then return true end
   end
   return false
end

local function EnableKillBrickImmunity()
   if KillBrickLoop then KillBrickLoop:Disconnect() end
   KillBrickLoop = RunService.Heartbeat:Connect(function()
      if not _killBrickEnabled then return end
      local char = LP.Character
      local root = char and char:FindFirstChild("HumanoidRootPart")
      if not root then return end

      local params = OverlapParams.new()
      params.FilterDescendantsInstances = { char }
      params.FilterType = Enum.RaycastFilterType.Exclude

      -- Full-body sensor covering feet, torso, and head hazards
      local nearby = workspace:GetPartBoundsInBox(root.CFrame, Vector3.new(6, 8, 6), params)
      local safeHits = {}
      for _, part in ipairs(nearby) do
         if IsSafePart(part) then
            table.insert(safeHits, part)
         end
      end

      -- Keep character CanTouch OFF against hazards; firetouchinterest only on verified safe parts
      SetCharTouch(false)
      if #safeHits > 0 and type(firetouchinterest) == "function" then
         for _, safePart in ipairs(safeHits) do
            pcall(function()
               firetouchinterest(root, safePart, 0)
               firetouchinterest(root, safePart, 1)
            end)
         end
      elseif #safeHits > 0 then
         -- Fallback for executors without firetouchinterest: briefly re-enable touch over safe pad
         SetCharTouch(true)
      end
   end)
end

local function DisableKillBrickImmunity()
   if KillBrickLoop then KillBrickLoop:Disconnect() KillBrickLoop = nil end
   RestoreCharTouch()
end

-- [ 2. LOOSE PART CACHE (ZERO PER-FRAME WORKSPACE SCANS) ]
local LoosePartsMap = {} -- [BasePart] = true
local PartOrigProps = {} -- [BasePart] = { CanCollide, CanTouch, CanQuery }
local PartConstraints = {} -- [BasePart] = { att, pos, ori }

local function IsCharacterDescendant(inst)
   local model = inst:FindFirstAncestorOfClass("Model")
   while model do
      if Players:GetPlayerFromCharacter(model) or model:FindFirstChildOfClass("Humanoid") then
         return true
      end
      model = model.Parent and model.Parent:FindFirstAncestorOfClass("Model")
   end
   return false
end

local function TrackLooseCandidate(inst)
   if inst:IsA("BasePart") and not inst:IsA("Terrain") and not inst:IsA("Seat") and not inst:IsA("VehicleSeat") then
      if not inst.Anchored and not IsCharacterDescendant(inst) then
         LoosePartsMap[inst] = true
      else
         LoosePartsMap[inst] = nil
      end
   end
end

for _, d in ipairs(workspace:GetDescendants()) do
   TrackLooseCandidate(d)
end

table.insert(globalConns, workspace.DescendantAdded:Connect(TrackLooseCandidate))
table.insert(globalConns, workspace.DescendantRemoving:Connect(function(inst)
   LoosePartsMap[inst] = nil
   PartOrigProps[inst] = nil
   PartConstraints[inst] = nil
end))

-- [ 3. PART CONTROL STATES & PHYSICS ENGINE ]
_G.ElitePartSpeed = 65
_G.ElitePartRange = 150
_G.EliteOrbitRadius = 20
_G.EliteOrbitHeight = 5
_G.EliteOrbitSpeed = 4
_G.EliteBlastPower = 220
_G.EliteMaxParts = 60
_G.EliteSwarmEnabled = false
_G.EliteOrbitEnabled = false
_G.EliteVortexEnabled = false
_G.EliteMeteorEnabled = false
_G.EliteShapeEnabled = false

_G.EliteCurrentShape = "Halo"
_G.EliteShapeScale = 1
_G.EliteShapeSpin = 2
_G.EliteShapePulse = 0
_G.EliteShapeAlign = true
_G.EliteShapeX = 0
_G.EliteShapeY = 0
_G.EliteShapeZ = 0

local _activeMode = nil -- nil | "Swarm" | "Orbit" | "Vortex" | "Meteor" | "Shapes"
local _expandSimRadius = true
local _onlyOwnedParts = false
local _skipFriends = false
local _skipTeam = false
local _quickHudEnabled = false

local PartRegistry = {}
local NextAvailableSlot = 1
local activeModeConn = nil
local isSyncingToggles = false

local lastSafeSelfCF = nil

local function EnforcePersonalKeepOut(targetPos, part, myHrp)
   if not myHrp then return targetPos end
   local partRad = part.Size.Magnitude * 0.5
   local minSafeDist = partRad + 5.0
   local offset = targetPos - myHrp.Position
   if offset.Magnitude < minSafeDist then
      local dir
      if offset.Magnitude > 0.05 then
         dir = offset.Unit
      else
         local flat = Vector3.new(part.Position.X - myHrp.Position.X, 0, part.Position.Z - myHrp.Position.Z)
         dir = (flat.Magnitude > 0.05) and flat.Unit or Vector3.new(1, 0, 0)
      end
      return myHrp.Position + (dir * minSafeDist)
   end
   return targetPos
end

local function RebuildPartNoCollide(part, att, char)
   for _, ch in ipairs(att:GetChildren()) do
      if ch:IsA("NoCollisionConstraint") then ch:Destroy() end
   end
   if not char then return end
   for _, charPart in ipairs(char:GetDescendants()) do
      if charPart:IsA("BasePart") then
         local nc = Instance.new("NoCollisionConstraint")
         nc.Name = "EliteSelfNoCol"
         nc.Part0 = part
         nc.Part1 = charPart
         nc.Parent = att
      end
   end
end

local function ReleaseSinglePart(part, zeroVel, delayRestoreSec)
   local cData = PartConstraints[part]
   local orig = PartOrigProps[part]
   PartConstraints[part] = nil
   PartOrigProps[part] = nil

   if cData then
      if cData.pos and cData.pos.Parent then cData.pos:Destroy() end
      if cData.ori and cData.ori.Parent then cData.ori:Destroy() end
      if cData.att and cData.att.Parent then cData.att:Destroy() end
   end

   if part and part.Parent and zeroVel then
      pcall(function()
         part.AssemblyLinearVelocity = Vector3.zero
         part.AssemblyAngularVelocity = Vector3.zero
      end)
   end

   local function finalizeRestore()
      if part and part.Parent and orig then
         part.CanCollide = orig.CanCollide
         part.CanTouch = orig.CanTouch
         part.CanQuery = orig.CanQuery
      end
   end

   if delayRestoreSec and delayRestoreSec > 0 then
      if part and part.Parent then
         part.CanCollide = false
         part.CanTouch = false
      end
      task.spawn(function()
         local waited = 0
         local minClear = (part and part.Parent and (part.Size.Magnitude * 0.5 + 10)) or 14
         task.wait(delayRestoreSec)
         waited += delayRestoreSec
         -- Wait until the blasted part has cleared your body before turning collisions back on
         while waited < 2.5 and part and part.Parent do
            local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
            if not hrp or (part.Position - hrp.Position).Magnitude >= minClear then
               break
            end
            task.wait(0.15)
            waited += 0.15
         end
         finalizeRestore()
      end)
   else
      finalizeRestore()
   end
end

local function CleanupAllControlledParts(zeroVel)
   local toRelease = {}
   local seen = {}
   for part in pairs(PartConstraints) do
      if not seen[part] then
         seen[part] = true
         table.insert(toRelease, part)
      end
   end
   for part in pairs(PartOrigProps) do
      if not seen[part] then
         seen[part] = true
         table.insert(toRelease, part)
      end
   end
   for _, part in ipairs(toRelease) do
      ReleaseSinglePart(part, zeroVel, 0)
   end
   table.clear(PartRegistry)
   NextAvailableSlot = 1
   lastSafeSelfCF = nil
end

local function GetControlledParts(myHrp, targetHrp)
   local candidates = {}
   local staleLoose = {}
   local toRelease = {}

   local myPos = myHrp.Position
   local targetPos = targetHrp and targetHrp.Position or myPos
   local maxRange = _G.ElitePartRange

   for part in pairs(LoosePartsMap) do
      if not part or not part.Parent or part.Anchored or IsCharacterDescendant(part) then
         table.insert(staleLoose, part)
         table.insert(toRelease, part)
      else
         local distMe = (part.Position - myPos).Magnitude
         local distTarget = (part.Position - targetPos).Magnitude
         local minDist = math.min(distMe, distTarget)
         if minDist <= maxRange then
            local ownedOk = true
            if _onlyOwnedParts and type(isnetworkowner) == "function" then
               local ok, owned = pcall(isnetworkowner, part)
               ownedOk = (not ok) or owned
            end
            if ownedOk then
               table.insert(candidates, { part = part, dist = distMe })
            else
               table.insert(toRelease, part)
            end
         else
            table.insert(toRelease, part)
         end
      end
   end

   for _, part in ipairs(staleLoose) do
      LoosePartsMap[part] = nil
   end

   local maxParts = _G.EliteMaxParts or 60
   if #candidates > maxParts then
      table.sort(candidates, function(a, b) return a.dist < b.dist end)
      for i = maxParts + 1, #candidates do
         table.insert(toRelease, candidates[i].part)
         candidates[i] = nil
      end
   end

   for _, part in ipairs(toRelease) do
      ReleaseSinglePart(part, false, 0)
   end

   local found = {}
   for i = 1, math.min(#candidates, maxParts) do
      found[i] = candidates[i].part
   end
   return found
end

local function ForceMovePart(part, targetPos, targetRot, speedOverride, enableCollision, myHrp)
   if not part or not part.Parent then return end

   if not PartOrigProps[part] then
      PartOrigProps[part] = {
         CanCollide = part.CanCollide,
         CanTouch = part.CanTouch,
         CanQuery = part.CanQuery,
      }
   end

   myHrp = myHrp or (LP.Character and LP.Character:FindFirstChild("HumanoidRootPart"))
   local safeTargetPos = EnforcePersonalKeepOut(targetPos, part, myHrp)

   local distFromMe = myHrp and (part.Position - myHrp.Position).Magnitude or 999
   local safeRadius = (part.Size.Magnitude * 0.5) + 6
   local collideState = (enableCollision == true) and (distFromMe > safeRadius)

   if part.CanCollide ~= collideState then part.CanCollide = collideState end
   if part.CanTouch then part.CanTouch = false end
   if part.CanQuery then part.CanQuery = false end

   local cData = PartConstraints[part]
   if not cData or not cData.att or not cData.att.Parent then
      local att = Instance.new("Attachment")
      att.Name = "ElitePartAtt"
      att.Parent = part

      local ap = Instance.new("AlignPosition")
      ap.Name = "ElitePartPos"
      ap.Mode = Enum.PositionAlignmentMode.OneAttachment
      ap.Attachment0 = att
      ap.RigidityEnabled = false
      ap.Position = part.Position
      ap.Parent = part

      local ao = Instance.new("AlignOrientation")
      ao.Name = "ElitePartOri"
      ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
      ao.Attachment0 = att
      ao.AlignType = Enum.AlignType.AllAxes
      ao.RigidityEnabled = false
      ao.CFrame = part.CFrame.Rotation
      ao.Parent = part

      cData = { att = att, pos = ap, ori = ao }
      PartConstraints[part] = cData
   end

   local mass = math.max(part.AssemblyMass, 1)
   local fLimit = math.min(mass * 3200, 1e6)
   local spd = speedOverride or _G.ElitePartSpeed

   cData.pos.MaxForce = fLimit
   cData.pos.MaxVelocity = math.min(spd * 2.5, 160)
   cData.pos.Responsiveness = math.clamp(12 + spd * 0.25, 12, 50)
   cData.pos.Position = safeTargetPos

   if targetRot and _G.EliteShapeAlign then
      cData.ori.Enabled = true
      cData.ori.MaxTorque = fLimit
      cData.ori.MaxAngularVelocity = 28
      cData.ori.Responsiveness = 20
      cData.ori.CFrame = targetRot
   else
      cData.ori.Enabled = false
   end
end
-- [ 4. SHAPE MATH GENERATORS ]
local GOLDEN_ANGLE = math.pi * (3 - math.sqrt(5))

local function ComputeShapeTarget(i, virtualCount, totalScale, tCF, masterOffset, partSizeMag, nowTime)
   local shape = _G.EliteCurrentShape
   local spin = _G.EliteShapeSpin
   local pulse = 1 + (math.sin(nowTime * 3) * _G.EliteShapePulse * 0.25)
   local scale = totalScale * pulse
   local spacing = math.clamp(partSizeMag * 0.4, 1.5, 10)
   local idx0 = i - 1 -- 0-based index prevents off-by-one row/wing bugs

   local localPos = Vector3.zero
   local localRot = CFrame.identity

   if shape == "Halo" then
      local angle = (idx0 * (math.pi * 2 / virtualCount)) + (nowTime * spin)
      local tiltCF = CFrame.Angles(math.sin(nowTime * 0.6) * 0.15, 0, math.cos(nowTime * 0.6) * 0.15)
      local auraR = math.sin(i * 1.5) * 0.6
      local auraY = math.cos(i * 1.5) * 0.4
      local r = (4 + spacing * 0.3 + auraR) * scale
      local p = (tiltCF * CFrame.new(math.cos(angle) * r, (5 + auraY) * scale, math.sin(angle) * r)).Position
      localPos = p
      localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(angle), 0, math.cos(angle)))

   elseif shape == "Wings" then
      local side = (idx0 % 2 == 0) and 1 or -1
      local wingIdx = math.floor(idx0 / 2)
      local halfCount = math.max(math.floor(virtualCount / 2), 1)
      local progress = wingIdx / halfCount

      local wristX = 4 * scale
      local wristY = 6 * scale
      local tipX = 12 * scale
      local baseX, baseY
      if progress < 0.4 then
         local p = progress / 0.4
         baseX = side * (1.5 + wristX * p)
         baseY = math.sin(p * math.pi * 0.5) * wristY
      else
         local p = (progress - 0.4) / 0.6
         baseX = side * (1.5 + wristX + (tipX - wristX) * p)
         baseY = wristY - math.sin(p * math.pi * 0.5) * (wristY * 1.5)
      end

      local tier = idx0 % 3
      local flap = math.sin(nowTime * (2 + spin)) * (progress * 4.5) * scale
      local xOff, yOff, zOff = 0, 0, 0
      if tier == 0 then
         yOff, zOff = 1 * scale, 0.5 * scale
      elseif tier == 1 then
         xOff, yOff, zOff = side * -1 * scale, -1.5 * scale, 1 * scale
      else
         xOff, yOff, zOff = side * -0.5 * scale, -4 * scale, 1.5 * scale
      end

      localPos = Vector3.new(baseX + xOff, baseY + yOff + 2 * scale, 1.8 * scale + (side * flap) + zOff)
      localRot = CFrame.Angles(0, side * math.rad(15), side * math.rad(-25))

   elseif shape == "Shield" then
      local sideCount = math.floor(math.sqrt(virtualCount)) -- 10
      local r = idx0 % sideCount
      local c = math.floor(idx0 / sideCount)
      local nx = (r / math.max(sideCount - 1, 1)) - 0.5
      local ny = (c / math.max(sideCount - 1, 1)) - 0.5
      local x = nx * (7 * spacing * scale)
      local y = ny * (9 * spacing * scale)

      if ny < 0.1 then
         local taper = math.clamp((ny + 0.5) / 0.6, 0, 1)
         x = x * math.pow(taper, 0.6)
      end
      if ny > 0.4 then
         y = y + math.cos(nx * math.pi) * (1 * scale)
      end
      local zCurve = math.cos(nx * math.pi) * (1.5 * scale)
      localPos = Vector3.new(x, y + 1 * scale, -5 * scale - zCurve)
      localRot = CFrame.Angles(0, math.rad(nx * 25), 0)

   elseif shape == "Cross" then
      local vLimit = math.floor(virtualCount * 0.7)
      local xD = ((idx0 % 2 == 0) and 1 or -1) * (partSizeMag * 0.15)
      if i <= vLimit then
         local py = (((i / vLimit) * 12) - 4) * scale
         localPos = Vector3.new(xD, py, 3 * scale)
      else
         local barIdx = i - vLimit
         local px = (((barIdx / math.max(virtualCount - vLimit, 1)) * 8) - 4) * scale
         localPos = Vector3.new(px, 5 * scale, 3 * scale)
      end

   elseif shape == "Sphere" then
      local yUnit = 1 - 2 * ((i - 0.5) / virtualCount)
      local radXZ = math.sqrt(math.max(0, 1 - yUnit * yUnit))
      local theta = (i * GOLDEN_ANGLE) + (nowTime * spin)
      local R = 9 * scale
      localPos = Vector3.new(math.cos(theta) * radXZ * R, yUnit * R + 2 * scale, math.sin(theta) * radXZ * R)
      if localPos.Magnitude > 0.01 then
         localRot = CFrame.lookAlong(Vector3.zero, localPos.Unit)
      end

   elseif shape == "Tornado" then
      local hNorm = idx0 / math.max(virtualCount - 1, 1)
      local r = (2.5 + 11.5 * math.pow(hNorm, 1.35)) * scale
      local y = (-2 + hNorm * 24) * scale
      local ang = (hNorm * math.pi * 6) - (nowTime * spin * (1.8 - 0.6 * hNorm))
      localPos = Vector3.new(math.cos(ang) * r, y, math.sin(ang) * r)
      localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(ang), 0.25, math.cos(ang)).Unit)

   elseif shape == "Crown" then
      local ringCount = math.max(1, math.floor(virtualCount * 0.55))
      local r = 4.8 * scale
      local spinOff = nowTime * spin * 0.7
      if i <= ringCount then
         local ang = (i / ringCount) * math.pi * 2 + spinOff
         localPos = Vector3.new(math.cos(ang) * r, 4.8 * scale, math.sin(ang) * r)
         localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(ang), 0, math.cos(ang)))
      else
         local pIdx = i - ringCount
         local pTot = math.max(1, virtualCount - ringCount)
         local ang = (pIdx / pTot) * math.pi * 2
         local peak = 1 - math.abs(2 * (((ang * 5 / (math.pi * 2)) % 1)) - 1)
         local aRot = ang + spinOff
         localPos = Vector3.new(math.cos(aRot) * r, (5.2 + peak * 3.2) * scale, math.sin(aRot) * r)
      end

   elseif shape == "DNA Helix" then
      local mod = idx0 % 5
      local pairIdx = math.floor(idx0 / 5)
      local maxPairs = math.max(1, math.floor((virtualCount - 1) / 5))
      local tNorm = pairIdx / maxPairs
      local y = ((tNorm - 0.5) * 18 + 3) * scale
      local ang = (tNorm * math.pi * 4) + (nowTime * spin)
      local r = 4.8 * scale
      if mod == 0 or mod == 1 then
         local phase = (mod == 0) and 0 or math.pi
         localPos = Vector3.new(math.cos(ang + phase) * r, y, math.sin(ang + phase) * r)
      else
         local frac = (mod - 3) * 0.45
         localPos = Vector3.new(math.cos(ang) * r * frac, y, math.sin(ang) * r * frac)
      end
      localRot = CFrame.Angles(0, -ang, 0)
   end

   local worldCF = tCF * masterOffset * CFrame.new(localPos) * localRot
   return worldCF.Position, worldCF.Rotation
end

-- [ 5. TARGETING SYSTEM (AUTO-REFRESH + FRIEND/TEAM SKIP) ]
_G.EliteTargetEnabled = false
_G.EliteTargetName = ""
local PlayerDropdown = nil
local knownFriends = {}

task.spawn(function()
   pcall(function()
      local pages = Players:GetFriendsAsync(LP.UserId)
      while true do
         for _, item in ipairs(pages:GetCurrentPage()) do
            knownFriends[item.Id] = true
         end
         if pages.IsFinished then break end
         pages:AdvanceToNextPageAsync()
      end
   end)
end)

local function IsTargetablePlayer(plr)
   if not plr or plr == LP then return false end
   if _skipFriends and knownFriends[plr.UserId] then return false end
   if _skipTeam and LP.Team ~= nil and plr.Team == LP.Team then return false end
   return true
end

local isSyncingVictim = false

local function RefreshPlayers(silent, leavingPlr)
   local pList = {}
   local selectedLabel = nil

   for _, v in ipairs(Players:GetPlayers()) do
      if v ~= leavingPlr and IsTargetablePlayer(v) then
         local entry = string.format("%s (@%s)", v.DisplayName, v.Name)
         table.insert(pList, entry)
         if v.Name == _G.EliteTargetName then
            selectedLabel = entry
         end
      end
   end

   if #pList == 0 then
      table.insert(pList, "No valid targets")
   end

   if PlayerDropdown and PlayerDropdown.Refresh then
      isSyncingVictim = true
      pcall(function() PlayerDropdown:Refresh(pList, true) end)
      if selectedLabel and PlayerDropdown.Set then
         local okSet = pcall(function() PlayerDropdown:Set({ selectedLabel }) end)
         if not okSet then
            pcall(function() PlayerDropdown:Set(selectedLabel) end)
         end
      end
      isSyncingVictim = false
   end

   if not silent then
      Log("Player list refreshed (" .. #pList .. " entries)", "info")
   end
end

local function HookPlayerTeamUpdate(plr)
   table.insert(globalConns, plr:GetPropertyChangedSignal("Team"):Connect(function()
      if _skipTeam then
         RefreshPlayers(true)
      end
   end))
end

for _, p in ipairs(Players:GetPlayers()) do
   HookPlayerTeamUpdate(p)
end

table.insert(globalConns, Players.PlayerAdded:Connect(function(p)
   HookPlayerTeamUpdate(p)
   RefreshPlayers(true)
end))

table.insert(globalConns, Players.PlayerRemoving:Connect(function(p)

   if p.Name == _G.EliteTargetName then
      _G.EliteTargetName = ""
   end
   task.defer(function() RefreshPlayers(true) end)
end))

_G.GetEliteTarget = function()
   if not _G.EliteTargetEnabled or _G.EliteTargetName == "" then return nil end
   local targetPlayer = Players:FindFirstChild(_G.EliteTargetName)
   if not targetPlayer then
      local lowerTarget = string.lower(_G.EliteTargetName)
      for _, p in ipairs(Players:GetPlayers()) do
         if p ~= LP and (string.lower(p.Name) == lowerTarget or string.lower(p.DisplayName) == lowerTarget) then
            targetPlayer = p
            break
         end
      end
   end

   if targetPlayer and IsTargetablePlayer(targetPlayer) and targetPlayer.Character then
      local char = targetPlayer.Character
      local hrp = char:FindFirstChild("HumanoidRootPart")
         or char.PrimaryPart
         or char:FindFirstChild("UpperTorso")
         or char:FindFirstChild("Torso")
         or char:FindFirstChild("Head")
      local hum = char:FindFirstChildOfClass("Humanoid")
      if hrp and (not hum or hum.Health > 0) then
         return hrp
      end
   end
   return nil
end

-- [ 6. ACTIVE MODE LOOP & BLAST ]
local ModeToggles = {} -- [modeName] = RayfieldToggle
local QuickHudButtons = {}
local QuickHudGui = nil

local function UpdateQuickHudVisuals()
   for modeName, btn in pairs(QuickHudButtons) do
      local active = (_activeMode == modeName)
      btn.BackgroundColor3 = active and Color3.fromRGB(50, 125, 220) or Color3.fromRGB(28, 31, 38)
   end
end

local function StopActiveLoop(zeroVel)
   if activeModeConn then
      activeModeConn:Disconnect()
      activeModeConn = nil
   end
   CleanupAllControlledParts(zeroVel)
end

local function StartModeLoop()
   if activeModeConn then activeModeConn:Disconnect() end

   local orbitAngle = 0
   local lastScanTime = 0
   local lastSimTime = 0
   local cachedParts = {}

   activeModeConn = RunService.Heartbeat:Connect(function(dt)
      if not _activeMode then
         StopActiveLoop(true)
         return
      end

      local nowTime = os.clock()
      if _expandSimRadius and (nowTime - lastSimTime) >= 0.5 and type(sethiddenproperty) == "function" then
         lastSimTime = nowTime
         pcall(sethiddenproperty, LP, "SimulationRadius", math.huge)
      end

      local myChar = LP.Character
      local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
      local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
      if not myHrp then return end

      -- True fling protection only (>320 SPS), never snaps back normal movement
      if myHum and myHum.Health > 0 and not myHum.PlatformStand then
         if myHrp.AssemblyAngularVelocity.Magnitude > 45 then
            myHrp.AssemblyAngularVelocity = Vector3.zero
         end
         if myHrp.AssemblyLinearVelocity.Magnitude < 130 then
            lastSafeSelfCF = myHrp.CFrame
         elseif myHrp.AssemblyLinearVelocity.Magnitude > 320 then
            myHrp.AssemblyLinearVelocity = Vector3.zero
            myHrp.AssemblyAngularVelocity = Vector3.zero
            if lastSafeSelfCF then myHrp.CFrame = lastSafeSelfCF end
         end
      else
         lastSafeSelfCF = nil
      end

      local targetHRP = _G.GetEliteTarget() or myHrp
      if not (targetHRP and targetHRP.Parent) then return end

      -- Refresh part list every 0.15s instead of every Heartbeat frame
      if (nowTime - lastScanTime) >= 0.15 then
         lastScanTime = nowTime
         cachedParts = GetControlledParts(myHrp, targetHRP)
      end

      local parts = {}
      for _, p in ipairs(cachedParts) do
         if p and p.Parent and not p.Anchored then
            table.insert(parts, p)
         end
      end

      local targetingSelf = (targetHRP == myHrp)
      local mode = _activeMode

      if mode == "Swarm" then
         if targetingSelf then
            local count = math.max(#parts, 1)
            for i, part in ipairs(parts) do
               local ang = (nowTime * 2) + ((i - 1) * (math.pi * 2 / count))
               local shellR = (part.Size.Magnitude * 0.5) + 6.5
               local pos = myHrp.Position + Vector3.new(math.cos(ang) * shellR, 1.5, math.sin(ang) * shellR)
               ForceMovePart(part, pos, nil, nil, false, myHrp)
            end
         else
            local targetPos = targetHRP.Position + Vector3.new(0, 2, 0)
            for _, part in ipairs(parts) do
               ForceMovePart(part, targetPos, nil, nil, false, myHrp)
            end
         end

      elseif mode == "Orbit" then
         orbitAngle += dt * _G.EliteOrbitSpeed * 1.2
         local count = math.max(#parts, 1)
         for i, part in ipairs(parts) do
            local pAngle = orbitAngle + ((i - 1) * (math.pi * 2 / count))
            local r = targetingSelf and math.max(_G.EliteOrbitRadius, (part.Size.Magnitude * 0.5) + 6) or _G.EliteOrbitRadius
            local pos = targetHRP.Position + Vector3.new(
               math.cos(pAngle) * r,
               _G.EliteOrbitHeight,
               math.sin(pAngle) * r
            )
            ForceMovePart(part, pos, nil, nil, false, myHrp)
         end

      elseif mode == "Vortex" then
         for _, part in ipairs(parts) do
            if not PartRegistry[part] then
               PartRegistry[part] = NextAvailableSlot
               NextAvailableSlot += 1
            end
            local slot = PartRegistry[part]
            local cycle = (nowTime * 0.45 + (slot * 0.13)) % 1
            local minR = targetingSelf and ((part.Size.Magnitude * 0.5) + 5.5) or 2.5
            local outerR = math.max(_G.EliteOrbitRadius, minR + 4)
            local r = outerR - cycle * (outerR - minR)
            local ang = (nowTime * (_G.EliteOrbitSpeed * 1.5) * (1 + cycle * 1.8)) + slot
            local yOff = (_G.EliteOrbitHeight + (1 - cycle) * 8)
            local pos = targetHRP.Position + Vector3.new(math.cos(ang) * r, yOff, math.sin(ang) * r)
            ForceMovePart(part, pos, nil, _G.ElitePartSpeed * 1.25, false, myHrp)
         end

      elseif mode == "Meteor" then
         for _, part in ipairs(parts) do
            if not PartRegistry[part] then
               PartRegistry[part] = NextAvailableSlot
               NextAvailableSlot += 1
            end
            local slot = PartRegistry[part]
            local cycle = (nowTime * math.max(_G.EliteOrbitSpeed * 0.15, 0.35) + (slot * 0.27)) % 1
            local ringDist = targetingSelf and math.max(10, (part.Size.Magnitude * 0.5) + 7) or 10
            local ox = math.cos(slot * 2.4) * ringDist
            local oz = math.sin(slot * 2.4) * ringDist
            if cycle < 0.62 then
               local liftPos = targetHRP.Position + Vector3.new(ox, 42 + (slot % 5) * 4, oz)
               ForceMovePart(part, liftPos, nil, _G.ElitePartSpeed, false, myHrp)
            else
               local slamX = targetingSelf and ox or (ox * 0.2)
               local slamZ = targetingSelf and oz or (oz * 0.2)
               local slamPos = targetHRP.Position + Vector3.new(slamX, -1.5, slamZ)
               ForceMovePart(part, slamPos, nil, math.max(_G.ElitePartSpeed * 2.2, 160), not targetingSelf, myHrp)
            end
         end

      elseif mode == "Shapes" then
         local tCF = targetHRP.CFrame
         local virtualCount = 100
         local autoScale = 1
         if targetingSelf and myHum then
            autoScale = math.clamp(myHum.HipHeight / 2, 0.5, 5)
         end
         local totalScale = autoScale * _G.EliteShapeScale
         local masterOffset = CFrame.new(_G.EliteShapeX, _G.EliteShapeY, _G.EliteShapeZ)

         local staleReg = {}
         for p in pairs(PartRegistry) do
            if not p or not p.Parent or p.Anchored then
               table.insert(staleReg, p)
            end
         end
         for _, p in ipairs(staleReg) do
            PartRegistry[p] = nil
         end

         for _, part in ipairs(parts) do
            if not PartRegistry[part] then
               PartRegistry[part] = NextAvailableSlot
               NextAvailableSlot = (NextAvailableSlot % virtualCount) + 1
            end
            local idx = PartRegistry[part]
            local pos, rot = ComputeShapeTarget(idx, virtualCount, totalScale, tCF, masterOffset, part.Size.Magnitude, nowTime)
            ForceMovePart(part, pos, rot, nil, false, myHrp)
         end
      end
   end)
end

local function SetActiveMode(newMode)
   if isSyncingToggles then return end
   isSyncingToggles = true

   _activeMode = newMode
   _G.EliteSwarmEnabled = (newMode == "Swarm")
   _G.EliteOrbitEnabled = (newMode == "Orbit")
   _G.EliteVortexEnabled = (newMode == "Vortex")
   _G.EliteMeteorEnabled = (newMode == "Meteor")
   _G.EliteShapeEnabled = (newMode == "Shapes")

   for mName, toggleObj in pairs(ModeToggles) do
      if toggleObj and toggleObj.Set then
         pcall(toggleObj.Set, toggleObj, mName == newMode)
      end
   end
   UpdateQuickHudVisuals()

   if newMode then
      table.clear(PartRegistry)
      NextAvailableSlot = 1
      StartModeLoop()
      Log("Part Mode Active: " .. newMode, "success")
   else
      StopActiveLoop(true)
      Log("Part Control Stopped & Parts Restored", "info")
   end

   isSyncingToggles = false
end

local function BlastControlledParts()
   local launchedParts = {}
   for part in pairs(PartConstraints) do
      if part and part.Parent and not part.Anchored then
         table.insert(launchedParts, part)
      end
   end

   local victimHrp = _G.GetEliteTarget()
   local myHrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")

   if #launchedParts == 0 and myHrp then
      launchedParts = GetControlledParts(myHrp, victimHrp or myHrp)
   end

   if #launchedParts == 0 then
      Log("No controlled parts in range to blast", "warn")
      Notify("Elite Blast", "No controlled parts in range to blast!", 2.5)
      return
   end

   local cam = workspace.CurrentCamera
   local aimDir = (cam and cam.CFrame.LookVector) or (myHrp and myHrp.CFrame.LookVector) or Vector3.new(0, 0, -1)

   if activeModeConn then
      activeModeConn:Disconnect()
      activeModeConn = nil
   end

   for _, part in ipairs(launchedParts) do
      ReleaseSinglePart(part, false, 0.85)
      local dir
      if victimHrp then
         local d = (victimHrp.Position + Vector3.new(0, 1.5, 0)) - part.Position
         dir = (d.Magnitude > 0.1) and d.Unit or aimDir
      else
         dir = aimDir
      end
      part.AssemblyLinearVelocity = dir * _G.EliteBlastPower
   end

   isSyncingToggles = true
   _activeMode = nil
   _G.EliteSwarmEnabled = false
   _G.EliteOrbitEnabled = false
   _G.EliteVortexEnabled = false
   _G.EliteMeteorEnabled = false
   _G.EliteShapeEnabled = false
   for _, toggleObj in pairs(ModeToggles) do
      if toggleObj and toggleObj.Set then
         pcall(toggleObj.Set, toggleObj, false)
      end
   end
   UpdateQuickHudVisuals()
   table.clear(PartRegistry)
   NextAvailableSlot = 1
   isSyncingToggles = false

   local blastMsg = string.format("Blasted %d part%s (%d SPS)!", #launchedParts, #launchedParts == 1 and "" or "s", _G.EliteBlastPower)
   Log(blastMsg, "success")
   Notify("Elite Blast", blastMsg, 3)
end
-- PC Keybind [F] for Blast
table.insert(globalConns, UIS.InputBegan:Connect(function(input, gpe)
   if gpe or UIS:GetFocusedTextBox() then return end
   if input.KeyCode == Enum.KeyCode.F and _activeMode ~= nil then
      BlastControlledParts()
   end
end))

-- [ 7. QUICK-ACTION FLOATING HUD (PC + MOBILE FRIENDLY) ]
local function DestroyQuickHud()
   if QuickHudGui then
      QuickHudGui:Destroy()
      QuickHudGui = nil
   end
   table.clear(QuickHudButtons)
end

local function BuildQuickHud()
   DestroyQuickHud()
   local sg = Instance.new("ScreenGui")
   sg.Name = "ElitePartQuickHUD"
   sg.ResetOnSpawn = false
   sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
   pcall(function() sg.Parent = GetGuiParent() end)
   if not sg.Parent then sg.Parent = LP:WaitForChild("PlayerGui") end
   QuickHudGui = sg

   local bar = Instance.new("Frame")
   bar.Size = UDim2.fromOffset(396, 36)
   bar.Position = UDim2.new(0.5, 0, 0, 52)
   bar.AnchorPoint = Vector2.new(0.5, 0)
   bar.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
   bar.BackgroundTransparency = 0.15
   bar.Parent = sg
   Instance.new("UICorner", bar).CornerRadius = UDim.new(0, 10)
   local st = Instance.new("UIStroke", bar)
   st.Color = Color3.fromRGB(90, 150, 255)
   st.Transparency = 0.4
   st.Thickness = 1

   local layout = Instance.new("UIListLayout", bar)
   layout.FillDirection = Enum.FillDirection.Horizontal
   layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
   layout.VerticalAlignment = Enum.VerticalAlignment.Center
   layout.Padding = UDim.new(0, 4)

   -- Drag Grip (works on PC mouse & Mobile touch)
   local grip = Instance.new("TextLabel")
   grip.Size = UDim2.fromOffset(18, 28)
   grip.BackgroundTransparency = 1
   grip.Text = "⋮"
   grip.TextColor3 = Color3.fromRGB(170, 180, 200)
   grip.Font = Enum.Font.GothamBold
   grip.TextSize = 15
   grip.Active = true
   grip.Parent = bar

   local dragging, dragStart, startPos = false, nil, nil
   grip.InputBegan:Connect(function(input)
      if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
         dragging = true
         dragStart = input.Position
         startPos = bar.Position
      end
   end)
   table.insert(globalConns, UIS.InputChanged:Connect(function(input)
      if dragging and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
         local d = input.Position - dragStart
         bar.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
      end
   end))
   table.insert(globalConns, UIS.InputEnded:Connect(function(input)
      if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
         dragging = false
      end
   end))

   local function makeBtn(label, w, col, onClick)
      local b = Instance.new("TextButton")
      b.Size = UDim2.fromOffset(w, 26)
      b.BackgroundColor3 = col or Color3.fromRGB(28, 31, 38)
      b.Text = label
      b.TextColor3 = Color3.new(1, 1, 1)
      b.Font = Enum.Font.GothamBold
      b.TextSize = 10
      b.Parent = bar
      Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
      b.MouseButton1Click:Connect(onClick)
      return b
   end

   for _, item in ipairs({
      { "SWARM",  "Swarm",  48 },
      { "ORBIT",  "Orbit",  46 },
      { "VORTEX", "Vortex", 50 },
      { "METEOR", "Meteor", 52 },
      { "SHAPE",  "Shapes", 48 },
   }) do
      QuickHudButtons[item[2]] = makeBtn(item[1], item[3], nil, function()
         SetActiveMode((_activeMode == item[2]) and nil or item[2])
      end)
   end

   makeBtn("BLAST", 48, Color3.fromRGB(195, 55, 55), BlastControlledParts)
   makeBtn("STOP",  42, Color3.fromRGB(65, 68, 76), function() SetActiveMode(nil) end)
   UpdateQuickHudVisuals()
end

-- [ 8. UI CONSTRUCTION ]
Tab:CreateSection("KillBrick Manipulate")

Tab:CreateToggle({
   Name = "Elite Kill-Brick Immunity",
   CurrentValue = false,
   Flag = "P_KillBrick",
   Callback = function(Value)
      _killBrickEnabled = Value
      _G.KillBrickEnabled = Value
      if Value then
         EnableKillBrickImmunity()
         Log("Kill-Brick Immunity Active (Full-body + Safe Tags)", "success")
      else
         DisableKillBrickImmunity()
         Log("Kill-Brick Immunity Disabled", "info")
      end
   end,
})

Tab:CreateInput({
   Name = "Custom Safe Tags (comma-separated)",
   PlaceholderText = "e.g. coin, orb, button, portal",
   RemoveTextAfterFocusLost = false,
   Callback = function(Text)
      table.clear(CustomSafeTags)
      for word in string.gmatch(Text or "", "[^,]+") do
         local trimmed = string.lower((word:match("^%s*(.-)%s*$") or ""))
         if trimmed ~= "" then
            table.insert(CustomSafeTags, trimmed)
         end
      end
      Log("Updated " .. #CustomSafeTags .. " custom safe tags", "info")
   end,
})

Tab:CreateSection("Part Manipulate & Chaos")

Tab:CreateToggle({
   Name = "Quick-Action Floating Bar (PC + Mobile)",
   CurrentValue = false,
   Flag = "P_QuickHUD",
   Callback = function(V)
      _quickHudEnabled = V
      if V then BuildQuickHud() else DestroyQuickHud() end
   end,
})

Tab:CreateSlider({
   Name = "Max Controlled Parts (FPS Cap)",
   Range = {10, 200},
   Increment = 5,
   Suffix = "Parts",
   CurrentValue = 60,
   Flag = "P_MaxParts",
   Callback = function(V) _G.EliteMaxParts = V end,
})

ModeToggles.Swarm = Tab:CreateToggle({
   Name = "Elite Prop Swarm",
   CurrentValue = false,
   Flag = "P_Swarm",
   Callback = function(Value)
      if isSyncingToggles then return end
      SetActiveMode(Value and "Swarm" or nil)
   end,
})

ModeToggles.Orbit = Tab:CreateToggle({
   Name = "Elite Part Orbit",
   CurrentValue = false,
   Flag = "P_Orbit",
   Callback = function(Value)
      if isSyncingToggles then return end
      SetActiveMode(Value and "Orbit" or nil)
   end,
})

ModeToggles.Vortex = Tab:CreateToggle({
   Name = "Vortex / Black Hole",
   CurrentValue = false,
   Flag = "P_Vortex",
   Callback = function(Value)
      if isSyncingToggles then return end
      SetActiveMode(Value and "Vortex" or nil)
   end,
})

ModeToggles.Meteor = Tab:CreateToggle({
   Name = "Meteor Rain",
   CurrentValue = false,
   Flag = "P_Meteor",
   Callback = function(Value)
      if isSyncingToggles then return end
      SetActiveMode(Value and "Meteor" or nil)
   end,
})

Tab:CreateButton({
   Name = "Blast Controlled Parts (Key: F)",
   Callback = BlastControlledParts,
})

Tab:CreateSection("Customize Control & Ownership")

Tab:CreateToggle({
   Name = "Expand Network SimulationRadius",
   CurrentValue = true,
   Flag = "P_SimRad",
   Callback = function(V) _expandSimRadius = V end,
})

Tab:CreateToggle({
   Name = "Only Network-Owned Parts (Anti-Lag)",
   CurrentValue = false,
   Flag = "P_OwnedOnly",
   Callback = function(V) _onlyOwnedParts = V end,
})

Tab:CreateSlider({
   Name = "Part Control Range",
   Range = {50, 2000},
   Increment = 50,
   Suffix = "Studs",
   CurrentValue = 150,
   Flag = "P_Range",
   Callback = function(V) _G.ElitePartRange = V end,
})

Tab:CreateSlider({
   Name = "Part Move Force (Speed)",
   Range = {15, 250},
   Increment = 5,
   Suffix = "Power",
   CurrentValue = 65,
   Flag = "P_Speed",
   Callback = function(V) _G.ElitePartSpeed = V end,
})

Tab:CreateSlider({
   Name = "Blast Launch Power",
   Range = {50, 450},
   Increment = 10,
   Suffix = "SPS",
   CurrentValue = 220,
   Flag = "P_BlastPow",
   Callback = function(V) _G.EliteBlastPower = V end,
})

Tab:CreateSlider({
   Name = "Orbit / Vortex Radius",
   Range = {5, 150},
   Increment = 5,
   Suffix = "Studs",
   CurrentValue = 20,
   Flag = "P_OrbRad",
   Callback = function(V) _G.EliteOrbitRadius = V end,
})

Tab:CreateSlider({
   Name = "Orbit / Vortex Height",
   Range = {-20, 100},
   Increment = 1,
   Suffix = "Studs",
   CurrentValue = 5,
   Flag = "P_OrbH",
   Callback = function(V) _G.EliteOrbitHeight = V end,
})

Tab:CreateSlider({
   Name = "Orbit / Vortex Speed",
   Range = {1, 50},
   Increment = 1,
   Suffix = "x",
   CurrentValue = 4,
   Flag = "P_OrbSpd",
   Callback = function(V) _G.EliteOrbitSpeed = V end,
})

Tab:CreateSection("Elite Shapes")

Tab:CreateDropdown({
   Name = "Select Elite Shape",
   Options = { "Halo", "Wings", "Shield", "Cross", "Sphere", "Tornado", "Crown", "DNA Helix" },
   CurrentOption = { "Halo" },
   MultipleOptions = false,
   Flag = "P_ShapePick",
   Callback = function(Option)
      local picked = (type(Option) == "table" and Option[1]) or Option
      _G.EliteCurrentShape = picked
      Log("Shape Set: " .. tostring(picked), "info")
   end,
})

ModeToggles.Shapes = Tab:CreateToggle({
   Name = "Elite Shapes Toggle",
   CurrentValue = false,
   Flag = "P_Shapes",
   Callback = function(Value)
      if isSyncingToggles then return end
      SetActiveMode(Value and "Shapes" or nil)
   end,
})

Tab:CreateToggle({
   Name = "Align Part Rotation to Shape",
   CurrentValue = true,
   Flag = "P_ShapeAlign",
   Callback = function(V) _G.EliteShapeAlign = V end,
})

Tab:CreateSection("Customize Shapes")

local ScaleSlider = Tab:CreateSlider({
   Name = "Shape Scale (Size)",
   Range = {0.1, 5},
   Increment = 0.1,
   Suffix = "x",
   CurrentValue = 1,
   Flag = "P_ShScale",
   Callback = function(V) _G.EliteShapeScale = V end,
})

local SpinSlider = Tab:CreateSlider({
   Name = "Shape Spin Speed",
   Range = {0, 10},
   Increment = 0.5,
   Suffix = "rad/s",
   CurrentValue = 2,
   Flag = "P_ShSpin",
   Callback = function(V) _G.EliteShapeSpin = V end,
})

local PulseSlider = Tab:CreateSlider({
   Name = "Shape Pulse / Breathe",
   Range = {0, 2},
   Increment = 0.1,
   Suffix = "x",
   CurrentValue = 0,
   Flag = "P_ShPulse",
   Callback = function(V) _G.EliteShapePulse = V end,
})

local XSlider = Tab:CreateSlider({
   Name = "Shape Offset X (Left/Right)",
   Range = {-50, 50},
   Increment = 1,
   Suffix = "Studs",
   CurrentValue = 0,
   Flag = "P_ShX",
   Callback = function(V) _G.EliteShapeX = V end,
})

local YSlider = Tab:CreateSlider({
   Name = "Shape Offset Y (Up/Down)",
   Range = {-50, 50},
   Increment = 1,
   Suffix = "Studs",
   CurrentValue = 0,
   Flag = "P_ShY",
   Callback = function(V) _G.EliteShapeY = V end,
})

local ZSlider = Tab:CreateSlider({
   Name = "Shape Offset Z (Forward/Back)",
   Range = {-50, 50},
   Increment = 1,
   Suffix = "Studs",
   CurrentValue = 0,
   Flag = "P_ShZ",
   Callback = function(V) _G.EliteShapeZ = V end,
})

Tab:CreateButton({
   Name = "RESET ALL CUSTOMIZATIONS",
   Callback = function()
      _G.EliteShapeScale = 1
      _G.EliteShapeSpin = 2
      _G.EliteShapePulse = 0
      _G.EliteShapeX = 0
      _G.EliteShapeY = 0
      _G.EliteShapeZ = 0
      ScaleSlider:Set(1)
      SpinSlider:Set(2)
      PulseSlider:Set(0)
      XSlider:Set(0)
      YSlider:Set(0)
      ZSlider:Set(0)
      Log("All Shape Settings Defaulted", "info")
   end,
})

Tab:CreateSection("Elite Assassination")

PlayerDropdown = Tab:CreateDropdown({
   Name = "Select Victim",
   Options = { "Loading..." },
   CurrentOption = {},
   MultipleOptions = false,
   Flag = "VictimDropdown",
   Callback = function(Option)
      if isSyncingVictim then return end
      local chosen = (type(Option) == "table" and Option[1]) or Option
      if type(chosen) ~= "string" then return end
      local username = chosen:match("%(@([%w_]+)%)%s*$") or chosen:match("@([%w_]+)")
      if username then
         _G.EliteTargetName = username
         Log("Victim Set To: " .. username, "success")
      end
   end,
})

Tab:CreateInput({
   Name = "Or Type Victim Name (Optional)",
   PlaceholderText = "Partial username or display name",
   RemoveTextAfterFocusLost = false,
   Callback = function(Text)
      local query = string.lower((Text or ""):match("^%s*(.-)%s*$") or "")
      if query == "" then return end
      for _, p in ipairs(Players:GetPlayers()) do
         if IsTargetablePlayer(p) and (string.find(string.lower(p.Name), query, 1, true) or string.find(string.lower(p.DisplayName), query, 1, true)) then
            _G.EliteTargetName = p.Name
            local entryLabel = string.format("%s (@%s)", p.DisplayName, p.Name)

            if PlayerDropdown and PlayerDropdown.Set then
               isSyncingVictim = true
               local okSet = pcall(function() PlayerDropdown:Set({ entryLabel }) end)
               if not okSet then
                  pcall(function() PlayerDropdown:Set(entryLabel) end)
               end
               isSyncingVictim = false
            end

            Log("Matched Victim: " .. entryLabel, "success")
            return
         end
      end
      Log("No player matched: " .. Text, "warn")
   end,
})
Tab:CreateButton({
   Name = "Refresh Player List",
   Callback = function()
      RefreshPlayers(false)
   end,
})
Tab:CreateToggle({
   Name = "Skip Friends",
   CurrentValue = false,
   Flag = "P_SkipFriends",
   Callback = function(V)
      _skipFriends = V
      RefreshPlayers(true)
   end,
})

Tab:CreateToggle({
   Name = "Skip Same Team",
   CurrentValue = false,
   Flag = "P_SkipTeam",
   Callback = function(V)
      _skipTeam = V
      RefreshPlayers(true)
   end,
})

Tab:CreateToggle({
   Name = "Target: ENABLED",
   CurrentValue = false,
   Flag = "P_TargetOn",
   Callback = function(Value)
      _G.EliteTargetEnabled = Value
      if Value then
         if _G.EliteTargetName == "" then
            Log("Please select a victim from the list!", "error")
         else
            Log("Locking on: " .. _G.EliteTargetName, "success")
         end
      else
         Log("Targeting Disabled", "info")
      end
   end,
})

task.delay(0.8, function()
   RefreshPlayers(true)
end)

-- [ 9. CLEANUP ON RELOAD ]
_G._ElitePartCleanup = function()
   _killBrickEnabled = false
   _G.KillBrickEnabled = false
   _quickHudEnabled = false

   DisableKillBrickImmunity()
   SetActiveMode(nil)
   DestroyQuickHud()

   for _, conn in ipairs(globalConns) do
      if conn then conn:Disconnect() end
   end
   table.clear(globalConns)
end
