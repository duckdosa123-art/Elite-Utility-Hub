-- Troll.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LP = Players.LocalPlayer or _G.LP
local Tab = _G.TrollTab or Tab
if not Tab then return warn("Elite-Hub: TrollTab not found!") end

-- Clean up previous execution on reload
if type(_G._EliteTrollCleanup) == "function" then
	pcall(_G._EliteTrollCleanup)
end

local function Log(msg, level)
	if type(_G.EliteLog) == "function" then
		pcall(_G.EliteLog, msg, level)
	end
end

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
	end
end

local function GetGuiParent()
	return (gethui and gethui()) or CoreGui
end

local hasSetHidden = type(sethiddenproperty) == "function"
local hasGetHidden = type(gethiddenproperty) == "function"
local defaultSimRadius = 100
if hasGetHidden then
	local ok, val = pcall(gethiddenproperty, LP, "SimulationRadius")
	if ok and type(val) == "number" and val > 0 and val < 10000 then
		defaultSimRadius = val
	end
end

local globalConns = {}
local lastSafeCFrame = nil

-- [ 1. DYNAMIC CLOSEST-SAFE-SPOT & PHYSICS RECOVERY ENGINE ]
local charOrigProps = setmetatable({}, { __mode = "k" })
local savedMotorC0 = {}
local pausedAnimateScript = nil

local function SnapshotCharProps(char)
	if not char then return end
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") and not charOrigProps[d] then
			charOrigProps[d] = {
				CanCollide = d.CanCollide,
				CanTouch = d.CanTouch,
				CanQuery = d.CanQuery,
				Massless = d.Massless,
				CustomPhysicalProperties = d.CustomPhysicalProperties,
			}
		end
	end
end

local function PauseAnimate(char, pause)
	if not char then return end
	if pause then
		local anim = char:FindFirstChild("Animate")
		if anim and anim:IsA("LocalScript") and anim.Enabled then
			pausedAnimateScript = anim
			anim.Enabled = false
		end
	else
		if pausedAnimateScript and pausedAnimateScript.Parent then
			pausedAnimateScript.Enabled = true
		end
		pausedAnimateScript = nil
	end
end

local function SaveAndClearMotors(char)
	table.clear(savedMotorC0)
	if not char then return end
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("Motor6D") then
			savedMotorC0[d] = d.C0
		end
	end
end

local function RestoreMotors()
	for motor, c0 in pairs(savedMotorC0) do
		if motor and motor.Parent then
			motor.C0 = c0
			motor.Transform = CFrame.identity
		end
	end
	table.clear(savedMotorC0)
end

local function IsBoxFreeOfWorld(pos, char, extraIgnore)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local filter = { char }
	if extraIgnore then
		for _, inst in ipairs(extraIgnore) do
			table.insert(filter, inst)
		end
	end
	params.FilterDescendantsInstances = filter
	local hits = workspace:GetPartBoundsInBox(CFrame.new(pos), Vector3.new(2.2, 3.5, 2.2), params)
	for i = 1, #hits do
		if hits[i].CanCollide and not hits[i]:IsDescendantOf(char) then
			return false
		end
	end
	return true
end

local function FindClosestSafeSpot(originPos, char, extraIgnore)
	local voidFloor = (workspace.FallenPartsDestroyHeight or -500) + 25
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local standHeight = (hum and hum.HipHeight or 2) + (hrp and hrp.Size.Y * 0.5 or 1) + 0.75

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.RespectCanCollide = true
	local filter = {}
	if char then table.insert(filter, char) end
	if extraIgnore then
		for _, inst in ipairs(extraIgnore) do
			table.insert(filter, inst)
		end
	end
	params.FilterDescendantsInstances = filter

	local function testSpot(rayOrigin, rayLen)
		local res = workspace:Raycast(rayOrigin, Vector3.new(0, -rayLen, 0), params)
		if res and res.Instance and res.Instance.CanCollide and res.Position.Y > voidFloor then
			local candidate = res.Position + Vector3.new(0, standHeight, 0)
			if IsBoxFreeOfWorld(candidate, char, extraIgnore) then
				return candidate
			end
		end
		return nil
	end

	-- 1. Check directly beneath current position first
	if originPos.Y > voidFloor then
		local direct = testSpot(originPos + Vector3.new(0, 4, 0), 400)
		if direct then
			return CFrame.new(direct)
		end
	end

	-- 2. Concentric spiral search for the closest solid non-clipped ground
	local radii = { 10, 22, 38, 60, 90, 130, 180 }
	local rayTopY = math.max(originPos.Y + 90, 150)
	for _, r in ipairs(radii) do
		local steps = (r <= 22) and 8 or 12
		local bestPos = nil
		local bestDistSq = math.huge
		for s = 0, steps - 1 do
			local ang = (s / steps) * math.pi * 2
			local probeOrigin = Vector3.new(originPos.X + math.cos(ang) * r, rayTopY, originPos.Z + math.sin(ang) * r)
			local spot = testSpot(probeOrigin, 600)
			if spot then
				local d = spot - originPos
				local dSq = d.X * d.X + d.Y * d.Y + d.Z * d.Z
				if dSq < bestDistSq then
					bestDistSq = dSq
					bestPos = spot
				end
			end
		end
		if bestPos then
			return CFrame.new(bestPos)
		end
	end

	-- 3. Fallback to most recent verified ground CFrame
	if lastSafeCFrame then
		return lastSafeCFrame
	end
	return CFrame.new(originPos.X, math.max(originPos.Y, 20), originPos.Z)
end

local SafeTrackerConn = nil
local function UpdateSafeTrackerState(active)
	if active and not SafeTrackerConn then
		SafeTrackerConn = RunService.Heartbeat:Connect(function()
			local char = LP.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 and hum.FloorMaterial ~= Enum.Material.Air then
				if hrp.AssemblyLinearVelocity.Magnitude < 65 and hrp.Position.Y > (workspace.FallenPartsDestroyHeight + 30) then
					lastSafeCFrame = hrp.CFrame
				end
			end
		end)
	elseif not active and SafeTrackerConn then
		SafeTrackerConn:Disconnect()
		SafeTrackerConn = nil
	end
end

local function SafeRestoreCharacter(opts)
	opts = opts or {}
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")

	PauseAnimate(char, false)
	RestoreMotors()

	if hrp then
		for _, ch in ipairs(hrp:GetChildren()) do
			if ch:IsA("BodyMover") or ch:IsA("LinearVelocity") or ch:IsA("AlignPosition")
				or ch:IsA("AlignOrientation") or ch:IsA("VectorForce") or ch:IsA("NoCollisionConstraint")
				or ch:IsA("WeldConstraint") or ch:IsA("Attachment") then
				if ch.Name:sub(1, 5) == "Elite" then
					ch:Destroy()
				end
			end
		end
		hrp.Anchored = false
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.AssemblyAngularVelocity = Vector3.zero
	end

	if char then
		for _, d in ipairs(char:GetDescendants()) do
			if d:IsA("BasePart") then
				local orig = charOrigProps[d]
				if orig then
					d.CanCollide = orig.CanCollide
					d.CanTouch = orig.CanTouch
					d.CanQuery = orig.CanQuery
					d.Massless = orig.Massless
					d.CustomPhysicalProperties = orig.CustomPhysicalProperties
				else
					if d.Name ~= "HumanoidRootPart" then
						d.CanCollide = true
					end
					d.CanTouch = true
					d.CanQuery = true
					d.Massless = false
					d.CustomPhysicalProperties = nil
				end
			elseif (d:IsA("NoCollisionConstraint") or d:IsA("WeldConstraint") or d:IsA("Attachment")) and d.Name:sub(1, 5) == "Elite" then
				d:Destroy()
			end
		end
	end
	table.clear(charOrigProps)

	if hum then
		pcall(function()
			hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true)
			hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, true)
		end)
		hum.PlatformStand = false
		hum.AutoRotate = true
		hum.Sit = false

		local cam = workspace.CurrentCamera
		if cam and cam.CameraSubject ~= hum then
			cam.CameraSubject = hum
		end
		hum:ChangeState(Enum.HumanoidStateType.GettingUp)
	end

	if hrp and opts.recoverPosition ~= false then
		local yawOnly = select(2, hrp.CFrame:ToEulerAnglesYXZ())
		local safeCF = opts.targetCFrame or FindClosestSafeSpot(hrp.Position, char, opts.extraIgnore)
		hrp.CFrame = CFrame.new(safeCF.Position) * CFrame.Angles(0, yawOnly, 0)
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.AssemblyAngularVelocity = Vector3.zero
	end
end

-- [ 2. SHARED TARGETING & MUTUAL-EXCLUSION ENGINE ]
local TrollEngine = {
	Target = nil,
	PlatformTransparency = 0.75,
	VoidPart = nil,
}

local ModeToggles = {}
local activePrimaryMode = nil -- "Bridge" | "Bulldozer" | "Marble" | "Orbit" | "Mimic" | "HeadSit" | "Underground" | "UpsideDown" | "CannonRam"
local isSyncingToggles = false
local syncGen = 0

local function GetValidTargetHRP(plr)
	if not plr or not plr.Parent or not plr.Character then return nil end
	local ch = plr.Character
	local hrp = ch:FindFirstChild("HumanoidRootPart") or ch.PrimaryPart
	local hum = ch:FindFirstChildOfClass("Humanoid")
	if hrp and (not hum or hum.Health > 0) then
		return hrp, ch, hum
	end
	return nil
end

local TargetDropdown = nil
local isSyncingDropdown = false

local function GetPlayerLabels()
	local list = {}
	local selected = nil
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LP then
			local label = string.format("%s (@%s)", p.DisplayName, p.Name)
			table.insert(list, label)
			if TrollEngine.Target == p then
				selected = label
			end
		end
	end
	if #list == 0 then
		table.insert(list, "No other players")
	end
	return list, selected
end

local function RefreshTargetDropdown(silent)
	local list, selected = GetPlayerLabels()
	if TargetDropdown and TargetDropdown.Refresh then
		isSyncingDropdown = true
		pcall(function() TargetDropdown:Refresh(list, true) end)
		if selected and TargetDropdown.Set then
			local ok = pcall(function() TargetDropdown:Set({ selected }) end)
			if not ok then pcall(function() TargetDropdown:Set(selected) end) end
		end
		isSyncingDropdown = false
	end
	if not silent then
		Log("Troll target list refreshed (" .. #list .. " entries)", "info")
	end
end

table.insert(globalConns, Players.PlayerAdded:Connect(function()
	RefreshTargetDropdown(true)
end))

table.insert(globalConns, Players.PlayerRemoving:Connect(function(plr)
	if TrollEngine.Target == plr then
		TrollEngine.Target = nil
	end
	task.defer(function() RefreshTargetDropdown(true) end)
end))

local function ManageVoidPlatform(state, size)
	if state then
		if not TrollEngine.VoidPart or not TrollEngine.VoidPart.Parent then
			local p = Instance.new("Part")
			p.Name = "Elite_SafetyAnchor"
			p.Size = size or Vector3.new(16, 1, 16)
			p.Anchored = true
			p.CanCollide = true
			p.Material = Enum.Material.ForceField
			p.Color = Color3.fromRGB(70, 160, 255)
			p.Transparency = TrollEngine.PlatformTransparency
			p.Parent = workspace
			TrollEngine.VoidPart = p
		elseif size then
			TrollEngine.VoidPart.Size = size
		end
	else
		if TrollEngine.VoidPart then
			TrollEngine.VoidPart:Destroy()
			TrollEngine.VoidPart = nil
		end
	end
end

-- Forward declaration for mode stop callbacks
local StopCallbacks = {}

local function SetPrimaryMode(modeName)
	if activePrimaryMode and activePrimaryMode ~= modeName then
		local prev = activePrimaryMode
		activePrimaryMode = nil
		if StopCallbacks[prev] then
			pcall(StopCallbacks[prev], true)
		end
		if ModeToggles[prev] and ModeToggles[prev].Set then
			isSyncingToggles = true
			syncGen += 1
			local g = syncGen
			pcall(ModeToggles[prev].Set, ModeToggles[prev], false)
			task.defer(function()
				if syncGen == g then isSyncingToggles = false end
			end)
		end
	end
	activePrimaryMode = modeName
	UpdateSafeTrackerState(modeName ~= nil)
end

local function ForceTurnOffMode(modeName, notifyMsg)
	if activePrimaryMode == modeName then
		activePrimaryMode = nil
	end
	if StopCallbacks[modeName] then
		pcall(StopCallbacks[modeName], false)
	end
	if ModeToggles[modeName] and ModeToggles[modeName].Set then
		isSyncingToggles = true
		syncGen += 1
		local g = syncGen
		pcall(ModeToggles[modeName].Set, ModeToggles[modeName], false)
		task.defer(function()
			if syncGen == g then isSyncingToggles = false end
		end)
	end
	UpdateSafeTrackerState(activePrimaryMode ~= nil)
	if notifyMsg then
		Notify("Elite Troll", notifyMsg, 3)
	end
end

-- [ 3. FLYING BRIDGE + BULLDOZER SCOOP + MOBILE CONTROLS ]
_G.EliteFlySpeed = 12
local bridgeActive = false
local bulldozerActive = false
local bridgeBrake = false
local bridgeConn = nil
local bridgeSteppedConn = nil
local bridgeVertInput = 0 -- -1 | 0 | 1 from UI/Mobile/Hotkeys
local bridgeLaunchCooldown = 0

local function ApplyBridgePose(char, isBulldozer)
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not char or not hum then return end

	SnapshotCharProps(char)
	PauseAnimate(char, true)
	SaveAndClearMotors(char)

	hum.AutoRotate = false
	hum.PlatformStand = true

	local isR15 = (hum.RigType == Enum.HumanoidRigType.R15)
	for motor in pairs(savedMotorC0) do
		local name = motor.Name
		motor.Transform = CFrame.identity
		if isR15 then
			if name == "RightShoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(85))
			elseif name == "LeftShoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-85))
			elseif name == "RightHip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(14))
			elseif name == "LeftHip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-14))
			end
		else
			if name == "Right Shoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-85))
			elseif name == "Left Shoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(85))
			elseif name == "Right Hip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(14))
			elseif name == "Left Hip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-14))
			end
		end
	end

	-- Keep character solid so multiple riders stand on torso + splayed limbs!
	for _, p in ipairs(char:GetDescendants()) do
		if p:IsA("BasePart") then
			p.CanCollide = true
			if isBulldozer then
				p.CustomPhysicalProperties = PhysicalProperties.new(100, 0.3, 0, 100, 100)
			else
				-- High friction keeps riders from sliding off while turning/moving
				p.CustomPhysicalProperties = PhysicalProperties.new(10, 2, 0, 100, 0)
			end
		end
	end
end

local bridgeBv, bridgeBg, bridgeAlignPos, bridgeAtt = nil, nil, nil, nil
local currentBridgeVel = Vector3.zero
local parkedPos = nil

local function DestroyBridgeMovers()
	if bridgeBv then bridgeBv:Destroy() bridgeBv = nil end
	if bridgeBg then bridgeBg:Destroy() bridgeBg = nil end
	if bridgeAlignPos then bridgeAlignPos:Destroy() bridgeAlignPos = nil end
	if bridgeAtt then bridgeAtt:Destroy() bridgeAtt = nil end
	parkedPos = nil
	currentBridgeVel = Vector3.zero
end

local function EnsureBridgeMovers(hrp)
	if not bridgeAtt or bridgeAtt.Parent ~= hrp then
		DestroyBridgeMovers()
		local att = Instance.new("Attachment")
		att.Name = "EliteBridgeAtt"
		att.Parent = hrp
		bridgeAtt = att

		local bv = Instance.new("BodyVelocity")
		bv.Name = "EliteBridgeBV"
		bv.MaxForce = Vector3.new(1e7, 1e7, 1e7)
		bv.Velocity = Vector3.zero
		bv.Parent = hrp
		bridgeBv = bv

		local bg = Instance.new("BodyGyro")
		bg.Name = "EliteBridgeBG"
		bg.MaxTorque = Vector3.new(1e7, 1e7, 1e7)
		bg.P = 50000
		bg.D = 1500
		bg.CFrame = hrp.CFrame
		bg.Parent = hrp
		bridgeBg = bg

		local ap = Instance.new("AlignPosition")
		ap.Name = "EliteBridgeBrakeAP"
		ap.Mode = Enum.PositionAlignmentMode.OneAttachment
		ap.Attachment0 = att
		ap.MaxForce = 1e7
		ap.MaxVelocity = 60
		ap.Responsiveness = 45
		ap.Enabled = false
		ap.Parent = hrp
		bridgeAlignPos = ap
	end
end

local function TriggerBridgeTrampoline()
	if not bridgeActive then
		Notify("Bridge Trampoline", "Enable Elite Flying Bridge first!", 2)
		return
	end
	local now = os.clock()
	if (now - bridgeLaunchCooldown) < 0.7 then return end
	bridgeLaunchCooldown = now

	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not hrp or not bridgeBv then return end

	local savedAnchor = hrp.CFrame
	local wasBraked = bridgeBrake
	if bridgeAlignPos then bridgeAlignPos.Enabled = false end

	task.spawn(function()
		local startT = os.clock()
		while bridgeActive and hrp and hrp.Parent and (os.clock() - startT) < 0.16 do
			bridgeBv.Velocity = Vector3.new(0, 145, 0)
			hrp.AssemblyAngularVelocity = Vector3.zero
			RunService.PreSimulation:Wait()
		end
		if bridgeBv then bridgeBv.Velocity = Vector3.zero end
		task.wait(0.08)
		if bridgeActive and hrp and hrp.Parent then
			hrp.CFrame = savedAnchor
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
			parkedPos = savedAnchor.Position
			if wasBraked and bridgeAlignPos then
				bridgeAlignPos.Position = parkedPos
				bridgeAlignPos.Enabled = true
			end
		end
	end)
end

-- Forward-declare Floating Mobile/PC HUD updater
local UpdateFloatingControlsVisibility

local function StopBridgeEngine(skipRestore)
	bridgeActive = false
	bulldozerActive = false
	bridgeVertInput = 0
	if bridgeConn then bridgeConn:Disconnect() bridgeConn = nil end
	if bridgeSteppedConn then bridgeSteppedConn:Disconnect() bridgeSteppedConn = nil end
	DestroyBridgeMovers()
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
	if UpdateFloatingControlsVisibility then UpdateFloatingControlsVisibility() end
end

StopCallbacks.Bridge = StopBridgeEngine
StopCallbacks.Bulldozer = StopBridgeEngine

local function StartBridgeEngine(isBulldozer)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum then
		ForceTurnOffMode(isBulldozer and "Bulldozer" or "Bridge", "Character not ready!")
		return
	end

	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.AssemblyAngularVelocity = Vector3.zero
	lastSafeCFrame = hrp.CFrame

	ApplyBridgePose(char, isBulldozer)
	EnsureBridgeMovers(hrp)

	bridgeActive = not isBulldozer
	bulldozerActive = isBulldozer

	-- Keep joints rigid and flat against Roblox Animator overwrites
	bridgeSteppedConn = RunService.Stepped:Connect(function()
		for motor in pairs(savedMotorC0) do
			if motor and motor.Parent then
				motor.Transform = CFrame.identity
			end
		end
	end)

	local boundChar = char
	bridgeConn = RunService.PreSimulation:Connect(function(dt)
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		local cam = workspace.CurrentCamera

		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode(isBulldozer and "Bulldozer" or "Bridge")
			return
		end
		if curChar ~= boundChar then
			boundChar = curChar
			ApplyBridgePose(curChar, isBulldozer)
			EnsureBridgeMovers(curHrp)
		end

		if not curHum.PlatformStand then curHum.PlatformStand = true end
		curHum.AutoRotate = false
		curHrp.AssemblyAngularVelocity = Vector3.zero

		-- Keep orientation dead-level so riders cannot tip the bridge
		local _, camYaw, _ = (cam and cam.CFrame or curHrp.CFrame):ToEulerAnglesYXZ()
		if bridgeBg then
			bridgeBg.CFrame = CFrame.Angles(0, camYaw, 0) * CFrame.Angles(math.rad(-90), 0, 0)
		end

		local spd = _G.EliteFlySpeed or 12
		local moveDir = curHum.MoveDirection
		local upKey = (UIS:IsKeyDown(Enum.KeyCode.Space) or UIS:IsKeyDown(Enum.KeyCode.E)) and 1 or 0
		local downKey = (UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.Q) or UIS:IsKeyDown(Enum.KeyCode.ButtonL2)) and 1 or 0
		local vertAxis = math.clamp((upKey - downKey) + bridgeVertInput, -1, 1)

		local targetVel = Vector3.new(moveDir.X * spd, vertAxis * spd, moveDir.Z * spd)
		local isInputMoving = (moveDir.Magnitude > 0.05) or (vertAxis ~= 0)

		if bridgeBrake and not isInputMoving and not isBulldozer then
			if not parkedPos then parkedPos = curHrp.Position end
			if bridgeAlignPos then
				bridgeAlignPos.Position = parkedPos
				bridgeAlignPos.Enabled = true
			end
			if bridgeBv then bridgeBv.Velocity = Vector3.zero end
			currentBridgeVel = Vector3.zero
		else
			parkedPos = nil
			if bridgeAlignPos then bridgeAlignPos.Enabled = false end
			-- Smooth acceleration ramp keeps rider Humanoid floor-friction locked
			local alpha = math.clamp(dt * 10, 0.05, 1)
			currentBridgeVel = currentBridgeVel:Lerp(targetVel, alpha)
			if currentBridgeVel.Magnitude < 0.05 and not isInputMoving then
				currentBridgeVel = Vector3.zero
			end
			if bridgeBv then
				bridgeBv.Velocity = currentBridgeVel
			end
		end
	end)

	if UpdateFloatingControlsVisibility then UpdateFloatingControlsVisibility() end
end

local function SmoothBridgeNudge(deltaY)
	if not (bridgeActive or bulldozerActive) then
		local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
		if hrp then hrp.CFrame = hrp.CFrame + Vector3.new(0, deltaY, 0) end
		return
	end
	task.spawn(function()
		local dir = (deltaY >= 0) and 1 or -1
		local duration = math.abs(deltaY) / math.max(_G.EliteFlySpeed or 12, 8)
		bridgeVertInput = dir
		task.wait(math.clamp(duration, 0.06, 0.25))
		if bridgeVertInput == dir then
			bridgeVertInput = 0
		end
	end)
end

-- [ 4. REWORKED ELITE MARBLE (SEALED R6/R15 ROLL + 2ND-DIM FLING) ]
local marblePart = nil
local marbleColor = Color3.fromRGB(0, 255, 255)
local marbleSize = 10
local marbleSpeed = 38
local marbleFlingEnabled = true
local marbleFlingPower = 350
local marbleBoostMult = 1.85
local marbleConn = nil
local marbleWeld = nil
local marbleNoCols = {}
local marbleFlingCooldowns = {}

local function TuckCharacterForMarble(char)
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not char or not hum then return end
	SnapshotCharProps(char)
	PauseAnimate(char, true)
	SaveAndClearMotors(char)

	local isR15 = (hum.RigType == Enum.HumanoidRigType.R15)
	for motor in pairs(savedMotorC0) do
		local n = motor.Name
		motor.Transform = CFrame.identity
		if isR15 then
			if n == "RightHip" or n == "LeftHip" then
				motor.C0 = motor.C0 * CFrame.Angles(math.rad(75), 0, 0)
			elseif n == "RightKnee" or n == "LeftKnee" then
				motor.C0 = motor.C0 * CFrame.Angles(math.rad(-110), 0, 0)
			elseif n == "RightShoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(math.rad(55), 0, math.rad(-25))
			elseif n == "LeftShoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(math.rad(55), 0, math.rad(25))
			end
		else
			if n == "Right Hip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(70))
			elseif n == "Left Hip" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-70))
			elseif n == "Right Shoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(45))
			elseif n == "Left Shoulder" then
				motor.C0 = motor.C0 * CFrame.Angles(0, 0, math.rad(-45))
			end
		end
	end
end

local function StopMarble(skipRestore)
	if marbleConn then marbleConn:Disconnect() marbleConn = nil end
	if marbleWeld then marbleWeld:Destroy() marbleWeld = nil end
	for _, nc in ipairs(marbleNoCols) do
		if nc and nc.Parent then nc:Destroy() end
	end
	table.clear(marbleNoCols)
	table.clear(marbleFlingCooldowns)

	local oldBall = marblePart
	marblePart = nil
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true, extraIgnore = oldBall and { oldBall } or nil })
	end
	if oldBall then oldBall:Destroy() end
end

StopCallbacks.Marble = StopMarble

local function StartMarble()
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum then
		ForceTurnOffMode("Marble", "Character not ready!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	TuckCharacterForMarble(char)

	hum.AutoRotate = false
	hum.PlatformStand = true
	pcall(function()
		hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
		hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
	end)

	local ball = Instance.new("Part")
	ball.Name = "EliteMarble"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(marbleSize, marbleSize, marbleSize)
	ball.Transparency = 0.45
	ball.Reflectance = 0.3
	ball.Material = Enum.Material.Glass
	ball.Color = marbleColor
	ball.CanCollide = true
	ball.CustomPhysicalProperties = PhysicalProperties.new(1.5, 0.3, 0.1, 100, 10)
	ball.CFrame = hrp.CFrame + Vector3.new(0, math.max((marbleSize * 0.5) - 2, 1), 0)
	ball.Parent = workspace
	marblePart = ball

	-- Seal character 1:1 inside the rolling sphere
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.AssemblyAngularVelocity = Vector3.zero
	hrp.CFrame = ball.CFrame

	for _, part in ipairs(char:GetDescendants()) do
		if part:IsA("BasePart") then
			part.CanCollide = false
			part.Massless = (part ~= hrp)
			if part == hrp then
				part.CustomPhysicalProperties = PhysicalProperties.new(100, 0, 0, 0, 0)
			end
			local nc = Instance.new("NoCollisionConstraint")
			nc.Name = "EliteMarbleNoCol"
			nc.Part0 = part
			nc.Part1 = ball
			nc.Parent = ball
			table.insert(marbleNoCols, nc)
		end
	end

	local weld = Instance.new("WeldConstraint")
	weld.Name = "EliteMarbleWeld"
	weld.Part0 = ball
	weld.Part1 = hrp
	weld.Parent = ball
	marbleWeld = weld

	-- Decouple third-person camera onto MarblePart's position so rolling never flips camera
	local cam = workspace.CurrentCamera
	if cam then cam.CameraSubject = ball end

	local jumpCooldown = 0
	local isFlingingPulse = false

	marbleConn = RunService.PreSimulation:Connect(function(dt)
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		if not curChar or not curHrp or not curHum or curHum.Health <= 0 or not marblePart or not marblePart.Parent then
			ForceTurnOffMode("Marble")
			return
		end

		curHum.PlatformStand = true
		curHum.AutoRotate = false
		if workspace.CurrentCamera and workspace.CurrentCamera.CameraSubject ~= marblePart then
			workspace.CurrentCamera.CameraSubject = marblePart
		end

		-- Keep character tucked
		for motor in pairs(savedMotorC0) do
			if motor and motor.Parent then motor.Transform = CFrame.identity end
		end

		if not isFlingingPulse then
			local moveDir = curHum.MoveDirection
			local boost = (UIS:IsKeyDown(Enum.KeyCode.LeftShift) or UIS:IsKeyDown(Enum.KeyCode.RightShift)) and marbleBoostMult or 1
			local targetHoriz = Vector3.new(moveDir.X, 0, moveDir.Z) * (marbleSpeed * boost)
			local curVel = marblePart.AssemblyLinearVelocity

			if moveDir.Magnitude > 0.05 then
				local alpha = math.clamp(dt * 8, 0.05, 1)
				local nx = curVel.X + (targetHoriz.X - curVel.X) * alpha
				local nz = curVel.Z + (targetHoriz.Z - curVel.Z) * alpha
				marblePart.AssemblyLinearVelocity = Vector3.new(nx, curVel.Y, nz)

				-- Physically accurate rolling spin (v = omega x r)
				local rad = math.max(marblePart.Size.X * 0.5, 1)
				marblePart.AssemblyAngularVelocity = Vector3.new(nz / rad, 0, -nx / rad)
			else
				local damp = math.pow(0.96, dt * 60)
				marblePart.AssemblyLinearVelocity = Vector3.new(curVel.X * damp, curVel.Y, curVel.Z * damp)
				marblePart.AssemblyAngularVelocity = marblePart.AssemblyAngularVelocity * damp
			end

			-- Jump when grounded
			local now = os.clock()
			if curHum.Jump and (now - jumpCooldown) > 0.45 then
				local rayP = RaycastParams.new()
				rayP.FilterType = Enum.RaycastFilterType.Exclude
				rayP.FilterDescendantsInstances = { curChar, marblePart }
				local groundRay = workspace:Raycast(marblePart.Position, Vector3.new(0, -(marblePart.Size.Y * 0.5 + 1.2), 0), rayP)
				if groundRay then
					jumpCooldown = now
					local v = marblePart.AssemblyLinearVelocity
					marblePart.AssemblyLinearVelocity = Vector3.new(v.X, 55, v.Z)
				end
			end
		end

		-- Impact Fling Engine (Second Dimension launch on contact while keeping camera steady on ball)
		if marbleFlingEnabled and not isFlingingPulse then
			local now = os.clock()
			local hitRange = (marblePart.Size.X * 0.5) + 4.5
			local hitRangeSq = hitRange * hitRange
			local ballPos = marblePart.Position

			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= LP and (not marbleFlingCooldowns[p] or (now - marbleFlingCooldowns[p]) > 0.55) then
					local tHrp = GetValidTargetHRP(p)
					if tHrp then
						local d = tHrp.Position - ballPos
						if (d.X * d.X + d.Y * d.Y + d.Z * d.Z) <= hitRangeSq then
							marbleFlingCooldowns[p] = now
							isFlingingPulse = true

							task.spawn(function()
								if marbleWeld then marbleWeld.Enabled = false end
								local savedBallCF = marblePart.CFrame
								local savedBallVel = marblePart.AssemblyLinearVelocity
								local prevCol = curHrp.CanCollide
								curHrp.CanCollide = true

								local endT = os.clock() + 0.14
								local flingDir = Vector3.new(d.X, 0, d.Z)
								flingDir = (flingDir.Magnitude > 0.1) and flingDir.Unit or Vector3.new(0, 0, -1)

								while activePrimaryMode == "Marble" and os.clock() < endT and curHrp and curHrp.Parent and tHrp and tHrp.Parent do
									curHrp.CFrame = CFrame.new(tHrp.Position)
									curHrp.AssemblyLinearVelocity = (flingDir * marbleFlingPower) + Vector3.new(0, marbleFlingPower * 0.75, 0)
									curHrp.AssemblyAngularVelocity = Vector3.new(9000, 9000, 9000)
									RunService.Heartbeat:Wait()
								end

								if curHrp and curHrp.Parent then
									curHrp.CanCollide = prevCol
									curHrp.AssemblyLinearVelocity = Vector3.zero
									curHrp.AssemblyAngularVelocity = Vector3.zero
									if marblePart and marblePart.Parent then
										curHrp.CFrame = marblePart.CFrame
										marblePart.CFrame = savedBallCF
										marblePart.AssemblyLinearVelocity = savedBallVel
									end
								end
								if marbleWeld and marbleWeld.Parent then marbleWeld.Enabled = true end
								isFlingingPulse = false
							end)
							break
						end
					end
				end
			end
		end
	end)
end

-- [ 5. TARGET CANNON RAM (NDS FALL-DAMAGE SAFE) ]
local cannonLead = 0.25
local cannonSpeed = 240

local function ExecuteCannonRam()
	local target = TrollEngine.Target
	local tHrp = GetValidTargetHRP(target)
	if not tHrp then
		Notify("Cannon Ram", "Select a valid alive target first!", 2.5)
		return
	end

	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum or hum.Health <= 0 then return end

	SetPrimaryMode("CannonRam")
	local returnCF = hrp.CFrame
	lastSafeCFrame = returnCF
	SnapshotCharProps(char)

	-- Disable fall-damage state triggers (NDS / velocity fall damage protection)
	pcall(function()
		hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
		hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
	end)
	hum.PlatformStand = true
	hrp.CanCollide = true
	hrp.CustomPhysicalProperties = PhysicalProperties.new(100, 0, 0, 0, 0)

	local cam = workspace.CurrentCamera
	local camAnchor = Instance.new("Part")
	camAnchor.Anchored = true
	camAnchor.CanCollide = false
	camAnchor.Transparency = 1
	camAnchor.Size = Vector3.new(1, 1, 1)
	camAnchor.CFrame = returnCF
	camAnchor.Parent = workspace
	if cam then cam.CameraSubject = camAnchor end

	task.spawn(function()
		local startT = os.clock()
		local maxDur = 0.45
		while activePrimaryMode == "CannonRam" and os.clock() - startT < maxDur do
			if not hrp or not hrp.Parent or not hum or hum.Health <= 0 then break end
			local curTHrp = GetValidTargetHRP(target)
			if not curTHrp then break end

			-- Horizontal-prioritized lead prediction avoids slamming downward into terrain
			local tVel = curTHrp.AssemblyLinearVelocity
			local predPos = curTHrp.Position + Vector3.new(tVel.X * cannonLead, math.clamp(tVel.Y * cannonLead, -2, 6), tVel.Z * cannonLead)
			local delta = predPos - hrp.Position
			local dir = (delta.Magnitude > 0.1) and delta.Unit or returnCF.LookVector

			hrp.CFrame = CFrame.new(predPos)
			hrp.AssemblyLinearVelocity = (dir * cannonSpeed) + Vector3.new(0, 140, 0)
			hrp.AssemblyAngularVelocity = Vector3.new(8500, 8500, 8500)
			RunService.Heartbeat:Wait()
		end

		-- Neutralize velocity BEFORE restoring Humanoid states so NDS velocity-damage never triggers
		if hrp and hrp.Parent then
			hrp.Anchored = true
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
			hrp.CFrame = returnCF + Vector3.new(0, 1.5, 0)
		end
		RunService.Heartbeat:Wait()
		RunService.Heartbeat:Wait()
		if hrp and hrp.Parent then
			hrp.Anchored = false
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
		end

		if camAnchor then camAnchor:Destroy() end
		if activePrimaryMode == "CannonRam" then
			activePrimaryMode = nil
			UpdateSafeTrackerState(false)
		end
		SafeRestoreCharacter({ recoverPosition = true, targetCFrame = returnCF })
		Log("Cannon Ram complete (Velocity safely zeroed)", "success")
	end)
end

StopCallbacks.CannonRam = function(skipRestore)
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

-- [ 6. DYNAMIC UNANCHORED SEAT / VEHICLE CATCHER + 2ND-DIM LAUNCH ]
local seatCatchActive = false
local capturedSeat = nil
local seatCatchConn = nil
local seatAtt, seatPos, seatOri = nil, nil, nil
local seatCaptureMode = "BringToMe" -- "BringToMe" | "Launch2D" | "HoldTarget"

local function CleanupSeatConstraints(zeroVel)
	if seatPos then seatPos:Destroy() seatPos = nil end
	if seatOri then seatOri:Destroy() seatOri = nil end
	if seatAtt then seatAtt:Destroy() seatAtt = nil end
	if zeroVel and capturedSeat and capturedSeat.Parent then
		pcall(function()
			capturedSeat.AssemblyLinearVelocity = Vector3.zero
			capturedSeat.AssemblyAngularVelocity = Vector3.zero
		end)
	end
end

local function StopSeatCatcher()
	seatCatchActive = false
	if seatCatchConn then seatCatchConn:Disconnect() seatCatchConn = nil end
	CleanupSeatConstraints(true)
	capturedSeat = nil
	if hasSetHidden then
		pcall(sethiddenproperty, LP, "SimulationRadius", defaultSimRadius)
	end
end

local function FindBestFreeSeat(nearPos)
	local bestSeat = nil
	local bestDistSq = math.huge
	for _, d in ipairs(workspace:GetDescendants()) do
		if (d:IsA("Seat") or d:IsA("VehicleSeat")) and not d.Disabled and d.Occupant == nil and not d.Anchored then
			local okG, grounded = pcall(d.IsGrounded, d)
			if not (okG and grounded) then
				local diff = d.Position - nearPos
				local dSq = diff.X * diff.X + diff.Y * diff.Y + diff.Z * diff.Z
				if dSq < bestDistSq then
					bestDistSq = dSq
					bestSeat = d
				end
			end
		end
	end
	return bestSeat
end

local function LaunchSeatTo2D(seat)
	if not seat or not seat.Parent then return end
	CleanupSeatConstraints(false)
	pcall(function()
		seat.AssemblyLinearVelocity = Vector3.new(math.random(-250, 250), 950, math.random(-250, 250))
		seat.AssemblyAngularVelocity = Vector3.new(400, 400, 400)
	end)
	Log("Launched occupied seat into the 2nd dimension!", "success")
	Notify("Seat Catcher", "Target launched into the 2nd dimension!", 2.5)
end

local function StartSeatCatcher(toggleObj)
	local tHrp = GetValidTargetHRP(TrollEngine.Target)
	local myHrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
	if not tHrp or not myHrp then
		if toggleObj and toggleObj.Set then pcall(toggleObj.Set, toggleObj, false) end
		Notify("Seat Catcher", "Select a valid alive target first!", 2.5)
		return
	end

	local seat = FindBestFreeSeat(myHrp.Position)
	if not seat then
		seatCatchActive = false
		if toggleObj and toggleObj.Set then pcall(toggleObj.Set, toggleObj, false) end
		Notify("Seat Catcher", "No unanchored seats found in this game!", 3)
		Log("Seat Catcher: No unanchored free seats found in workspace", "warn")
		return
	end

	capturedSeat = seat
	seatCatchActive = true

	local att = Instance.new("Attachment")
	att.Name = "EliteSeatAtt"
	att.Parent = seat
	seatAtt = att

	local ap = Instance.new("AlignPosition")
	ap.Name = "EliteSeatPos"
	ap.Mode = Enum.PositionAlignmentMode.OneAttachment
	ap.Attachment0 = att
	ap.MaxForce = 1e7
	ap.MaxVelocity = 160
	ap.Responsiveness = 45
	ap.Position = seat.Position
	ap.Parent = seat
	seatPos = ap

	local ao = Instance.new("AlignOrientation")
	ao.Name = "EliteSeatOri"
	ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
	ao.Attachment0 = att
	ao.MaxTorque = 1e7
	ao.Responsiveness = 30
	ao.CFrame = CFrame.identity
	ao.Parent = seat
	seatOri = ao

	local lastSim = -1
	seatCatchConn = RunService.PreSimulation:Connect(function()
		if not seatCatchActive then return end
		local curTHrp, _, curTHum = GetValidTargetHRP(TrollEngine.Target)
		local curMyHrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
		if not curTHrp or not curMyHrp then
			StopSeatCatcher()
			if toggleObj and toggleObj.Set then pcall(toggleObj.Set, toggleObj, false) end
			return
		end

		local now = os.clock()
		if hasSetHidden and (now - lastSim) >= 0.4 then
			lastSim = now
			pcall(sethiddenproperty, LP, "SimulationRadius", 1000)
		end

		if not capturedSeat or not capturedSeat.Parent or capturedSeat.Anchored then
			local nextSeat = FindBestFreeSeat(curMyHrp.Position)
			if not nextSeat then
				StopSeatCatcher()
				if toggleObj and toggleObj.Set then pcall(toggleObj.Set, toggleObj, false) end
				Notify("Seat Catcher", "Seat lost or anchored.", 2.5)
				return
			end
			CleanupSeatConstraints(false)
			capturedSeat = nextSeat
			att.Parent = nextSeat
			ap.Parent = nextSeat
			ao.Parent = nextSeat
		end

		if capturedSeat.Occupant == curTHum then
			if seatCaptureMode == "Launch2D" then
				LaunchSeatTo2D(capturedSeat)
				StopSeatCatcher()
				if toggleObj and toggleObj.Set then pcall(toggleObj.Set, toggleObj, false) end
				return
			elseif seatCaptureMode == "BringToMe" then
				ap.Position = (curMyHrp.CFrame * CFrame.new(0, 2, -6)).Position
				ao.CFrame = curMyHrp.CFrame.Rotation
			else
				ap.Position = curMyHrp.Position + Vector3.new(0, 12, 0)
			end
		else
			-- Position seat right under target's pelvis/legs so they sit automatically
			ap.Position = curTHrp.Position - Vector3.new(0, 1.2, 0)
			ao.CFrame = curTHrp.CFrame.Rotation
		end
	end)
end

-- [ 7. REWORKED ELITE MIMIC (CLONE + TRUE FACING MIRROR) ]
local mimicMode = "True Mirror (Client Visual)" -- "True Mirror (Client Visual)" | "Replicated Clone"
local mimicDistance = 6
local mimicSteppedConn = nil
local mimicLoopConn = nil
local mimicTracks = {}
local mimicAnimObjs = {}

local MirrorJointSwap = {
	["LeftShoulder"] = "RightShoulder",   ["RightShoulder"] = "LeftShoulder",
	["LeftElbow"] = "RightElbow",         ["RightElbow"] = "LeftElbow",
	["LeftWrist"] = "RightWrist",         ["RightWrist"] = "LeftWrist",
	["LeftHip"] = "RightHip",             ["RightHip"] = "LeftHip",
	["LeftKnee"] = "RightKnee",           ["RightKnee"] = "LeftKnee",
	["LeftAnkle"] = "RightAnkle",         ["RightAnkle"] = "LeftAnkle",
	["Left Shoulder"] = "Right Shoulder", ["Right Shoulder"] = "Left Shoulder",
	["Left Hip"] = "Right Hip",           ["Right Hip"] = "Left Hip",
}

local function MirrorTransformCF(cf)
	local p = cf.Position
	local rx, ry, rz = cf:ToEulerAnglesXYZ()
	return CFrame.new(-p.X, p.Y, p.Z) * CFrame.Angles(rx, -ry, -rz)
end

local function ClearMimicTracks()
	for id, tr in pairs(mimicTracks) do
		pcall(function() tr:Stop(0) end)
		mimicTracks[id] = nil
	end
	for id, anim in pairs(mimicAnimObjs) do
		if anim and anim.Parent then anim:Destroy() end
		mimicAnimObjs[id] = nil
	end
end

local function StopMimic(skipRestore)
	if mimicSteppedConn then mimicSteppedConn:Disconnect() mimicSteppedConn = nil end
	if mimicLoopConn then mimicLoopConn:Disconnect() mimicLoopConn = nil end
	ClearMimicTracks()
	ManageVoidPlatform(false)
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

StopCallbacks.Mimic = StopMimic

local function StartMimic()
	local tHrp = GetValidTargetHRP(TrollEngine.Target)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not tHrp or not hrp or not hum then
		ForceTurnOffMode("Mimic", "Select a valid alive target first!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	SnapshotCharProps(char)
	ManageVoidPlatform(true)

	local isMirror = (mimicMode == "True Mirror (Client Visual)")
	hum.AutoRotate = false
	hum.PlatformStand = isMirror
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.Massless = true
		end
	end

	if isMirror then
		PauseAnimate(char, true)
		mimicSteppedConn = RunService.Stepped:Connect(function()
			local curChar = LP.Character
			local _, tChar = GetValidTargetHRP(TrollEngine.Target)
			if not curChar or not tChar then return end

			local targetMotors = {}
			for _, d in ipairs(tChar:GetDescendants()) do
				if d:IsA("Motor6D") then
					targetMotors[d.Name] = d.Transform
				end
			end

			for _, d in ipairs(curChar:GetDescendants()) do
				if d:IsA("BasePart") then d.CanCollide = false end
				if d:IsA("Motor6D") then
					local mappedName = MirrorJointSwap[d.Name] or d.Name
					local tCF = targetMotors[mappedName]
					if tCF then
						d.Transform = MirrorTransformCF(tCF)
					end
				end
			end
		end)
	end

	mimicLoopConn = RunService.Heartbeat:Connect(function()
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		local curTHrp, curTChar, curTHum = GetValidTargetHRP(TrollEngine.Target)

		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode("Mimic")
			return
		end
		if not curTHrp then
			ForceTurnOffMode("Mimic", "Mimic stopped: target left or died.")
			return
		end

		curHrp.AssemblyLinearVelocity = Vector3.zero
		curHrp.AssemblyAngularVelocity = Vector3.zero

		if mimicDistance == 0 then
			curHrp.CFrame = curTHrp.CFrame
		else
			local offsetPos = (curTHrp.CFrame * CFrame.new(0, 0, -mimicDistance)).Position
			if isMirror then
				curHrp.CFrame = CFrame.lookAt(offsetPos, Vector3.new(curTHrp.Position.X, offsetPos.Y, curTHrp.Position.Z))
			else
				curHrp.CFrame = CFrame.new(offsetPos) * curTHrp.CFrame.Rotation
			end
		end

		if TrollEngine.VoidPart then
			TrollEngine.VoidPart.CFrame = CFrame.new(curHrp.Position - Vector3.new(0, 3.5, 0))
		end

		if not isMirror then
			-- Replicated Clone Mode via Animator tracks
			local myAnim = curHum:FindFirstChildOfClass("Animator")
			local tAnim = curTHum and curTHum:FindFirstChildOfClass("Animator")
			if myAnim and tAnim then
				local playing = tAnim:GetPlayingAnimationTracks()
				local activeIds = {}
				for _, tTrack in ipairs(playing) do
					local anim = tTrack.Animation
					local id = anim and anim.AnimationId
					if id and id ~= "" then
						activeIds[id] = true
						local myTrack = mimicTracks[id]
						if not myTrack then
							local newAnim = Instance.new("Animation")
							newAnim.AnimationId = id
							mimicAnimObjs[id] = newAnim
							local okLoad, loaded = pcall(myAnim.LoadAnimation, myAnim, newAnim)
							if okLoad and loaded then
								myTrack = loaded
								mimicTracks[id] = myTrack
								myTrack:Play(0.05)
							end
						end
						if myTrack then
							pcall(function()
								myTrack.TimePosition = tTrack.TimePosition
								myTrack:AdjustSpeed(tTrack.Speed)
								myTrack:AdjustWeight(tTrack.WeightCurrent)
							end)
						end
					end
				end
				for id, tr in pairs(mimicTracks) do
					if not activeIds[id] then
						pcall(function() tr:Stop(0.1) end)
						mimicTracks[id] = nil
						if mimicAnimObjs[id] then mimicAnimObjs[id]:Destroy() mimicAnimObjs[id] = nil end
					end
				end
			end
		end
	end)
end

-- [ 8. UPGRADED HEAD-SITTER / SHOULDER PET ]
local headSitPreset = "Head" -- "Head" | "Left Shoulder" | "Right Shoulder" | "Back"
local headSitFlap = true
local headSitSteppedConn = nil
local headSitLoopConn = nil
local headSitTargetOrigCols = {}

local function RestoreHeadSitTargetCols()
	for part, orig in pairs(headSitTargetOrigCols) do
		if part and part.Parent then
			part.CanCollide = orig.CanCollide
			part.CanTouch = orig.CanTouch
		end
	end
	table.clear(headSitTargetOrigCols)
end

local function StopHeadSit(skipRestore)
	if headSitSteppedConn then headSitSteppedConn:Disconnect() headSitSteppedConn = nil end
	if headSitLoopConn then headSitLoopConn:Disconnect() headSitLoopConn = nil end
	RestoreHeadSitTargetCols()
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

StopCallbacks.HeadSit = StopHeadSit

local function StartHeadSit()
	local tHrp = GetValidTargetHRP(TrollEngine.Target)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not tHrp or not hrp or not hum then
		ForceTurnOffMode("HeadSit", "Select a valid alive target first!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	SnapshotCharProps(char)
	SaveAndClearMotors(char)

	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") then d.Massless = true end
	end

	headSitSteppedConn = RunService.Stepped:Connect(function()
		local curChar = LP.Character
		if curChar then
			for _, p in ipairs(curChar:GetDescendants()) do
				if p:IsA("BasePart") then
					p.CanCollide = false
					p.CanTouch = false
					p.CanQuery = false
				end
			end
		end
		local _, curTChar = GetValidTargetHRP(TrollEngine.Target)
		if curTChar then
			for _, p in ipairs(curTChar:GetDescendants()) do
				if p:IsA("BasePart") then
					if not headSitTargetOrigCols[p] then
						headSitTargetOrigCols[p] = { CanCollide = p.CanCollide, CanTouch = p.CanTouch }
					end
					p.CanCollide = false
					p.CanTouch = false
				end
			end
		end
	end)

	local attachOffsets = {
		["Head"]           = CFrame.new(0, 1.65, 0.1),
		["Left Shoulder"]  = CFrame.new(-1.6, 1.35, 0.25),
		["Right Shoulder"] = CFrame.new(1.6, 1.35, 0.25),
		["Back"]           = CFrame.new(0, 0.5, 1.35),
	}

	headSitLoopConn = RunService.Heartbeat:Connect(function()
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		local curTHrp, curTChar = GetValidTargetHRP(TrollEngine.Target)

		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode("HeadSit")
			return
		end
		if not curTHrp then
			ForceTurnOffMode("HeadSit", "Head-Sitter stopped: target left or died.")
			return
		end

		curHrp.AssemblyLinearVelocity = Vector3.zero
		curHrp.AssemblyAngularVelocity = Vector3.zero
		if curHum:GetState() == Enum.HumanoidStateType.Freefall then
			curHum:ChangeState(Enum.HumanoidStateType.RunningNoPhysics)
		end

		local tHead = curTChar and curTChar:FindFirstChild("Head")
		local anchorPart = (headSitPreset == "Head" and tHead) or curTHrp
		local offset = attachOffsets[headSitPreset] or attachOffsets["Head"]
		curHrp.CFrame = anchorPart.CFrame * offset

		if not curHum.Sit then curHum.Sit = true end

		if headSitFlap then
			local flap = math.sin(os.clock() * 12) * 0.7
			for motor, origC0 in pairs(savedMotorC0) do
				if motor and motor.Parent and (motor.Name:find("Shoulder") or motor.Name:find("Arm")) then
					local isLeft = motor.Name:find("Left")
					motor.C0 = origC0 * CFrame.Angles(0, 0, isLeft and (math.rad(80) + flap) or (-math.rad(80) - flap))
				end
			end
		end
	end)
end

-- [ 9. UPGRADED ORBIT / FIGURE-8 & UNDERGROUND PEEK ]
local orbitSpeed = 5
local orbitDistance = 5
local orbitHeight = 0
local orbitShape = "Circle" -- "Circle" | "Figure-8"
local orbitConn = nil

local function StopOrbit(skipRestore)
	if orbitConn then orbitConn:Disconnect() orbitConn = nil end
	ManageVoidPlatform(false)
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

StopCallbacks.Orbit = StopOrbit

local function StartOrbit()
	local tHrp = GetValidTargetHRP(TrollEngine.Target)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not tHrp or not hrp then
		ForceTurnOffMode("Orbit", "Select a valid alive target first!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	SnapshotCharProps(char)
	ManageVoidPlatform(true)
	local angle = 0

	orbitConn = RunService.Heartbeat:Connect(function(dt)
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		local curTHrp = GetValidTargetHRP(TrollEngine.Target)

		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode("Orbit")
			return
		end
		if not curTHrp then
			ForceTurnOffMode("Orbit", "Orbit stopped: target left or died.")
			return
		end

		if curHum:GetState() == Enum.HumanoidStateType.Freefall then
			curHum:ChangeState(Enum.HumanoidStateType.RunningNoPhysics)
		end

		angle += dt * orbitSpeed * 1.4
		local pos
		if orbitShape == "Figure-8" then
			local x = math.sin(angle) * orbitDistance
			local z = math.sin(angle * 2) * (orbitDistance * 0.6)
			pos = curTHrp.Position + Vector3.new(x, orbitHeight, z)
		else
			pos = curTHrp.Position + Vector3.new(math.cos(angle) * orbitDistance, orbitHeight, math.sin(angle) * orbitDistance)
		end

		curHrp.AssemblyLinearVelocity = Vector3.zero
		curHrp.AssemblyAngularVelocity = Vector3.zero
		curHrp.CFrame = CFrame.lookAt(pos, Vector3.new(curTHrp.Position.X, pos.Y, curTHrp.Position.Z))

		if TrollEngine.VoidPart then
			TrollEngine.VoidPart.CFrame = CFrame.new(curHrp.Position - Vector3.new(0, 3.5, 0))
		end
	end)
end

-- Underground / Floor-Peek Stalker
local undergroundDepth = 5.5
local undergroundConn = nil

local function StopUnderground(skipRestore)
	if undergroundConn then undergroundConn:Disconnect() undergroundConn = nil end
	ManageVoidPlatform(false)
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

StopCallbacks.Underground = StopUnderground

local function StartUnderground()
	local tHrp = GetValidTargetHRP(TrollEngine.Target)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not tHrp or not hrp or not hum then
		ForceTurnOffMode("Underground", "Select a valid alive target first!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	SnapshotCharProps(char)
	ManageVoidPlatform(true)
	hum.PlatformStand = true

	undergroundConn = RunService.PreSimulation:Connect(function()
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		local curTHrp = GetValidTargetHRP(TrollEngine.Target)

		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode("Underground")
			return
		end
		if not curTHrp then
			ForceTurnOffMode("Underground", "Underground Stalker stopped: target left or died.")
			return
		end

		for _, d in ipairs(curChar:GetDescendants()) do
			if d:IsA("BasePart") then d.CanCollide = false end
		end

		local targetPos = curTHrp.Position - Vector3.new(0, undergroundDepth, 0)
		curHrp.AssemblyLinearVelocity = Vector3.zero
		curHrp.AssemblyAngularVelocity = Vector3.zero
		curHrp.CFrame = CFrame.new(targetPos) * curTHrp.CFrame.Rotation

		if TrollEngine.VoidPart then
			TrollEngine.VoidPart.CFrame = CFrame.new(curHrp.Position - Vector3.new(0, 3.5, 0))
		end
	end)
end

-- [ 10. MOVEMENT & REPLICATION FUN (SPINBOT, UPSIDE-DOWN, FAKE-LAG, AIR-WALK) ]
local spinbotActive = false
local spinbotSpeed = 25
local spinbotConn = nil

local function StopSpinbot()
	spinbotActive = false
	if spinbotConn then spinbotConn:Disconnect() spinbotConn = nil end
	local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
	if hum and activePrimaryMode == nil then
		hum.AutoRotate = true
	end
end

local function StartSpinbot()
	StopSpinbot()
	spinbotActive = true
	local spinYaw = 0
	spinbotConn = RunService.Heartbeat:Connect(function(dt)
		if not spinbotActive then return end
		local char = LP.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not hrp or not hum or hum.Health <= 0 then return end
		if activePrimaryMode ~= nil then return end

		hum.AutoRotate = false
		spinYaw += dt * spinbotSpeed
		hrp.CFrame = CFrame.new(hrp.Position) * CFrame.Angles(0, spinYaw, 0)
	end)
end

-- Upside-Down Walk (Replicated 180-deg flip with MoveDirection ground-walk & steady camera)
local upsideDownSpeed = 22
local upsideDownConn = nil

local function StopUpsideDown(skipRestore)
	if upsideDownConn then upsideDownConn:Disconnect() upsideDownConn = nil end
	if not skipRestore then
		SafeRestoreCharacter({ recoverPosition = true })
	end
end

StopCallbacks.UpsideDown = StopUpsideDown

local function StartUpsideDown()
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum then
		ForceTurnOffMode("UpsideDown", "Character not ready!")
		return
	end

	lastSafeCFrame = hrp.CFrame
	SnapshotCharProps(char)
	hum.PlatformStand = true
	hum.AutoRotate = false

	upsideDownConn = RunService.PreSimulation:Connect(function()
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		if not curChar or not curHrp or not curHum or curHum.Health <= 0 then
			ForceTurnOffMode("UpsideDown")
			return
		end

		curHum.PlatformStand = true
		curHum.AutoRotate = false

		local moveDir = curHum.MoveDirection
		local cam = workspace.CurrentCamera
		local _, camYaw, _ = (cam and cam.CFrame or curHrp.CFrame):ToEulerAnglesYXZ()

		local rayP = RaycastParams.new()
		rayP.FilterType = Enum.RaycastFilterType.Exclude
		rayP.RespectCanCollide = true
		rayP.FilterDescendantsInstances = { curChar }
		local floorHit = workspace:Raycast(curHrp.Position, Vector3.new(0, -10, 0), rayP)

		local curVel = curHrp.AssemblyLinearVelocity
		local vy = curVel.Y
		if floorHit then
			local desiredY = floorHit.Position.Y + (curHum.HipHeight + curHrp.Size.Y * 0.5)
			local errY = desiredY - curHrp.Position.Y
			vy = math.clamp(errY * 18, -30, 30)
			if curHum.Jump then vy = 48 end
		end

		curHrp.AssemblyLinearVelocity = Vector3.new(moveDir.X * upsideDownSpeed, vy, moveDir.Z * upsideDownSpeed)
		curHrp.AssemblyAngularVelocity = Vector3.zero
		curHrp.CFrame = CFrame.new(curHrp.Position) * CFrame.Angles(0, camYaw, math.pi)
	end)
end

-- Reworked Fake-Lag ("Blink Walk")
local lagFakeActive = false
local lagInterval = 0.2
local lagFloat = 0
local lagThread = nil

local function StopFakeLag()
	lagFakeActive = false
	if lagThread then
		pcall(task.cancel, lagThread)
		lagThread = nil
	end
	local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
	if hrp then hrp.Anchored = false end
end

local function StartFakeLag()
	StopFakeLag()
	lagFakeActive = true
	lagThread = task.spawn(function()
		while lagFakeActive do
			local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
			if hrp then
				local startCF = hrp.CFrame
				task.wait(lagInterval)
				if not lagFakeActive then break end
				hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
				if hrp then
					hrp.Anchored = true
					if lagFloat ~= 0 then
						hrp.CFrame = startCF * CFrame.new(0, lagFloat, 0)
					end
					task.wait(0.1)
					if hrp and hrp.Parent then
						hrp.Anchored = false
					end
				end
			else
				RunService.Heartbeat:Wait()
			end
		end
	end)
end

-- Mobile-Friendly Air-Walk (Invisible Sky Floor)
local airWalkActive = false
local airWalkPart = nil
local airWalkConn = nil
local airWalkY = nil
local airWalkVertInput = 0 -- -1 | 0 | 1

local function StopAirWalk()
	airWalkActive = false
	airWalkVertInput = 0
	if airWalkConn then airWalkConn:Disconnect() airWalkConn = nil end
	if airWalkPart then airWalkPart:Destroy() airWalkPart = nil end
	airWalkY = nil
	if UpdateFloatingControlsVisibility then UpdateFloatingControlsVisibility() end
end

local function StartAirWalk()
	StopAirWalk()
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum then
		Notify("Air-Walk", "Character not ready!", 2.5)
		return
	end

	airWalkActive = true
	local footOffset = hum.HipHeight + (hrp.Size.Y * 0.5) + 0.55
	airWalkY = hrp.Position.Y - footOffset

	local p = Instance.new("Part")
	p.Name = "EliteAirWalkFloor"
	p.Size = Vector3.new(14, 1, 14)
	p.Anchored = true
	p.CanCollide = true
	p.Material = Enum.Material.ForceField
	p.Color = Color3.fromRGB(90, 210, 255)
	p.Transparency = TrollEngine.PlatformTransparency
	p.CFrame = CFrame.new(hrp.Position.X, airWalkY, hrp.Position.Z)
	p.Parent = workspace
	airWalkPart = p

	airWalkConn = RunService.PreSimulation:Connect(function(dt)
		if not airWalkActive or not airWalkPart then return end
		local curChar = LP.Character
		local curHrp = curChar and curChar:FindFirstChild("HumanoidRootPart")
		local curHum = curChar and curChar:FindFirstChildOfClass("Humanoid")
		if not curHrp or not curHum or curHum.Health <= 0 then return end

		local fOff = curHum.HipHeight + (curHrp.Size.Y * 0.5) + 0.55
		local upKey = UIS:IsKeyDown(Enum.KeyCode.E) and 1 or 0
		local downKey = (UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.Q)) and 1 or 0
		local axis = math.clamp((upKey - downKey) + airWalkVertInput, -1, 1)

		if axis ~= 0 then
			airWalkY += axis * 24 * dt
		elseif curHum.Jump and (curHrp.Position.Y - fOff) > airWalkY then
			-- Track upward when jumping so you climb naturally on PC & Mobile
			airWalkY = curHrp.Position.Y - fOff
		end

		airWalkPart.CFrame = CFrame.new(curHrp.Position.X, airWalkY, curHrp.Position.Z)
	end)

	if UpdateFloatingControlsVisibility then UpdateFloatingControlsVisibility() end
end

-- [ 11. MOBILE-FRIENDLY FLOATING ALTITUDE / ACTION BAR ]
local FloatingHudGui = nil
local FloatingBar = nil
local hudConns = {}
local hudBtnLaunch, hudBtnBrake = nil, nil

local function DestroyFloatingHud()
	for _, c in ipairs(hudConns) do c:Disconnect() end
	table.clear(hudConns)
	if FloatingHudGui then FloatingHudGui:Destroy() FloatingHudGui = nil end
	FloatingBar = nil
	hudBtnLaunch = nil
	hudBtnBrake = nil
end

UpdateFloatingControlsVisibility = function()
	local needHud = bridgeActive or bulldozerActive or airWalkActive
	if needHud and not FloatingHudGui then
		local sg = Instance.new("ScreenGui")
		sg.Name = "EliteTrollFloatHUD"
		sg.ResetOnSpawn = false
		sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		pcall(function() sg.Parent = GetGuiParent() end)
		if not sg.Parent then sg.Parent = LP:WaitForChild("PlayerGui") end
		FloatingHudGui = sg

		local bar = Instance.new("Frame")
		bar.Size = UDim2.fromOffset(278, 40)
		bar.Position = UDim2.new(0.5, 0, 1, -110)
		bar.AnchorPoint = Vector2.new(0.5, 0.5)
		bar.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
		bar.BackgroundTransparency = 0.15
		bar.Parent = sg
		FloatingBar = bar
		Instance.new("UICorner", bar).CornerRadius = UDim.new(0, 10)
		local st = Instance.new("UIStroke", bar)
		st.Color = Color3.fromRGB(90, 150, 255)
		st.Transparency = 0.4

		local layout = Instance.new("UIListLayout", bar)
		layout.FillDirection = Enum.FillDirection.Horizontal
		layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		layout.VerticalAlignment = Enum.VerticalAlignment.Center
		layout.Padding = UDim.new(0, 6)

		local grip = Instance.new("TextLabel")
		grip.Size = UDim2.fromOffset(18, 30)
		grip.BackgroundTransparency = 1
		grip.Text = "⋮"
		grip.TextColor3 = Color3.fromRGB(170, 180, 200)
		grip.Font = Enum.Font.GothamBold
		grip.TextSize = 16
		grip.Active = true
		grip.Parent = bar

		local dragging, dragStart, startPos = false, nil, nil
		table.insert(hudConns, grip.InputBegan:Connect(function(inp)
			if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
				dragging = true dragStart = inp.Position startPos = bar.Position
			end
		end))
		table.insert(hudConns, UIS.InputChanged:Connect(function(inp)
			if dragging and (inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseMovement) then
				local d = inp.Position - dragStart
				bar.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
			end
		end))
		table.insert(hudConns, UIS.InputEnded:Connect(function(inp)
			if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
				dragging = false
			end
		end))

		local function holdBtn(txt, w, col, onState)
			local b = Instance.new("TextButton")
			b.Size = UDim2.fromOffset(w, 28)
			b.BackgroundColor3 = col
			b.Text = txt
			b.TextColor3 = Color3.new(1, 1, 1)
			b.Font = Enum.Font.GothamBold
			b.TextSize = 11
			b.Parent = bar
			Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
			table.insert(hudConns, b.InputBegan:Connect(function(inp)
				if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
					onState(true)
				end
			end))
			table.insert(hudConns, b.InputEnded:Connect(function(inp)
				if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
					onState(false)
				end
			end))
			return b
		end

		holdBtn("▲ UP", 56, Color3.fromRGB(45, 115, 200), function(down)
			if bridgeActive or bulldozerActive then bridgeVertInput = down and 1 or 0 end
			if airWalkActive then airWalkVertInput = down and 1 or 0 end
		end)
		holdBtn("▼ DOWN", 64, Color3.fromRGB(45, 115, 200), function(down)
			if bridgeActive or bulldozerActive then bridgeVertInput = down and -1 or 0 end
			if airWalkActive then airWalkVertInput = down and -1 or 0 end
		end)

		local brakeB = Instance.new("TextButton")
		brakeB.Size = UDim2.fromOffset(56, 28)
		brakeB.BackgroundColor3 = bridgeBrake and Color3.fromRGB(50, 165, 95) or Color3.fromRGB(55, 60, 72)
		brakeB.Text = "BRAKE"
		brakeB.TextColor3 = Color3.new(1, 1, 1)
		brakeB.Font = Enum.Font.GothamBold
		brakeB.TextSize = 10
		brakeB.Parent = bar
		Instance.new("UICorner", brakeB).CornerRadius = UDim.new(0, 6)
		brakeB.MouseButton1Click:Connect(function()
			bridgeBrake = not bridgeBrake
			brakeB.BackgroundColor3 = bridgeBrake and Color3.fromRGB(50, 165, 95) or Color3.fromRGB(55, 60, 72)
		end)
		hudBtnBrake = brakeB

		local launchB = Instance.new("TextButton")
		launchB.Size = UDim2.fromOffset(58, 28)
		launchB.BackgroundColor3 = Color3.fromRGB(195, 70, 55)
		launchB.Text = "LAUNCH"
		launchB.TextColor3 = Color3.new(1, 1, 1)
		launchB.Font = Enum.Font.GothamBold
		launchB.TextSize = 10
		launchB.Parent = bar
		Instance.new("UICorner", launchB).CornerRadius = UDim.new(0, 6)
		launchB.MouseButton1Click:Connect(TriggerBridgeTrampoline)
		hudBtnLaunch = launchB
	elseif not needHud and FloatingHudGui then
		DestroyFloatingHud()
	end

	if FloatingBar and hudBtnLaunch and hudBtnBrake then
		local isBridge = bridgeActive or bulldozerActive
		hudBtnLaunch.Visible = isBridge
		hudBtnBrake.Visible = isBridge
		FloatingBar.Size = isBridge and UDim2.fromOffset(278, 40) or UDim2.fromOffset(156, 40)
	end
end

-- Keybinds: [H] Hover Brake | [G] Bridge Trampoline
table.insert(globalConns, UIS.InputBegan:Connect(function(input)
	if UIS:GetFocusedTextBox() then return end
	if input.KeyCode == Enum.KeyCode.H and bridgeActive then
		bridgeBrake = not bridgeBrake
		if hudBtnBrake then
			hudBtnBrake.BackgroundColor3 = bridgeBrake and Color3.fromRGB(50, 165, 95) or Color3.fromRGB(55, 60, 72)
		end
		Notify("Flying Bridge", "Hover Brake: " .. (bridgeBrake and "ON" or "OFF"), 1.5)
	elseif input.KeyCode == Enum.KeyCode.G and bridgeActive then
		TriggerBridgeTrampoline()
	end
end))

-- [ 12. UI CONSTRUCTION ]
Tab:CreateSection("Flying Bridge (Multi-Rider)")
Tab:CreateParagraph({
	Title = "⚠️ Bridge Notes",
	Content = "Requires Player Collisions ENABLED. Uses wide splayed-limb R6/R15 pose + smooth velocity ramp to carry multiple riders. Keys: Space/E Up, Ctrl/Q Down, H Brake, G Trampoline.",
})

ModeToggles.Bridge = Tab:CreateToggle({
	Name = "Elite Flying Bridge",
	CurrentValue = false,
	Flag = "EliteFlyingBridge_Combined",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Bridge")
			StartBridgeEngine(false)
			Log("Elite Flying Bridge Engaged (Multi-Rider Mode)", "success")
		elseif activePrimaryMode == "Bridge" then
			SetPrimaryMode(nil)
			Log("Elite Flying Bridge Disengaged", "info")
		end
	end,
})

ModeToggles.Bulldozer = Tab:CreateToggle({
	Name = "Bulldozer Crowd Scoop",
	CurrentValue = false,
	Flag = "T_Bulldozer",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Bulldozer")
			StartBridgeEngine(true)
			Log("Bulldozer Scoop Active", "success")
		elseif activePrimaryMode == "Bulldozer" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateToggle({
	Name = "Bridge Hover Brake (Key: H)",
	CurrentValue = false,
	Flag = "T_BridgeBrake",
	Callback = function(V)
		bridgeBrake = V
		if hudBtnBrake then
			hudBtnBrake.BackgroundColor3 = V and Color3.fromRGB(50, 165, 95) or Color3.fromRGB(55, 60, 72)
		end
	end,
})

Tab:CreateButton({
	Name = "Human Trampoline Launch (Key: G)",
	Callback = TriggerBridgeTrampoline,
})

Tab:CreateSlider({
	Name = "Bridge Flying Speed",
	Range = { 2, 40 },
	Increment = 1,
	Suffix = "SPS",
	CurrentValue = 12,
	Flag = "BridgeSpeed_Slider",
	Callback = function(V) _G.EliteFlySpeed = V end,
})

Tab:CreateSection("Position The Bridge")

Tab:CreateButton({
	Name = "UP (one stud smooth)",
	Callback = function() SmoothBridgeNudge(1) end,
})

Tab:CreateButton({
	Name = "DOWN (one stud smooth)",
	Callback = function() SmoothBridgeNudge(-1) end,
})

Tab:CreateToggle({
	Name = "Continuous UP",
	CurrentValue = false,
	Flag = "ContUp",
	Callback = function(V) bridgeVertInput = V and 1 or 0 end,
})

Tab:CreateToggle({
	Name = "Continuous DOWN",
	CurrentValue = false,
	Flag = "ContDown",
	Callback = function(V) bridgeVertInput = V and -1 or 0 end,
})

Tab:CreateSection("Elite Fun / Target")

TargetDropdown = Tab:CreateDropdown({
	Name = "Target:",
	Options = { "Loading..." },
	CurrentOption = {},
	MultipleOptions = false,
	Flag = "T_TargetDrop",
	Callback = function(Option)
		if isSyncingDropdown then return end
		local chosen = (type(Option) == "table" and Option[1]) or Option
		if type(chosen) ~= "string" then return end
		local uname = chosen:match("%(@([%w_]+)%)%s*$") or chosen:match("@([%w_]+)")
		if uname then
			TrollEngine.Target = Players:FindFirstChild(uname)
			Log("Troll Target: " .. uname, "success")
		end
	end,
})

Tab:CreateInput({
	Name = "Search Target",
	PlaceholderText = "Partial username or display name...",
	RemoveTextAfterFocusLost = false,
	Callback = function(Text)
		local q = string.lower((Text or ""):match("^%s*(.-)%s*$") or "")
		if q == "" then return end
		for _, p in ipairs(Players:GetPlayers()) do
			if p ~= LP and (string.find(string.lower(p.Name), q, 1, true) or string.find(string.lower(p.DisplayName), q, 1, true)) then
				TrollEngine.Target = p
				RefreshTargetDropdown(true)
				Log("Matched Target: " .. p.DisplayName .. " (@" .. p.Name .. ")", "success")
				return
			end
		end
		Log("No player matched: " .. Text, "warn")
	end,
})

Tab:CreateButton({
	Name = "Refresh List",
	Callback = function() RefreshTargetDropdown(false) end,
})

Tab:CreateSection("Collision-ON Fun (Marble & Cannon)")

Tab:CreateColorPicker({
	Name = "Marble Color",
	Color = Color3.fromRGB(0, 255, 255),
	Flag = "T_MarbleCol",
	Callback = function(V)
		marbleColor = V
		if marblePart then marblePart.Color = V end
	end,
})

ModeToggles.Marble = Tab:CreateToggle({
	Name = "Elite Marble (Sealed Roll + Shift Boost)",
	CurrentValue = false,
	Flag = "T_Marble",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Marble")
			StartMarble()
		elseif activePrimaryMode == "Marble" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateToggle({
	Name = "Marble Impact Fling (2nd Dimension)",
	CurrentValue = true,
	Flag = "T_MarbleFling",
	Callback = function(V) marbleFlingEnabled = V end,
})

Tab:CreateSlider({
	Name = "Marble Size",
	Range = { 6, 22 },
	Increment = 1,
	Suffix = "Studs",
	CurrentValue = 10,
	Flag = "T_MarbleSize",
	Callback = function(V)
		marbleSize = V
		if marblePart then marblePart.Size = Vector3.new(V, V, V) end
	end,
})

Tab:CreateSlider({
	Name = "Marble Roll Speed",
	Range = { 15, 120 },
	Increment = 5,
	Suffix = "SPS",
	CurrentValue = 38,
	Flag = "T_MarbleSpd",
	Callback = function(V) marbleSpeed = V end,
})

Tab:CreateSlider({
	Name = "Marble Fling Power",
	Range = { 100, 900 },
	Increment = 25,
	Suffix = "Power",
	CurrentValue = 350,
	Flag = "T_MarblePow",
	Callback = function(V) marbleFlingPower = V end,
})

Tab:CreateButton({
	Name = "Target Cannon Ram (Fall-Damage Safe)",
	Callback = ExecuteCannonRam,
})

Tab:CreateSlider({
	Name = "Cannon Ram Lead Prediction",
	Range = { 0, 0.6 },
	Increment = 0.05,
	Suffix = "s",
	CurrentValue = 0.25,
	Flag = "T_CannonLead",
	Callback = function(V) cannonLead = V end,
})

Tab:CreateSection("Collision-OFF Fun (Seat, Mimic, Stalkers)")

Tab:CreateParagraph({
	Title = "ℹ️ Mimic & Mirror Note",
	Content = "Replicated Clone syncs animations to everyone in the server. True Facing Mirror swaps Left/Right limbs locally (Motor6D.Transform is NotReplicated in Roblox).",
})

local SeatCatchToggle
SeatCatchToggle = Tab:CreateToggle({
	Name = "Dynamic Unanchored Seat Catcher",
	CurrentValue = false,
	Flag = "T_SeatCatch",
	Callback = function(Value)
		if Value then
			StartSeatCatcher(SeatCatchToggle)
		else
			StopSeatCatcher()
		end
	end,
})

Tab:CreateDropdown({
	Name = "Seat Catch Action",
	Options = { "BringToMe", "Launch2D", "HoldTarget" },
	CurrentOption = { "BringToMe" },
	MultipleOptions = false,
	Flag = "T_SeatAct",
	Callback = function(Option)
		seatCaptureMode = (type(Option) == "table" and Option[1]) or Option
	end,
})

Tab:CreateButton({
	Name = "Launch Captured Seat to 2nd Dimension",
	Callback = function()
		if capturedSeat and capturedSeat.Parent then
			LaunchSeatTo2D(capturedSeat)
			StopSeatCatcher()
			if SeatCatchToggle and SeatCatchToggle.Set then pcall(SeatCatchToggle.Set, SeatCatchToggle, false) end
		else
			Notify("Seat Catcher", "No seat currently captured!", 2)
		end
	end,
})

Tab:CreateDropdown({
	Name = "Mimic Mode",
	Options = { "True Mirror (Client Visual)", "Replicated Clone" },
	CurrentOption = { "True Mirror (Client Visual)" },
	MultipleOptions = false,
	Flag = "T_MimicMode",
	Callback = function(Option)
		mimicMode = (type(Option) == "table" and Option[1]) or Option
		if activePrimaryMode == "Mimic" then
			StopMimic(true)
			StartMimic()
		end
	end,
})

ModeToggles.Mimic = Tab:CreateToggle({
	Name = "Elite Mimic / Mirror",
	CurrentValue = false,
	Flag = "EliteMimic_Toggle",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Mimic")
			StartMimic()
		elseif activePrimaryMode == "Mimic" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateSlider({
	Name = "Mimic Distance Offset",
	Range = { -20, 20 },
	Increment = 1,
	Suffix = "Studs",
	CurrentValue = 6,
	Flag = "T_MimicDist",
	Callback = function(V) mimicDistance = V end,
})

Tab:CreateDropdown({
	Name = "Head-Sit / Pet Attach Preset",
	Options = { "Head", "Left Shoulder", "Right Shoulder", "Back" },
	CurrentOption = { "Head" },
	MultipleOptions = false,
	Flag = "T_HeadPreset",
	Callback = function(Option)
		headSitPreset = (type(Option) == "table" and Option[1]) or Option
	end,
})

ModeToggles.HeadSit = Tab:CreateToggle({
	Name = "Elite Head-Sitter / Shoulder Pet",
	CurrentValue = false,
	Flag = "HeadSitter_Toggle",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("HeadSit")
			StartHeadSit()
		elseif activePrimaryMode == "HeadSit" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateToggle({
	Name = "Pet Arm-Flap Animation",
	CurrentValue = true,
	Flag = "T_PetFlap",
	Callback = function(V) headSitFlap = V end,
})

Tab:CreateDropdown({
	Name = "Orbit Path Shape",
	Options = { "Circle", "Figure-8" },
	CurrentOption = { "Circle" },
	MultipleOptions = false,
	Flag = "T_OrbitShape",
	Callback = function(Option)
		orbitShape = (type(Option) == "table" and Option[1]) or Option
	end,
})

ModeToggles.Orbit = Tab:CreateToggle({
	Name = "Elite Orbit",
	CurrentValue = false,
	Flag = "T_Orbit",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Orbit")
			StartOrbit()
		elseif activePrimaryMode == "Orbit" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateSlider({
	Name = "Orbit Speed",
	Range = { 1, 20 },
	Increment = 1,
	CurrentValue = 5,
	Flag = "T_OrbSpd",
	Callback = function(V) orbitSpeed = V end,
})

Tab:CreateSlider({
	Name = "Orbit Distance",
	Range = { 2, 50 },
	Increment = 1,
	CurrentValue = 5,
	Flag = "T_OrbDist",
	Callback = function(V) orbitDistance = V end,
})

Tab:CreateSlider({
	Name = "Orbit Height",
	Range = { -15, 30 },
	Increment = 1,
	CurrentValue = 0,
	Flag = "T_OrbH",
	Callback = function(V) orbitHeight = V end,
})

ModeToggles.Underground = Tab:CreateToggle({
	Name = "Underground / Floor-Peek Stalker",
	CurrentValue = false,
	Flag = "T_Underground",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("Underground")
			StartUnderground()
		elseif activePrimaryMode == "Underground" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateSlider({
	Name = "Underground Peek Depth",
	Range = { 3, 12 },
	Increment = 0.5,
	Suffix = "Studs",
	CurrentValue = 5.5,
	Flag = "T_PeekDepth",
	Callback = function(V) undergroundDepth = V end,
})

Tab:CreateSection("Movement & Replication Fun")

Tab:CreateToggle({
	Name = "Spinbot (Steady Camera)",
	CurrentValue = false,
	Flag = "T_Spinbot",
	Callback = function(V)
		if V then StartSpinbot() else StopSpinbot() end
	end,
})

Tab:CreateSlider({
	Name = "Spinbot Speed",
	Range = { 5, 80 },
	Increment = 1,
	Suffix = "rad/s",
	CurrentValue = 25,
	Flag = "T_SpinSpd",
	Callback = function(V) spinbotSpeed = V end,
})

ModeToggles.UpsideDown = Tab:CreateToggle({
	Name = "Upside-Down Walk (Replicated)",
	CurrentValue = false,
	Flag = "T_UpsideDown",
	Callback = function(Value)
		if isSyncingToggles then return end
		if Value then
			SetPrimaryMode("UpsideDown")
			StartUpsideDown()
		elseif activePrimaryMode == "UpsideDown" then
			SetPrimaryMode(nil)
		end
	end,
})

Tab:CreateToggle({
	Name = "Elite Fake-Lag (Blink Walk)",
	CurrentValue = false,
	Flag = "T_FakeLag",
	Callback = function(V)
		if V then StartFakeLag() else StopFakeLag() end
	end,
})

Tab:CreateSlider({
	Name = "Lag Frequency (Seconds)",
	Range = { 0.1, 1 },
	Increment = 0.1,
	CurrentValue = 0.2,
	Flag = "T_LagFreq",
	Callback = function(V) lagInterval = V end,
})

Tab:CreateSlider({
	Name = "Lag Float Height",
	Range = { 0, 5 },
	Increment = 0.5,
	CurrentValue = 0,
	Flag = "T_LagFloat",
	Callback = function(V) lagFloat = V end,
})

Tab:CreateToggle({
	Name = "Air-Walk (Mobile + PC Sky Floor)",
	CurrentValue = false,
	Flag = "T_AirWalk",
	Callback = function(V)
		if V then StartAirWalk() else StopAirWalk() end
	end,
})

Tab:CreateSection("Safety Platform Settings")

Tab:CreateSlider({
	Name = "Platform Transparency",
	Range = { 0, 1 },
	Increment = 0.1,
	CurrentValue = 0.75,
	Flag = "T_PlatTrans",
	Callback = function(V)
		TrollEngine.PlatformTransparency = V
		if TrollEngine.VoidPart then TrollEngine.VoidPart.Transparency = V end
		if airWalkPart then airWalkPart.Transparency = V end
	end,
})

task.delay(0.8, function()
	RefreshTargetDropdown(true)
end)

-- [ 13. CLEANUP ON RELOAD ]
_G._EliteTrollCleanup = function()
	StopSeatCatcher()
	StopSpinbot()
	StopFakeLag()
	StopAirWalk()
	SetPrimaryMode(nil)
	DestroyFloatingHud()
	UpdateSafeTrackerState(false)

	for _, c in ipairs(globalConns) do
		if c then c:Disconnect() end
	end
	table.clear(globalConns)
end
