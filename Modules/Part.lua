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
local hasSetHidden = type(sethiddenproperty) == "function"
local hasGetHidden = type(gethiddenproperty) == "function"
local hasIsNetOwner = type(isnetworkowner) == "function"
local hasFireTouch = type(firetouchinterest) == "function"

-- Capture original SimulationRadius once before the script ever modifies it
local defaultSimRadius = 100
if hasGetHidden then
	local ok, val = pcall(gethiddenproperty, LP, "SimulationRadius")
	if ok and type(val) == "number" and val > 0 and val < 10000 then
		defaultSimRadius = val
	end
end

local function RestoreSimRadius()
	if hasSetHidden then
		pcall(sethiddenproperty, LP, "SimulationRadius", defaultSimRadius)
	end
end

-- [ 1. KILL-BRICK IMMUNITY (ZERO-ALLOCATION CACHED CHARACTER PARTS) ]
local KillBrickLoop = nil
local _killBrickEnabled = false
local DefaultSafeTags = { "checkpoint", "spawn", "stage", "reset", "teleport", "pad", "flag", "win", "end" }
local CustomSafeTags = {}
local origCharTouch = setmetatable({}, { __mode = "k" })

local cachedChar = nil
local cachedCharParts = {}
local charPartConns = {}
local kbOverlapParams = OverlapParams.new()
kbOverlapParams.FilterType = Enum.RaycastFilterType.Exclude
local kbBoxSize = Vector3.new(6, 8, 6)

local function ClearCharCache()
	for _, c in ipairs(charPartConns) do
		c:Disconnect()
	end
	table.clear(charPartConns)
	table.clear(cachedCharParts)
	cachedChar = nil
end

local function BindCharParts(char)
	ClearCharCache()
	cachedChar = char
	if not char then
		kbOverlapParams.FilterDescendantsInstances = {}
		return
	end
	kbOverlapParams.FilterDescendantsInstances = { char }

	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(cachedCharParts, d)
		end
	end

	table.insert(charPartConns, char.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") then
			table.insert(cachedCharParts, d)
			if _killBrickEnabled then
				if origCharTouch[d] == nil then
					origCharTouch[d] = d.CanTouch
				end
				if d.CanTouch then d.CanTouch = false end
			end
		end
	end))

	table.insert(charPartConns, char.DescendantRemoving:Connect(function(d)
		if d:IsA("BasePart") then
			local idx = table.find(cachedCharParts, d)
			if idx then table.remove(cachedCharParts, idx) end
		end
	end))
end

local function RestoreCharTouch()
	for part, wasTouch in pairs(origCharTouch) do
		if part and part.Parent and part.CanTouch ~= wasTouch then
			part.CanTouch = wasTouch
		end
	end
	table.clear(origCharTouch)
end

local function SetCharTouch(state)
	for i = 1, #cachedCharParts do
		local p = cachedCharParts[i]
		if p and p.Parent then
			if origCharTouch[p] == nil then
				origCharTouch[p] = p.CanTouch
			end
			if p.CanTouch ~= state then
				p.CanTouch = state
			end
		end
	end
end

local function IsSafePart(part)
	if part:IsA("SpawnLocation") then return true end
	local lowerName = string.lower(part.Name)
	for i = 1, #DefaultSafeTags do
		if string.find(lowerName, DefaultSafeTags[i], 1, true) then return true end
	end
	for i = 1, #CustomSafeTags do
		local tag = CustomSafeTags[i]
		if tag ~= "" and string.find(lowerName, tag, 1, true) then return true end
	end
	return false
end

local function EnableKillBrickImmunity()
	if KillBrickLoop then KillBrickLoop:Disconnect() end
	if LP.Character and LP.Character ~= cachedChar then
		BindCharParts(LP.Character)
	end

	KillBrickLoop = RunService.Heartbeat:Connect(function()
		if not _killBrickEnabled then return end
		local char = LP.Character
		if not char then return end
		if char ~= cachedChar then
			BindCharParts(char)
		end

		local root = char:FindFirstChild("HumanoidRootPart")
		if not root then return end

		local nearby = workspace:GetPartBoundsInBox(root.CFrame, kbBoxSize, kbOverlapParams)
		local hasSafe = false

		SetCharTouch(false)
		for i = 1, #nearby do
			local part = nearby[i]
			if IsSafePart(part) then
				hasSafe = true
				if hasFireTouch then
					pcall(firetouchinterest, root, part, 0)
					pcall(firetouchinterest, root, part, 1)
				else
					break
				end
			end
		end

		if hasSafe and not hasFireTouch then
			SetCharTouch(true)
		end
	end)
end

local function DisableKillBrickImmunity()
	if KillBrickLoop then
		KillBrickLoop:Disconnect()
		KillBrickLoop = nil
	end
	RestoreCharTouch()
	ClearCharCache()
end

-- [ 2. ON-DEMAND LOOSE PART CACHE (ZERO BACKGROUND OVERHEAD WHEN DISABLED) ]
local LoosePartsMap = {} -- [BasePart] = true
local PartOrigProps = {} -- [BasePart] = { CanCollide, CanTouch, CanQuery }
local PartConstraints = {} -- [BasePart] = { att, pos, ori, lastSpeed, lastAlign, lastMass, ... }
local PartRegistry = {} -- [BasePart] = slot
local PendingRestore = {} -- [BasePart] = { orig, restoreAt, maxWaitAt, minClearSq }
local RestoreConn = nil
local trackingConns = {}
local isTrackingParts = false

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

local function IsControllablePart(inst)
	if not inst:IsA("BasePart") then return false end
	if inst:IsA("Terrain") or inst:IsA("Seat") or inst:IsA("VehicleSeat") then return false end
	if inst.Anchored or IsCharacterDescendant(inst) then return false end
	local okG, grounded = pcall(inst.IsGrounded, inst)
	if okG and grounded then return false end
	return true
end

local function TrackLooseCandidate(inst)
	if IsControllablePart(inst) then
		LoosePartsMap[inst] = true
	else
		LoosePartsMap[inst] = nil
	end
end

local function StartPartTracking()
	if isTrackingParts then return end
	isTrackingParts = true
	table.clear(LoosePartsMap)

	for _, d in ipairs(workspace:GetDescendants()) do
		if IsControllablePart(d) then
			LoosePartsMap[d] = true
		end
	end

	table.insert(trackingConns, workspace.DescendantAdded:Connect(TrackLooseCandidate))
	table.insert(trackingConns, workspace.DescendantRemoving:Connect(function(inst)
		if LoosePartsMap[inst] then LoosePartsMap[inst] = nil end
		if PartOrigProps[inst] then PartOrigProps[inst] = nil end
		if PartConstraints[inst] then PartConstraints[inst] = nil end
		if PartRegistry[inst] then PartRegistry[inst] = nil end
		if PendingRestore[inst] then PendingRestore[inst] = nil end
	end))
end

local function StopPartTracking()
	if not isTrackingParts then return end
	isTrackingParts = false
	for _, c in ipairs(trackingConns) do
		c:Disconnect()
	end
	table.clear(trackingConns)
	table.clear(LoosePartsMap)
end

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

local NextAvailableSlot = 1
local activeModeConn = nil
local isSyncingToggles = false
local syncGeneration = 0
local lastSafeSelfCF = nil

local function StopRestoreLoopIfEmpty()
	if RestoreConn and next(PendingRestore) == nil then
		RestoreConn:Disconnect()
		RestoreConn = nil
	end
end

local function EnsureRestoreLoop()
	if RestoreConn then return end
	RestoreConn = RunService.Heartbeat:Connect(function()
		local now = os.clock()
		local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
		local hrpPos = hrp and hrp.Position or nil

		for part, info in pairs(PendingRestore) do
			if not part or not part.Parent then
				PendingRestore[part] = nil
			elseif now >= info.restoreAt then
				local clear = true
				if hrpPos and now < info.maxWaitAt then
					local rel = part.Position - hrpPos
					local distSq = rel.X * rel.X + rel.Y * rel.Y + rel.Z * rel.Z
					local inFrontEnough = (not info.launchDir) or (rel:Dot(info.launchDir) > info.frontClear)
					local nearTarget = info.targetHrp and info.targetHrp.Parent
						and distSq > 25
						and ((part.Position - info.targetHrp.Position).Magnitude < 12)

					if not nearTarget and (distSq < info.minClearSq or not inFrontEnough) then
						clear = false
					end
				end

				if clear then
					local orig = info.orig
					PendingRestore[part] = nil
					if orig then
						if part.CanCollide ~= orig.CanCollide then part.CanCollide = orig.CanCollide end
						if part.CanTouch ~= orig.CanTouch then part.CanTouch = orig.CanTouch end
						if part.CanQuery ~= orig.CanQuery then part.CanQuery = orig.CanQuery end
					end
				end
			end
		end

		StopRestoreLoopIfEmpty()
	end)
end

local function EnforcePersonalKeepOut(targetPos, partSizeMag, myHrpPos, partPos)
	if not myHrpPos then return targetPos end
	local minSafeDist = (partSizeMag * 0.5) + 5.0
	local offset = targetPos - myHrpPos
	local mag = offset.Magnitude
	if mag < minSafeDist then
		local dir
		if mag > 0.05 then
			dir = offset / mag
		else
			local dx = partPos.X - myHrpPos.X
			local dz = partPos.Z - myHrpPos.Z
			local flatMag = math.sqrt(dx * dx + dz * dz)
			dir = (flatMag > 0.05) and Vector3.new(dx / flatMag, 0, dz / flatMag) or Vector3.new(1, 0, 0)
		end
		return myHrpPos + (dir * minSafeDist)
	end
	return targetPos
end

local function ReleaseSinglePart(part, zeroVel, delayRestoreSec, launchDir, victimHrp)
	local cData = PartConstraints[part]
	local orig = PartOrigProps[part]
	PartConstraints[part] = nil
	PartOrigProps[part] = nil
	PartRegistry[part] = nil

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

	if not (part and part.Parent and orig) then return end

	if delayRestoreSec and delayRestoreSec > 0 and orig.CanCollide then
		if part.CanCollide then part.CanCollide = false end
		if part.CanTouch then part.CanTouch = false end
		local halfSize = part.Size.Magnitude * 0.5
		local minClear = launchDir and math.min(halfSize + 5, 14) or (halfSize + 10)
		local now = os.clock()
		PendingRestore[part] = {
			orig = orig,
			restoreAt = now + delayRestoreSec,
			maxWaitAt = now + (launchDir and 1.5 or math.max(delayRestoreSec + 2.5, 4.5)),
			minClearSq = minClear * minClear,
			launchDir = launchDir,
			frontClear = math.min(halfSize + 3.5, 12),
			targetHrp = victimHrp,
		}
		EnsureRestoreLoop()
	else
		PendingRestore[part] = nil
		if part.CanCollide ~= orig.CanCollide then part.CanCollide = orig.CanCollide end
		if part.CanTouch ~= orig.CanTouch then part.CanTouch = orig.CanTouch end
		if part.CanQuery ~= orig.CanQuery then part.CanQuery = orig.CanQuery end
	end
end

local function CleanupAllControlledParts(zeroVel, staggerCollisionDelay)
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

	local count = #toRelease
	for i = 1, count do
		local delaySec = staggerCollisionDelay or 0
		if delaySec > 0 then
			-- Spread contact re-enable slightly so overlapping parts settle cleanly without explosion
			delaySec = delaySec + ((i % 8) * 0.04)
		end
		ReleaseSinglePart(toRelease[i], zeroVel, delaySec)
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
	local mx, my, mz = myPos.X, myPos.Y, myPos.Z
	local sameTarget = (not targetHrp) or (targetHrp == myHrp)
	local targetPos = sameTarget and myPos or targetHrp.Position
	local tx, ty, tz = targetPos.X, targetPos.Y, targetPos.Z

	local maxRange = _G.ElitePartRange
	local maxRangeSq = maxRange * maxRange

	for part in pairs(LoosePartsMap) do
		if not part or not part.Parent or part.Anchored or IsCharacterDescendant(part) then
			table.insert(staleLoose, part)
			if PartConstraints[part] or PartOrigProps[part] then
				table.insert(toRelease, part)
			end
		else
			local pPos = part.Position
			local dx1, dy1, dz1 = pPos.X - mx, pPos.Y - my, pPos.Z - mz
			local distMeSq = dx1 * dx1 + dy1 * dy1 + dz1 * dz1
			local minDistSq = distMeSq
			if not sameTarget then
				local dx2, dy2, dz2 = pPos.X - tx, pPos.Y - ty, pPos.Z - tz
				local distTargetSq = dx2 * dx2 + dy2 * dy2 + dz2 * dz2
				if distTargetSq < minDistSq then minDistSq = distTargetSq end
			end

			if minDistSq <= maxRangeSq then
				local ownedOk = true
				if _onlyOwnedParts and hasIsNetOwner then
					local ok, owned = pcall(isnetworkowner, part)
					ownedOk = (not ok) or owned
				end
				if ownedOk then
					table.insert(candidates, { part = part, distSq = distMeSq })
				elseif PartConstraints[part] or PartOrigProps[part] then
					table.insert(toRelease, part)
				end
			elseif PartConstraints[part] or PartOrigProps[part] then
				table.insert(toRelease, part)
			end
		end
	end

	for i = 1, #staleLoose do
		LoosePartsMap[staleLoose[i]] = nil
	end

	local maxParts = _G.EliteMaxParts or 60
	if #candidates > maxParts then
		table.sort(candidates, function(a, b) return a.distSq < b.distSq end)
		for i = maxParts + 1, #candidates do
			local extra = candidates[i].part
			if PartConstraints[extra] or PartOrigProps[extra] then
				table.insert(toRelease, extra)
			end
			candidates[i] = nil
		end
	end

	for i = 1, #toRelease do
		ReleaseSinglePart(toRelease[i], false, 0)
	end

	local found = table.create(math.min(#candidates, maxParts))
	for i = 1, math.min(#candidates, maxParts) do
		found[i] = candidates[i].part
	end
	return found
end

local function ForceMovePart(part, targetPos, targetRot, speedOverride, enableCollision, myHrpPos)
	if not part or not part.Parent then return end

	-- Cancel any delayed collision restore if this part is re-acquired
	local pending = PendingRestore[part]
	if pending then
		if not PartOrigProps[part] then
			PartOrigProps[part] = pending.orig
		end
		PendingRestore[part] = nil
	elseif not PartOrigProps[part] then
		PartOrigProps[part] = {
			CanCollide = part.CanCollide,
			CanTouch = part.CanTouch,
			CanQuery = part.CanQuery,
		}
	end

	local partPos = part.Position
	local sizeMag = part.Size.Magnitude
	local safeTargetPos = EnforcePersonalKeepOut(targetPos, sizeMag, myHrpPos, partPos)

	local collideState = false
	if enableCollision == true and myHrpPos then
		local dx = partPos.X - myHrpPos.X
		local dy = partPos.Y - myHrpPos.Y
		local dz = partPos.Z - myHrpPos.Z
		local safeRadius = (sizeMag * 0.5) + 6
		collideState = (dx * dx + dy * dy + dz * dz) > (safeRadius * safeRadius)
	end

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
		ap.Position = partPos
		ap.Parent = part

		cData = {
			att = att,
			pos = ap,
			ori = nil,
			lastSpeed = -1,
			lastMass = -1,
			lastAlign = nil,
			lastCol = nil,
			initFlags = false,
		}
		PartConstraints[part] = cData
	end

	-- Write Touch/Query/Collide only when needed (cuts C++ bridge overhead)
	if not cData.initFlags then
		cData.initFlags = true
		if part.CanTouch then part.CanTouch = false end
		if part.CanQuery then part.CanQuery = false end
	end
	if cData.lastCol ~= collideState then
		cData.lastCol = collideState
		if part.CanCollide ~= collideState then
			part.CanCollide = collideState
		end
	end

	local spd = speedOverride or _G.ElitePartSpeed
	local mass = math.max(part.AssemblyMass, 1)
	if cData.lastSpeed ~= spd or math.abs(cData.lastMass - mass) > 0.5 then
		cData.lastSpeed = spd
		cData.lastMass = mass
		local fLimit = math.min(mass * 3200, 1e6)
		cData.pos.MaxForce = fLimit
		cData.pos.MaxVelocity = math.min(spd * 2.5, 160)
		cData.pos.Responsiveness = math.clamp(12 + spd * 0.25, 12, 50)
		if cData.ori then
			cData.ori.MaxTorque = fLimit
		end
	end

	cData.pos.Position = safeTargetPos

	local wantAlign = (targetRot ~= nil) and _G.EliteShapeAlign
	if wantAlign then
		if not cData.ori or not cData.ori.Parent then
			local ao = Instance.new("AlignOrientation")
			ao.Name = "ElitePartOri"
			ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
			ao.Attachment0 = cData.att
			ao.AlignType = Enum.AlignType.AllAxes
			ao.RigidityEnabled = false
			ao.MaxTorque = math.min(mass * 3200, 1e6)
			ao.MaxAngularVelocity = 28
			ao.Responsiveness = 20
			ao.CFrame = part.CFrame.Rotation
			ao.Parent = part
			cData.ori = ao
			cData.lastAlign = true
		elseif not cData.lastAlign then
			cData.lastAlign = true
			cData.ori.Enabled = true
		end
		cData.ori.CFrame = targetRot
	elseif cData.ori and cData.lastAlign ~= false then
		cData.lastAlign = false
		cData.ori.Enabled = false
	end
end

-- [ 4. SHAPE MATH GENERATORS ]
local GOLDEN_ANGLE = math.pi * (3 - math.sqrt(5))

local function ComputeShapeTarget(i, virtualCount, scale, tCF, masterCF, partSizeMag, nowTime, spin, needRot, haloTiltCF)
	local shape = _G.EliteCurrentShape
	local spacing = math.clamp(partSizeMag * 0.4, 1.5, 10)
	local idx0 = i - 1

	local localPos = Vector3.zero
	local localRot = nil

	if shape == "Halo" then
		local angle = (idx0 * (math.pi * 2 / virtualCount)) + (nowTime * spin)
		local auraR = math.sin(i * 1.5) * 0.6
		local auraY = math.cos(i * 1.5) * 0.4
		local r = (4 + spacing * 0.3 + auraR) * scale
		local p = (haloTiltCF * Vector3.new(math.cos(angle) * r, (5 + auraY) * scale, math.sin(angle) * r))
		localPos = p
		if needRot then
			localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(angle), 0, math.cos(angle)))
		end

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
		if needRot then
			localRot = CFrame.Angles(0, side * math.rad(15), side * math.rad(-25))
		end

	elseif shape == "Shield" then
		local sideCount = math.floor(math.sqrt(virtualCount))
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
		if needRot then
			localRot = CFrame.Angles(0, math.rad(nx * 25), 0)
		end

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
		if needRot and localPos.Magnitude > 0.01 then
			localRot = CFrame.lookAlong(Vector3.zero, localPos.Unit)
		end

	elseif shape == "Tornado" then
		local hNorm = idx0 / math.max(virtualCount - 1, 1)
		local r = (2.5 + 11.5 * math.pow(hNorm, 1.35)) * scale
		local y = (-2 + hNorm * 24) * scale
		local ang = (hNorm * math.pi * 6) - (nowTime * spin * (1.8 - 0.6 * hNorm))
		localPos = Vector3.new(math.cos(ang) * r, y, math.sin(ang) * r)
		if needRot then
			localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(ang), 0.25, math.cos(ang)).Unit)
		end

	elseif shape == "Crown" then
		local ringCount = math.max(1, math.floor(virtualCount * 0.55))
		local r = 4.8 * scale
		local spinOff = nowTime * spin * 0.7
		if i <= ringCount then
			local ang = (i / ringCount) * math.pi * 2 + spinOff
			localPos = Vector3.new(math.cos(ang) * r, 4.8 * scale, math.sin(ang) * r)
			if needRot then
				localRot = CFrame.lookAlong(Vector3.zero, Vector3.new(-math.sin(ang), 0, math.cos(ang)))
			end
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
		if needRot then
			localRot = CFrame.Angles(0, -ang, 0)
		end
	end

	local baseCF = tCF * masterCF
	if needRot then
		local worldCF = baseCF * CFrame.new(localPos) * (localRot or CFrame.identity)
		return worldCF.Position, worldCF.Rotation
	end
	return baseCF:PointToWorldSpace(localPos), nil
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
local ModeToggles = {}
local QuickHudButtons = {}
local QuickHudGui = nil
local hudConns = {}

local function UpdateQuickHudVisuals()
	for modeName, btn in pairs(QuickHudButtons) do
		local active = (_activeMode == modeName)
		btn.BackgroundColor3 = active and Color3.fromRGB(50, 125, 220) or Color3.fromRGB(28, 31, 38)
	end
end

local function StopActiveLoop(zeroVel, skipDelayRestore)
	if activeModeConn then
		activeModeConn:Disconnect()
		activeModeConn = nil
	end
	-- Staggered 0.25s collision restoration prevents 60 overlapping parts from detonating on release
	CleanupAllControlledParts(zeroVel, skipDelayRestore and 0 or 0.25)
	StopPartTracking()
	RestoreSimRadius()
end

local function StartModeLoop()
	if activeModeConn then activeModeConn:Disconnect() end
	StartPartTracking()

	local orbitAngle = 0
	local lastScanTime = -1
	local lastSimTime = -1
	local cachedParts = {}
	local wasDead = false

	-- PreSimulation runs immediately before Roblox's physics solver step
	activeModeConn = RunService.PreSimulation:Connect(function(dt)
		if not _activeMode then
			StopActiveLoop(true)
			return
		end

		local nowTime = os.clock()
		local myChar = LP.Character
		local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
		local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")

		-- Pause & cleanly release controlled parts while dead/respawning
		if not myHrp or not myHum or myHum.Health <= 0 then
			if not wasDead then
				wasDead = true
				CleanupAllControlledParts(true, 0.25)
				table.clear(cachedParts)
				lastScanTime = -1
			end
			return
		elseif wasDead then
			wasDead = false
			lastScanTime = -1
		end

		-- Bounded SimulationRadius (avoids claiming distant map debris across 50,000 studs)
		if _expandSimRadius and hasSetHidden and (nowTime - lastSimTime) >= 0.5 then
			lastSimTime = nowTime
			local targetRadius = math.clamp(_G.ElitePartRange + 80, 150, 2000)
			pcall(sethiddenproperty, LP, "SimulationRadius", targetRadius)
		end

		-- Fling protection (>320 SPS)
		if not myHum.PlatformStand then
			if myHrp.AssemblyAngularVelocity.Magnitude > 45 then
				myHrp.AssemblyAngularVelocity = Vector3.zero
			end
			local linMag = myHrp.AssemblyLinearVelocity.Magnitude
			if linMag < 130 then
				lastSafeSelfCF = myHrp.CFrame
			elseif linMag > 320 then
				myHrp.AssemblyLinearVelocity = Vector3.zero
				myHrp.AssemblyAngularVelocity = Vector3.zero
				if lastSafeSelfCF then myHrp.CFrame = lastSafeSelfCF end
			end
		else
			lastSafeSelfCF = nil
		end

		local targetHRP = _G.GetEliteTarget() or myHrp
		if not (targetHRP and targetHRP.Parent) then return end

		if (nowTime - lastScanTime) >= 0.15 then
			lastScanTime = nowTime
			cachedParts = GetControlledParts(myHrp, targetHRP)
		end

		local myHrpPos = myHrp.Position
		local targetPos = targetHRP.Position
		local targetingSelf = (targetHRP == myHrp)
		local mode = _activeMode

		if mode == "Swarm" then
			local activeCount = 0
			for i = 1, #cachedParts do
				local p = cachedParts[i]
				if p and p.Parent and not p.Anchored then activeCount += 1 end
			end
			activeCount = math.max(activeCount, 1)

			if targetingSelf then
				local idx = 0
				local stepAng = (math.pi * 2) / activeCount
				local baseAng = nowTime * 2
				for i = 1, #cachedParts do
					local part = cachedParts[i]
					if part and part.Parent and not part.Anchored then
						idx += 1
						local ang = baseAng + ((idx - 1) * stepAng)
						local shellR = (part.Size.Magnitude * 0.5) + 6.5
						local pos = myHrpPos + Vector3.new(math.cos(ang) * shellR, 1.5, math.sin(ang) * shellR)
						ForceMovePart(part, pos, nil, nil, false, myHrpPos)
					end
				end
			else
				local aimPos = targetPos + Vector3.new(0, 2, 0)
				for i = 1, #cachedParts do
					local part = cachedParts[i]
					if part and part.Parent and not part.Anchored then
						ForceMovePart(part, aimPos, nil, nil, false, myHrpPos)
					end
				end
			end

		elseif mode == "Orbit" then
			orbitAngle += dt * _G.EliteOrbitSpeed * 1.2
			local activeCount = 0
			for i = 1, #cachedParts do
				local p = cachedParts[i]
				if p and p.Parent and not p.Anchored then activeCount += 1 end
			end
			activeCount = math.max(activeCount, 1)
			local stepAng = (math.pi * 2) / activeCount
			local orbRad = _G.EliteOrbitRadius
			local orbH = _G.EliteOrbitHeight

			local idx = 0
			for i = 1, #cachedParts do
				local part = cachedParts[i]
				if part and part.Parent and not part.Anchored then
					idx += 1
					local pAngle = orbitAngle + ((idx - 1) * stepAng)
					local r = targetingSelf and math.max(orbRad, (part.Size.Magnitude * 0.5) + 6) or orbRad
					local pos = targetPos + Vector3.new(math.cos(pAngle) * r, orbH, math.sin(pAngle) * r)
					ForceMovePart(part, pos, nil, nil, false, myHrpPos)
				end
			end

		elseif mode == "Vortex" then
			local orbRad = _G.EliteOrbitRadius
			local orbH = _G.EliteOrbitHeight
			local orbSpd = _G.EliteOrbitSpeed * 1.5
			local moveSpd = _G.ElitePartSpeed * 1.25

			for i = 1, #cachedParts do
				local part = cachedParts[i]
				if part and part.Parent and not part.Anchored then
					local slot = PartRegistry[part]
					if not slot then
						slot = NextAvailableSlot
						PartRegistry[part] = slot
						NextAvailableSlot += 1
					end
					local cycle = (nowTime * 0.45 + (slot * 0.13)) % 1
					local minR = targetingSelf and ((part.Size.Magnitude * 0.5) + 5.5) or 2.5
					local outerR = math.max(orbRad, minR + 4)
					local r = outerR - cycle * (outerR - minR)
					local ang = (nowTime * orbSpd * (1 + cycle * 1.8)) + slot
					local yOff = orbH + (1 - cycle) * 8
					local pos = targetPos + Vector3.new(math.cos(ang) * r, yOff, math.sin(ang) * r)
					ForceMovePart(part, pos, nil, moveSpd, false, myHrpPos)
				end
			end

		elseif mode == "Meteor" then
			local cycRate = math.max(_G.EliteOrbitSpeed * 0.15, 0.35)
			local liftSpd = _G.ElitePartSpeed
			local slamSpd = math.max(liftSpd * 2.2, 160)

			for i = 1, #cachedParts do
				local part = cachedParts[i]
				if part and part.Parent and not part.Anchored then
					local slot = PartRegistry[part]
					if not slot then
						slot = NextAvailableSlot
						PartRegistry[part] = slot
						NextAvailableSlot += 1
					end
					local cycle = (nowTime * cycRate + (slot * 0.27)) % 1
					local ringDist = targetingSelf and math.max(10, (part.Size.Magnitude * 0.5) + 7) or 10
					local ox = math.cos(slot * 2.4) * ringDist
					local oz = math.sin(slot * 2.4) * ringDist
					if cycle < 0.62 then
						local liftPos = targetPos + Vector3.new(ox, 42 + (slot % 5) * 4, oz)
						ForceMovePart(part, liftPos, nil, liftSpd, false, myHrpPos)
					else
						local slamX = targetingSelf and ox or (ox * 0.2)
						local slamZ = targetingSelf and oz or (oz * 0.2)
						local slamPos = targetPos + Vector3.new(slamX, -1.5, slamZ)
						ForceMovePart(part, slamPos, nil, slamSpd, not targetingSelf, myHrpPos)
					end
				end
			end

		elseif mode == "Shapes" then
			local tCF = targetHRP.CFrame
			local virtualCount = 100
			local autoScale = 1
			if targetingSelf then
				autoScale = math.clamp(myHum.HipHeight / 2, 0.5, 5)
			end
			local pulse = 1 + (math.sin(nowTime * 3) * _G.EliteShapePulse * 0.25)
			local totalScale = autoScale * _G.EliteShapeScale * pulse
			local masterCF = CFrame.new(_G.EliteShapeX, _G.EliteShapeY, _G.EliteShapeZ)
			local spin = _G.EliteShapeSpin
			local needRot = _G.EliteShapeAlign
			local haloTiltCF = (_G.EliteCurrentShape == "Halo")
				and CFrame.Angles(math.sin(nowTime * 0.6) * 0.15, 0, math.cos(nowTime * 0.6) * 0.15)
				or nil

			for i = 1, #cachedParts do
				local part = cachedParts[i]
				if part and part.Parent and not part.Anchored then
					local idx = PartRegistry[part]
					if not idx then
						idx = NextAvailableSlot
						PartRegistry[part] = idx
						NextAvailableSlot = (NextAvailableSlot % virtualCount) + 1
					end
					local pos, rot = ComputeShapeTarget(
						idx, virtualCount, totalScale, tCF, masterCF,
						part.Size.Magnitude, nowTime, spin, needRot, haloTiltCF
					)
					ForceMovePart(part, pos, rot, nil, false, myHrpPos)
				end
			end
		end
	end)
end

local function SetActiveMode(newMode)
	if isSyncingToggles then return end
	isSyncingToggles = true
	syncGeneration += 1
	local myGen = syncGeneration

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
		StopActiveLoop(true, false)
		Log("Part Control Stopped & Parts Restored", "info")
	end

	task.defer(function()
		if syncGeneration == myGen then
			isSyncingToggles = false
		end
	end)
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
		StartPartTracking()
		launchedParts = GetControlledParts(myHrp, victimHrp or myHrp)
	end

	if #launchedParts == 0 then
		if not _activeMode then StopPartTracking() end
		Log("No controlled parts in range to blast", "warn")
		Notify("Elite Blast", "No controlled parts in range to blast!", 2.5)
		return
	end

	local cam = workspace.CurrentCamera
	local aimDir = (cam and cam.CFrame.LookVector) or (myHrp and myHrp.CFrame.LookVector) or Vector3.new(0, 0, -1)
	local focalPoint = cam and (cam.CFrame.Position + aimDir * 250) or nil

	if activeModeConn then
		activeModeConn:Disconnect()
		activeModeConn = nil
	end

	local blastPow = _G.EliteBlastPower
	local victimPos = victimHrp and (victimHrp.Position + Vector3.new(0, 1.5, 0)) or nil
	local handledSet = {}

	for i = 1, #launchedParts do
		local part = launchedParts[i]
		handledSet[part] = true
		
		if PendingRestore[part] and not PartOrigProps[part] then
			PartOrigProps[part] = PendingRestore[part].orig
		end
		if not PartOrigProps[part] then
			PartOrigProps[part] = {
				CanCollide = part.CanCollide,
				CanTouch = part.CanTouch,
				CanQuery = part.CanQuery,
			}
		end

		local dir
		if victimPos then
			local d = victimPos - part.Position
			dir = (d.Magnitude > 0.1) and d.Unit or aimDir
		elseif focalPoint then
			local d = focalPoint - part.Position
			dir = (d.Magnitude > 1) and d.Unit or aimDir
		else
			dir = aimDir
		end

		local okConn, connected = pcall(part.GetConnectedParts, part, true)
		if okConn and type(connected) == "table" then
			for j = 1, #connected do
				local sib = connected[j]
				if sib and sib ~= part and sib.Parent and not handledSet[sib] and not sib.Anchored and not IsCharacterDescendant(sib) then
					handledSet[sib] = true

					if PendingRestore[sib] and not PartOrigProps[sib] then
						PartOrigProps[sib] = PendingRestore[sib].orig
					end
					if not PartOrigProps[sib] then
						PartOrigProps[sib] = {
							CanCollide = sib.CanCollide,
							CanTouch = sib.CanTouch,
							CanQuery = sib.CanQuery,
						}
					end
					ReleaseSinglePart(sib, false, 0.03, dir, victimHrp)
				end
			end
		end

		ReleaseSinglePart(part, false, 0.03, dir, victimHrp)

		part.AssemblyAngularVelocity = Vector3.zero
		part.AssemblyLinearVelocity = dir * blastPow
	end

	StopPartTracking()
	-- Keep SimulationRadius briefly so projectiles stay client-owned until impact, then restore
	task.delay(0.8, function()
		if not _activeMode then
			RestoreSimRadius()
		end
	end)

	isSyncingToggles = true
	syncGeneration += 1
	local myGen = syncGeneration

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

	task.defer(function()
		if syncGeneration == myGen then
			isSyncingToggles = false
		end
	end)

	local blastMsg = string.format("Blasted %d part%s (%d SPS)!", #launchedParts, #launchedParts == 1 and "" or "s", blastPow)
	Log(blastMsg, "success")
	Notify("Elite Blast", blastMsg, 3)
end
-- PC Keybind [F] for Blast (works both in active modes and idle; ignores gpe so game binds/UI don't block it)
local lastBlastKeyTime = 0
table.insert(globalConns, UIS.InputBegan:Connect(function(input)
	if UIS:GetFocusedTextBox() then return end
	if input.KeyCode == Enum.KeyCode.F then
		local now = os.clock()
		if (now - lastBlastKeyTime) < 0.25 then return end
		lastBlastKeyTime = now
		BlastControlledParts()
	end
end))

-- [ 7. QUICK-ACTION FLOATING HUD (PC + MOBILE FRIENDLY) ]
local function DestroyQuickHud()
	for _, c in ipairs(hudConns) do
		c:Disconnect()
	end
	table.clear(hudConns)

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
	table.insert(hudConns, grip.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = bar.Position
		end
	end))
	table.insert(hudConns, UIS.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
			local d = input.Position - dragStart
			bar.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
	table.insert(hudConns, UIS.InputEnded:Connect(function(input)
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
		if Value then SetActiveMode("Swarm") elseif _activeMode == "Swarm" then SetActiveMode(nil) end
	end,
})

ModeToggles.Orbit = Tab:CreateToggle({
	Name = "Elite Part Orbit",
	CurrentValue = false,
	Flag = "P_Orbit",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then SetActiveMode("Orbit") elseif _activeMode == "Orbit" then SetActiveMode(nil) end
	end,
})

ModeToggles.Vortex = Tab:CreateToggle({
	Name = "Vortex / Black Hole",
	CurrentValue = false,
	Flag = "P_Vortex",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then SetActiveMode("Vortex") elseif _activeMode == "Vortex" then SetActiveMode(nil) end
	end,
})

ModeToggles.Meteor = Tab:CreateToggle({
	Name = "Meteor Rain",
	CurrentValue = false,
	Flag = "P_Meteor",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then SetActiveMode("Meteor") elseif _activeMode == "Meteor" then SetActiveMode(nil) end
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
	Callback = function(V)
		_expandSimRadius = V
		if not V then
			RestoreSimRadius()
		end
	end,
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
		if Value then SetActiveMode("Shapes") elseif _activeMode == "Shapes" then SetActiveMode(nil) end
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
	if RestoreConn then
		RestoreConn:Disconnect()
		RestoreConn = nil
	end
	for part, info in pairs(PendingRestore) do
		if part and part.Parent and info.orig then
			part.CanCollide = info.orig.CanCollide
			part.CanTouch = info.orig.CanTouch
			part.CanQuery = info.orig.CanQuery
		end
	end
	table.clear(PendingRestore)
	StopPartTracking()
	RestoreSimRadius()
	DestroyQuickHud()

	for _, conn in ipairs(globalConns) do
		if conn then conn:Disconnect() end
	end
	table.clear(globalConns)
end
