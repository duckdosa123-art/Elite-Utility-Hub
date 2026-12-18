-- Tool.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local CAS = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")
local CoreGui = game:GetService("CoreGui")
local LP = Players.LocalPlayer

local Tab = _G.ToolTab
if not Tab then return warn("Elite-Hub: ToolTab not found!") end

-- Clean up previous execution if reloaded
if type(_G._EliteToolCleanup) == "function" then
   pcall(_G._EliteToolCleanup)
end

local function Log(msg, level)
   if type(_G.EliteLog) == "function" then
      pcall(_G.EliteLog, msg, level)
   end
end

local function GetGuiParent()
   return (gethui and gethui()) or CoreGui
end

local function GetClipboardFn()
   return setclipboard or toclipboard or (Clipboard and Clipboard.set)
end

-- [ SHARED RAYCAST EXCLUSION FOLDER ]
local ToolFxFolder = Instance.new("Folder")
ToolFxFolder.Name = "EliteToolFX"
ToolFxFolder.Parent = workspace

-- [ STATES ]
_G.GrabDistance = 16
_G.GrabTransparency = 0.5
local _throwSpeed = 200
local _magnusPitchSpin = 0 -- +Backspin (lift), -Topspin (dip)
local _magnusYawSpin = 0   -- +Curve Right, -Curve Left
local _ignorePlayers = true
local _showTrajectory = true
local _mobileUseCrosshair = false

local _btoolsEnabled = false
local _inspectorEnabled = false
local _collideToolEnabled = false
local _clickTpEnabled = false
local _telekinesisEnabled = false
local _flashlightEnabled = false

local _flashRange = 80
local _flashBrightness = 3.5
local _flashAngle = 60
local _flashShadows = false
local _flashColor = Color3.fromRGB(255, 244, 214)

-- [ TAP / AIM RAYCAST HELPER (PC + MOBILE SAFE) ]
local lastTapPos = nil
local globalConns = {}

table.insert(globalConns, UIS.InputBegan:Connect(function(input, gpe)
   if not gpe and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1) then
      lastTapPos = Vector2.new(input.Position.X, input.Position.Y)
   end
end))

local function BuildRayParams()
   local params = RaycastParams.new()
   params.FilterType = Enum.RaycastFilterType.Exclude
   local filter = { ToolFxFolder }
   if LP.Character then
      table.insert(filter, LP.Character)
   end
   params.FilterDescendantsInstances = filter
   params.IgnoreWater = true
   return params
end

local function RaycastFromScreen(screenPos, maxDist)
   local cam = workspace.CurrentCamera
   if not cam then return nil end
   local unitRay = cam:ViewportPointToRay(screenPos.X, screenPos.Y)
   return workspace:Raycast(unitRay.Origin, unitRay.Direction * (maxDist or 1000), BuildRayParams())
end

local function GetAimHit(preferCenter, maxDist)
   local cam = workspace.CurrentCamera
   if not cam then return nil end
   local screenPos
   if preferCenter then
      screenPos = cam.ViewportSize * 0.5
   elseif UIS.TouchEnabled and lastTapPos then
      screenPos = lastTapPos
   else
      screenPos = UIS:GetMouseLocation()
   end
   return RaycastFromScreen(screenPos, maxDist)
end

-- [ 1. UNDO / RESTORE HISTORY SYSTEM ]
local editHistory = {}
local touchedPropOriginals = setmetatable({}, { __mode = "k" })

local function RecordOriginalProps(part)
   if not touchedPropOriginals[part] then
      touchedPropOriginals[part] = {
         Transparency = part.Transparency,
         CanCollide = part.CanCollide,
         CanQuery = part.CanQuery,
         CanTouch = part.CanTouch,
         Anchored = part.Anchored,
      }
   end
end

local function SoftDeletePart(part)
   if not (part and part:IsA("BasePart") and not part:IsA("Terrain")) then return end
   if LP.Character and part:IsDescendantOf(LP.Character) then
      Log("Blocked deleting your own character!", "warn")
      return
   end
   RecordOriginalProps(part)
   table.insert(editHistory, {
      kind = "hide",
      part = part,
      prev = {
         Transparency = part.Transparency,
         CanCollide = part.CanCollide,
         CanQuery = part.CanQuery,
         CanTouch = part.CanTouch,
      },
   })
   part.Transparency = 1
   part.CanCollide = false
   part.CanQuery = false
   part.CanTouch = false
   Log("Hidden (Undoable): " .. part.Name, "info")
end

local function UndoLastEdit()
   while #editHistory > 0 do
      local entry = table.remove(editHistory)
      local p = entry.part
      if p and p.Parent then
         if entry.kind == "clone" then
            p:Destroy()
            Log("Undid Clone: " .. p.Name, "info")
            return
         elseif entry.kind == "hide" or entry.kind == "prop" or entry.kind == "freeze" then
            for k, v in pairs(entry.prev) do
               pcall(function() p[k] = v end)
            end
            Log("Restored: " .. p.Name, "success")
            return
         end
      end
   end
   Log("Nothing left to undo", "warn")
end

local function RestoreAllEdits()
   local count = 0
   for i = #editHistory, 1, -1 do
      local entry = editHistory[i]
      local p = entry.part
      if p and p.Parent and entry.kind == "clone" then
         p:Destroy()
         count += 1
      end
   end
   for part, orig in pairs(touchedPropOriginals) do
      if part and part.Parent then
         for k, v in pairs(orig) do
            pcall(function() part[k] = v end)
         end
         count += 1
      end
   end
   table.clear(editHistory)
   table.clear(touchedPropOriginals)
   Log("Restored " .. count .. " modified/cloned parts", "success")
end

table.insert(globalConns, UIS.InputBegan:Connect(function(input, gpe)
   if gpe or UIS:GetFocusedTextBox() then return end
   if input.KeyCode == Enum.KeyCode.Z and (UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.RightControl)) then
      UndoLastEdit()
   end
end))

-- [ 2. HUMAN-ANATOMICAL MAGNETO ANIMATION ENGINE (R6 & R15, UNINTERRUPTIBLE + OUTRO) ]
local animState = "Idle"     -- "Idle" | "Grabbing" | "Outro"
local animOutroKind = "drop" -- "drop" | "throw"
local animBlend = 0
local animOutroTimer = 0
local animTime = 0
local animPreSimConn = nil
local animTargetWorldPos = nil

local function FindJointForPart(char, childName)
   for _, inst in ipairs(char:GetDescendants()) do
      if inst:IsA("Motor6D") and inst.Part1 and inst.Part1.Name == childName then
         return inst
      elseif inst:IsA("AnimationConstraint") and inst.Attachment1 and inst.Attachment1.Parent and inst.Attachment1.Parent.Name == childName then
         return inst
      end
   end
   return nil
end

local function RelToJointTransform(joint, torsoRot)
   if joint:IsA("Motor6D") then
      return joint.C0.Rotation:Inverse() * torsoRot * joint.C1.Rotation
   else
      local r0 = joint.Attachment0 and joint.Attachment0.CFrame.Rotation or CFrame.identity
      local r1 = joint.Attachment1 and joint.Attachment1.CFrame.Rotation or CFrame.identity
      return r0:Inverse() * torsoRot * r1
   end
end

local function ApplyJointBlend(joint, targetTorsoRot, alpha)
   if not joint then return end
   local targetT = RelToJointTransform(joint, targetTorsoRot)
   if alpha >= 0.999 then
      joint.Transform = targetT
   else
      joint.Transform = joint.Transform:Lerp(targetT, alpha)
   end
end

local function ApplyLocalJointBlend(joint, targetLocalRot, alpha)
   if not joint then return end
   if alpha >= 0.999 then
      joint.Transform = targetLocalRot
   else
      joint.Transform = joint.Transform:Lerp(targetLocalRot, alpha)
   end
end

local function StopMagnetoAnimImmediate()
   animState = "Idle"
   animBlend = 0
   animOutroTimer = 0
   if animPreSimConn then
      animPreSimConn:Disconnect()
      animPreSimConn = nil
   end
end

local function EnsureMagnetoAnimLoop()
   if animPreSimConn then return end
   animPreSimConn = RunService.PreSimulation:Connect(function(dt)
      local char = LP.Character
      local hum = char and char:FindFirstChildOfClass("Humanoid")
      if not char or not hum or hum.Health <= 0 then
         StopMagnetoAnimImmediate()
         return
      end

      animTime += dt

      if animState == "Grabbing" then
         animBlend = math.min(animBlend + dt / 0.28, 1)
      elseif animState == "Outro" then
         animOutroTimer += dt
         local totalDur = (animOutroKind == "throw") and 0.42 or 0.30
         if animOutroKind == "throw" then
            if animOutroTimer <= 0.16 then
               animBlend = 1
            else
               local tOut = math.clamp((animOutroTimer - 0.16) / 0.26, 0, 1)
               animBlend = 1 - tOut
            end
         else
            animBlend = math.max(1 - (animOutroTimer / totalDur), 0)
         end

         if animOutroTimer >= totalDur or animBlend <= 0.005 then
            StopMagnetoAnimImmediate()
            return
         end
      else
         StopMagnetoAnimImmediate()
         return
      end

      local isR15 = (hum.RigType == Enum.HumanoidRigType.R15)
      local torso = isR15 and char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso")
      if not torso then return end

      local pitchDeg, yawDeg = 0, 0
      if animTargetWorldPos then
         local rel = torso.CFrame:PointToObjectSpace(animTargetWorldPos)
         local flatDist = math.max(math.sqrt(rel.X * rel.X + rel.Z * rel.Z), 0.1)
         pitchDeg = math.clamp(math.deg(math.atan2(rel.Y, flatDist)), -40, 45)
         yawDeg = math.clamp(math.deg(math.atan2(-rel.X, math.max(-rel.Z, 0.5))), -40, 40)
      end

      local throwThrust = 0
      local dropRelax = 0
      if animState == "Outro" then
         if animOutroKind == "throw" then
            throwThrust = math.sin(math.clamp(animOutroTimer / 0.16, 0, 1) * math.pi * 0.5)
         else
            dropRelax = math.clamp(animOutroTimer / 0.30, 0, 1)
         end
      end

      -- Staged human easing: lift forward first, then fold inward toward temple
      local raiseProgress = math.clamp(animBlend * 1.35, 0, 1)
      local foldProgress = math.clamp((animBlend - 0.22) / 0.78, 0, 1)
      if animState == "Outro" then
         raiseProgress = animBlend
         foldProgress = animBlend * (1 - dropRelax * 0.5)
      end

      local waveA = math.sin(animTime * 2.4)
      local waveB = math.cos(animTime * 1.9)

      if isR15 then
         local jNeck = FindJointForPart(char, "Head")
         local jRS = FindJointForPart(char, "RightUpperArm")
         local jRE = FindJointForPart(char, "RightLowerArm")
         local jRW = FindJointForPart(char, "RightHand")
         local jLS = FindJointForPart(char, "LeftUpperArm")
         local jLE = FindJointForPart(char, "LeftLowerArm")
         local jLW = FindJointForPart(char, "LeftHand")

         local neckRot = CFrame.Angles(
            math.rad(math.clamp(pitchDeg * 0.45, -20, 22)),
            math.rad(math.clamp(yawDeg * 0.4, -25, 25)),
            math.rad(-6)
         )
         ApplyJointBlend(jNeck, neckRot, animBlend)

         -- Left Arm (anatomical R15): raise forward (110° X) & slightly out (-10° Z), roll (-25° Y), hinge elbow (100° X) to temple
         local templeLower = dropRelax * 35 + throwThrust * 18
         local lPitch = 110 - templeLower
         local lOut = -10
         local lRoll = -25 * foldProgress
         local leftUpperRot = CFrame.Angles(0, 0, math.rad(lOut))
            * CFrame.Angles(math.rad(lPitch), 0, 0)
            * CFrame.Angles(0, math.rad(lRoll), 0)
         local leftElbowRot = CFrame.Angles(math.rad(100 * foldProgress - templeLower * 0.5), 0, 0)
         local leftWristRot = CFrame.Angles(math.rad(12), math.rad(15 + waveB * 3), math.rad(-15))

         ApplyJointBlend(jLS, leftUpperRot, raiseProgress)
         ApplyLocalJointBlend(jLE, leftElbowRot, foldProgress)
         ApplyLocalJointBlend(jLW, leftWristRot, foldProgress)

         -- Right Arm: pointing forward to held part with smooth palm/wrist rotation
         local rPitch = 86 + pitchDeg - (dropRelax * 35) + (throwThrust * 12)
         local rYaw = yawDeg + waveB * 3
         local rightUpperRot = CFrame.Angles(0, math.rad(rYaw), 0)
            * CFrame.Angles(math.rad(rPitch), 0, math.rad(6))
         local rightElbowRot = CFrame.Angles(math.rad(16 * (1 - throwThrust)), 0, 0)
         local rightWristRot = CFrame.Angles(
            math.rad(52 + waveA * 10 - throwThrust * 20),
            math.rad(waveB * 16),
            math.rad(-10 + waveA * 14)
         )

         ApplyJointBlend(jRS, rightUpperRot, animBlend)
         ApplyLocalJointBlend(jRE, rightElbowRot, animBlend)
         ApplyLocalJointBlend(jRW, rightWristRot, animBlend)
      else
         -- R6 Rig: raise arm forward first (rx), then angle inward (ry) to temple cleanly outside torso
         local jNeck = FindJointForPart(char, "Head")
         local jRS = FindJointForPart(char, "Right Arm")
         local jLS = FindJointForPart(char, "Left Arm")

         local neckRot = CFrame.Angles(
            math.rad(math.clamp(pitchDeg * 0.45, -20, 22)),
            math.rad(math.clamp(yawDeg * 0.4, -25, 25)),
            math.rad(-6)
         )
         ApplyJointBlend(jNeck, neckRot, animBlend)

         local templeLower = dropRelax * 40 + throwThrust * 25
         local lPitch = 138 - templeLower
         local lInward = -50 * foldProgress
         local leftRot = CFrame.Angles(0, math.rad(lInward), 0)
            * CFrame.Angles(math.rad(lPitch), math.rad(waveB * 4), 0)
         ApplyJointBlend(jLS, leftRot, raiseProgress)

         local rPitch = 90 + pitchDeg - (dropRelax * 35) + (throwThrust * 10)
         local rightRot = CFrame.Angles(0, math.rad(yawDeg), 0)
            * CFrame.Angles(math.rad(rPitch), math.rad(waveA * 18), math.rad(waveB * 8))
         ApplyJointBlend(jRS, rightRot, animBlend)
      end
   end)
end

local function StartMagnetoHoldAnim(targetPos)
   animTargetWorldPos = targetPos
   animState = "Grabbing"
   animOutroTimer = 0
   EnsureMagnetoAnimLoop()
end

local function TriggerMagnetoOutro(kind, lastPos)
   if animState == "Idle" then return end
   if lastPos then animTargetWorldPos = lastPos end
   animOutroKind = kind or "drop"
   animOutroTimer = 0
   animState = "Outro"
   EnsureMagnetoAnimLoop()
end

-- [ 3. TELEKINESIS HUD + CAMERA ZOOM LOCK + NO-SELF-COLLISION + MAGNUS TRAJECTORY ]
local GravityGui = Instance.new("ScreenGui")
GravityGui.Name = "EliteGravGui"
GravityGui.Enabled = false
GravityGui.ResetOnSpawn = false
GravityGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function() GravityGui.Parent = GetGuiParent() end)
if not GravityGui.Parent then GravityGui.Parent = LP:WaitForChild("PlayerGui") end

local function CreateHudButton(name, size, pos, anchor, color)
   local btn = Instance.new("TextButton")
   btn.Name = name
   btn.Size = size
   btn.Position = pos
   btn.AnchorPoint = anchor
   btn.BackgroundColor3 = color
   btn.BackgroundTransparency = 0.12
   btn.Text = name
   btn.TextColor3 = Color3.new(1, 1, 1)
   btn.Font = Enum.Font.GothamBold
   btn.TextSize = 12
   btn.Parent = GravityGui
   Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 8)
   local st = Instance.new("UIStroke", btn)
   st.Color = Color3.new(1, 1, 1)
   st.Transparency = 0.75
   st.Thickness = 1
   return btn
end

local ThrowBtn  = CreateHudButton("THROW",  UDim2.fromOffset(74, 34), UDim2.new(0.5, -158, 0, 52), Vector2.new(0.5, 0), Color3.fromRGB(200, 50, 50))
local FreezeBtn = CreateHudButton("FREEZE", UDim2.fromOffset(74, 34), UDim2.new(0.5, -78,  0, 52), Vector2.new(0.5, 0), Color3.fromRGB(45, 115, 210))
local DropBtn   = CreateHudButton("DROP",   UDim2.fromOffset(74, 34), UDim2.new(0.5, 2,    0, 52), Vector2.new(0.5, 0), Color3.fromRGB(60, 62, 70))
local DistPlus  = CreateHudButton("D+",     UDim2.fromOffset(36, 34), UDim2.new(0.5, 64,   0, 52), Vector2.new(0.5, 0), Color3.fromRGB(35, 38, 45))
local DistMinus = CreateHudButton("D-",     UDim2.fromOffset(36, 34), UDim2.new(0.5, 104,  0, 52), Vector2.new(0.5, 0), Color3.fromRGB(35, 38, 45))
local VelPlus   = CreateHudButton("V+",     UDim2.fromOffset(36, 34), UDim2.new(0.5, 144,  0, 52), Vector2.new(0.5, 0), Color3.fromRGB(45, 38, 45))
local VelMinus  = CreateHudButton("V-",     UDim2.fromOffset(36, 34), UDim2.new(0.5, 184,  0, 52), Vector2.new(0.5, 0), Color3.fromRGB(45, 38, 45))

local AimModeBtn = CreateHudButton("AIM: TAP", UDim2.fromOffset(106, 28), UDim2.new(0.5, 0, 0, 92), Vector2.new(0.5, 0), Color3.fromRGB(30, 34, 42))
AimModeBtn.Visible = UIS.TouchEnabled

local StatusPill = Instance.new("TextLabel")
StatusPill.Size = UDim2.fromOffset(290, 24)
StatusPill.Position = UDim2.new(0.5, 0, 0, UIS.TouchEnabled and 124 or 92)
StatusPill.AnchorPoint = Vector2.new(0.5, 0)
StatusPill.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
StatusPill.BackgroundTransparency = 0.25
StatusPill.TextColor3 = Color3.fromRGB(225, 230, 240)
StatusPill.Font = Enum.Font.GothamMedium
StatusPill.TextSize = 11
StatusPill.Text = "Dist: 16 | Speed: 200"
StatusPill.Parent = GravityGui
Instance.new("UICorner", StatusPill).CornerRadius = UDim.new(0, 6)

-- Center Crosshair (only shown on Mobile when Aim Mode = Crosshair)
local Crosshair = Instance.new("Frame", GravityGui)
Crosshair.Size = UDim2.fromOffset(4, 4)
Crosshair.Position = UDim2.fromScale(0.5, 0.5)
Crosshair.AnchorPoint = Vector2.new(0.5, 0.5)
Crosshair.BackgroundColor3 = Color3.fromRGB(200, 50, 50)
Crosshair.BorderSizePixel = 0
Instance.new("UICorner", Crosshair).CornerRadius = UDim.new(1, 0)

local function MakeCHLine(w, h)
   local f = Instance.new("Frame", GravityGui)
   f.Size = UDim2.fromOffset(w, h)
   f.Position = UDim2.fromScale(0.5, 0.5)
   f.AnchorPoint = Vector2.new(0.5, 0.5)
   f.BackgroundColor3 = Color3.new(1, 1, 1)
   f.BackgroundTransparency = 0.2
   f.BorderSizePixel = 0
   return f
end
local CH_V = MakeCHLine(2, 20)
local CH_H = MakeCHLine(20, 2)

local function RefreshTeleHudState()
   local showCH = UIS.TouchEnabled and _mobileUseCrosshair
   Crosshair.Visible = showCH
   CH_V.Visible = showCH
   CH_H.Visible = showCH
   AimModeBtn.Text = _mobileUseCrosshair and "AIM: CROSSHAIR" or "AIM: TAP"
   StatusPill.Text = UIS.TouchEnabled
      and string.format("Dist: %d | Vel: %d", _G.GrabDistance, _throwSpeed)
      or string.format("Dist: %d (Shift+Scroll) | Vel: %d (Ctrl+Scroll)", _G.GrabDistance, _throwSpeed)
end
RefreshTeleHudState()

AimModeBtn.MouseButton1Click:Connect(function()
   _mobileUseCrosshair = not _mobileUseCrosshair
   RefreshTeleHudState()
end)

-- 3D Beam Trajectory Pool + Impact Marker
local TRAJ_STEPS = 38
local TRAJ_DT = 0.04
local DRAG_COEFF = 0.0012
local MAGNUS_COEFF = 0.025

local trajNodes = {}
local trajBeams = {}
local impactMarker = Instance.new("Part")
impactMarker.Name = "EliteTrajImpact"
impactMarker.Shape = Enum.PartType.Ball
impactMarker.Size = Vector3.new(1.4, 1.4, 1.4)
impactMarker.Material = Enum.Material.Neon
impactMarker.Color = Color3.fromRGB(255, 85, 85)
impactMarker.Transparency = 1
impactMarker.Anchored = true
impactMarker.CanCollide = false
impactMarker.CanQuery = false
impactMarker.CanTouch = false
impactMarker.Parent = ToolFxFolder

for i = 1, TRAJ_STEPS + 1 do
   local att = Instance.new("Attachment")
   att.Name = "TrajNode_" .. i
   att.Parent = workspace.Terrain
   trajNodes[i] = att
end

for i = 1, TRAJ_STEPS do
   local b = Instance.new("Beam")
   b.Name = "TrajBeam_" .. i
   b.Attachment0 = trajNodes[i]
   b.Attachment1 = trajNodes[i + 1]
   b.FaceCamera = true
   b.LightEmission = 1
   b.Width0 = 0.2
   b.Width1 = 0.2
   local t = (i - 1) / TRAJ_STEPS
   b.Color = ColorSequence.new(Color3.fromRGB(255, 90, 90):Lerp(Color3.fromRGB(255, 220, 90), t))
   b.Transparency = NumberSequence.new(0.15 + 0.65 * t)
   b.Enabled = false
   b.Parent = ToolFxFolder
   trajBeams[i] = b
end

local function HideTrajectory()
   for i = 1, TRAJ_STEPS do
      trajBeams[i].Enabled = false
   end
   impactMarker.Transparency = 1
end

local grabbing = false
local grabPart = nil
local grabAtt, alignPos, alignOri, grabHighlight
local grabHeartbeatConn, grabRmbConn
local grabOrigTrans = 0
local grabNoCollideList = {}
local lastSafeCharCF = nil

-- Camera Zoom Lock Helpers (only active while Shift or Ctrl is held during grab)
local zoomLocked = false
local savedMinZoom, savedMaxZoom = nil, nil

local function UnlockCameraZoom()
   if zoomLocked then
      if savedMinZoom ~= nil then LP.CameraMinZoomDistance = savedMinZoom end
      if savedMaxZoom ~= nil then LP.CameraMaxZoomDistance = savedMaxZoom end
      savedMinZoom = nil
      savedMaxZoom = nil
      zoomLocked = false
   end
end

local function LockCameraZoomToCurrent()
   local cam = workspace.CurrentCamera
   if not cam then return end
   if not zoomLocked then
      savedMinZoom = LP.CameraMinZoomDistance
      savedMaxZoom = LP.CameraMaxZoomDistance
      local curZoom = math.clamp((cam.CFrame.Position - cam.Focus.Position).Magnitude, 0.5, 400)
      LP.CameraMinZoomDistance = curZoom
      LP.CameraMaxZoomDistance = curZoom
      zoomLocked = true
   end
end

local function UnbindScrollAction()
   pcall(CAS.UnbindAction, CAS, "EliteTeleScrollLock")
   UnlockCameraZoom()
end

local function ClearNoCollideList(delaySec)
   local list = grabNoCollideList
   grabNoCollideList = {}
   if #list == 0 then return end
   local function wipe()
      for _, nc in ipairs(list) do
         if nc and nc.Parent then nc:Destroy() end
      end
   end
   if delaySec and delaySec > 0 then
      task.delay(delaySec, wipe)
   else
      wipe()
   end
end

local function AttachNoCollideWithCharacter(targetPart)
   ClearNoCollideList(0)
   local char = LP.Character
   if not char or not targetPart then return end

   local targetParts = { targetPart }
   local okConn, connected = pcall(targetPart.GetConnectedParts, targetPart, true)
   if okConn and type(connected) == "table" then
      for i = 1, math.min(#connected, 20) do
         local cp = connected[i]
         if cp ~= targetPart and cp:IsA("BasePart") then
            table.insert(targetParts, cp)
         end
      end
   end

   for _, charPart in ipairs(char:GetDescendants()) do
      if charPart:IsA("BasePart") then
         for _, tp in ipairs(targetParts) do
            local nc = Instance.new("NoCollisionConstraint")
            nc.Name = "EliteTeleNoCol"
            nc.Part0 = tp
            nc.Part1 = charPart
            nc.Parent = ToolFxFolder
            table.insert(grabNoCollideList, nc)
         end
      end
   end
end

local function GetLaunchOmega(part, cam)
   local camCF = cam.CFrame
   local spinVec = (camCF.RightVector * _magnusPitchSpin) + (camCF.UpVector * _magnusYawSpin)
   local partSpin = part and part.AssemblyAngularVelocity or Vector3.zero
   return partSpin + spinVec
end

local function UpdateTrajectoryPreview(part, cam)
   if not _showTrajectory or not part or not cam then
      HideTrajectory()
      return
   end

   local pos = part.Position
   local vel = cam.CFrame.LookVector * _throwSpeed
   local omega = GetLaunchOmega(part, cam)
   local gVec = Vector3.new(0, -workspace.Gravity, 0)
   local rayParams = BuildRayParams()
   local fList = rayParams.FilterDescendantsInstances
   table.insert(fList, part)
   rayParams.FilterDescendantsInstances = fList

   trajNodes[1].WorldPosition = pos
   local hitPos = nil
   local activeSegments = 0

   for i = 1, TRAJ_STEPS do
      local aDrag = -DRAG_COEFF * vel * vel.Magnitude
      local aMagnus = MAGNUS_COEFF * omega:Cross(vel)
      local accel = gVec + aDrag + aMagnus

      local nextVel = vel + accel * TRAJ_DT
      local avgVel = (vel + nextVel) * 0.5
      local disp = avgVel * TRAJ_DT

      local ray = workspace:Raycast(pos, disp, rayParams)
      if ray then
         pos = ray.Position
         hitPos = ray.Position
         trajNodes[i + 1].WorldPosition = pos
         trajBeams[i].Enabled = true
         activeSegments = i
         break
      end

      pos = pos + disp
      vel = nextVel
      trajNodes[i + 1].WorldPosition = pos
      trajBeams[i].Enabled = true
      activeSegments = i
   end

   for i = activeSegments + 1, TRAJ_STEPS do
      trajBeams[i].Enabled = false
   end

   if hitPos then
      impactMarker.Position = hitPos
      impactMarker.Transparency = 0.2
   else
      impactMarker.Transparency = 1
   end
end

local function ReleaseGrab(zeroVel, outroKind, keepNoCollideDelay)
   local lastPos = (grabPart and grabPart.Parent) and grabPart.Position or nil
   grabbing = false
   HideTrajectory()
   UnbindScrollAction()
   if grabHeartbeatConn then grabHeartbeatConn:Disconnect() grabHeartbeatConn = nil end
   if grabRmbConn then grabRmbConn:Disconnect() grabRmbConn = nil end

   if grabPart and grabPart.Parent then
      pcall(function()
         grabPart.Transparency = grabOrigTrans
         if zeroVel then
            grabPart.AssemblyLinearVelocity = Vector3.zero
            grabPart.AssemblyAngularVelocity = Vector3.zero
         end
      end)
   end

   if alignPos then alignPos:Destroy() alignPos = nil end
   if alignOri then alignOri:Destroy() alignOri = nil end
   if grabAtt then grabAtt:Destroy() grabAtt = nil end
   if grabHighlight then grabHighlight:Destroy() grabHighlight = nil end
   grabPart = nil

   ClearNoCollideList(keepNoCollideDelay or 0.25)

   if outroKind then
      TriggerMagnetoOutro(outroKind, lastPos)
   end
end

local function ApplyAeroForceAfterThrow(part, omega)
   if not (part and part.Parent) then return end
   local att = Instance.new("Attachment")
   att.Name = "EliteAeroAtt"
   att.Parent = part

   local vf = Instance.new("VectorForce")
   vf.Name = "EliteAeroForce"
   vf.Attachment0 = att
   vf.RelativeTo = Enum.ActuatorRelativeTo.World
   vf.ApplyAtCenterOfMass = true
   vf.Force = Vector3.zero
   vf.Parent = part

   local t0 = os.clock()
   local conn
   conn = RunService.Heartbeat:Connect(function()
      if not part or not part.Parent or part.Anchored or (os.clock() - t0) > 4.5 or part.AssemblyLinearVelocity.Magnitude < 2 then
         conn:Disconnect()
         if vf and vf.Parent then vf:Destroy() end
         if att and att.Parent then att:Destroy() end
         return
      end
      local v = part.AssemblyLinearVelocity
      local aDrag = -DRAG_COEFF * v * v.Magnitude
      local aMagnus = MAGNUS_COEFF * omega:Cross(v)
      vf.Force = part.AssemblyMass * (aDrag + aMagnus)
   end)
end

local function ThrowGrabbed()
   if not (grabbing and grabPart and grabPart.Parent) then return end
   local cam = workspace.CurrentCamera
   if not cam then return end

   local p = grabPart
   local v0 = cam.CFrame.LookVector * _throwSpeed
   local omega = GetLaunchOmega(p, cam)

   ReleaseGrab(false, "throw", 0.35)
   p.AssemblyLinearVelocity = v0
   p.AssemblyAngularVelocity = omega
   ApplyAeroForceAfterThrow(p, omega)
   Log(string.format("Launched %s (Speed: %d)", p.Name, _throwSpeed), "success")
end

local function FreezeGrabbed()
   if not (grabbing and grabPart and grabPart.Parent) then return end
   local p = grabPart
   RecordOriginalProps(p)
   table.insert(editHistory, {
      kind = "freeze",
      part = p,
      prev = { Anchored = p.Anchored },
   })
   ReleaseGrab(true, "drop", 0.1)
   p.Anchored = true
   Log("Froze in mid-air (Undoable): " .. p.Name, "info")
end

ThrowBtn.MouseButton1Click:Connect(ThrowGrabbed)
FreezeBtn.MouseButton1Click:Connect(FreezeGrabbed)
DropBtn.MouseButton1Click:Connect(function() ReleaseGrab(true, "drop", 0.25) end)
DistPlus.MouseButton1Click:Connect(function()
   _G.GrabDistance = math.clamp(_G.GrabDistance + 4, 5, 100)
   RefreshTeleHudState()
end)
DistMinus.MouseButton1Click:Connect(function()
   _G.GrabDistance = math.clamp(_G.GrabDistance - 4, 5, 100)
   RefreshTeleHudState()
end)
VelPlus.MouseButton1Click:Connect(function()
   _throwSpeed = math.clamp(_throwSpeed + 20, 50, 400)
   RefreshTeleHudState()
end)
VelMinus.MouseButton1Click:Connect(function()
   _throwSpeed = math.clamp(_throwSpeed - 20, 50, 400)
   RefreshTeleHudState()
end)

local rmbDownTime = 0
local rmbDownPos = Vector2.zero

local function BindScrollAction()
   UnbindScrollAction()
   CAS:BindActionAtPriority("EliteTeleScrollLock", function(_, inputState, inputObj)
      if not grabbing or UIS.TouchEnabled then
         return Enum.ContextActionResult.Pass
      end
      local shiftHeld = UIS:IsKeyDown(Enum.KeyCode.LeftShift) or UIS:IsKeyDown(Enum.KeyCode.RightShift)
      local ctrlHeld = UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.RightControl)

      if not (shiftHeld or ctrlHeld) then
         return Enum.ContextActionResult.Pass
      end

      if inputState == Enum.UserInputState.Change and inputObj then
         local delta = inputObj.Position.Z
         if ctrlHeld then
            _throwSpeed = math.clamp(_throwSpeed + delta * 15, 50, 400)
         elseif shiftHeld then
            _G.GrabDistance = math.clamp(_G.GrabDistance + delta * 3, 5, 100)
         end
         RefreshTeleHudState()
      end
      return Enum.ContextActionResult.Sink
   end, false, 3500, Enum.UserInputType.MouseWheel)
end

local function TelekinesisActivate()
   if grabbing then
      ReleaseGrab(true, "drop", 0.25)
      return
   end

   local useCenter = UIS.TouchEnabled and _mobileUseCrosshair
   local hit = GetAimHit(useCenter, 400)
   local target = hit and hit.Instance
   if not target or not target:IsA("BasePart") or target:IsA("Terrain") then
      Log("No movable part targeted", "warn")
      return
   end
   if target.Anchored then
      Log("Target is anchored: " .. target.Name, "warn")
      return
   end
   if _ignorePlayers then
      local m = target:FindFirstAncestorOfClass("Model")
      if m and Players:GetPlayerFromCharacter(m) then
         Log("Ignored player character (Filter ON)", "warn")
         return
      end
   end

   grabbing = true
   grabPart = target
   grabOrigTrans = target.Transparency

   AttachNoCollideWithCharacter(target)
   StartMagnetoHoldAnim(target.Position)
   BindScrollAction()

   grabHighlight = Instance.new("Highlight")
   grabHighlight.Name = "EliteTeleHighlight"
   grabHighlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
   grabHighlight.FillColor = Color3.fromRGB(200, 50, 50)
   grabHighlight.FillTransparency = 0.65
   grabHighlight.Parent = target

   local mass = math.max(target.AssemblyMass, 1)
   local forceLimit = math.min(mass * 2800, 1e7)

   grabAtt = Instance.new("Attachment")
   grabAtt.Name = "EliteTeleAtt"
   grabAtt.Parent = target

   alignPos = Instance.new("AlignPosition")
   alignPos.Name = "EliteTelePos"
   alignPos.Mode = Enum.PositionAlignmentMode.OneAttachment
   alignPos.Attachment0 = grabAtt
   alignPos.MaxForce = forceLimit
   alignPos.MaxVelocity = 110
   alignPos.Responsiveness = 22
   alignPos.Position = target.Position
   alignPos.Parent = target

   alignOri = Instance.new("AlignOrientation")
   alignOri.Name = "EliteTeleOri"
   alignOri.Mode = Enum.OrientationAlignmentMode.OneAttachment
   alignOri.Attachment0 = grabAtt
   alignOri.AlignType = Enum.AlignType.AllAxes
   alignOri.MaxTorque = forceLimit
   alignOri.MaxAngularVelocity = 40
   alignOri.Responsiveness = 25
   alignOri.CFrame = target.CFrame.Rotation
   alignOri.Parent = target

   Log("Telekinesis Grabbed: " .. target.Name, "info")

   grabRmbConn = UIS.InputEnded:Connect(function(input)
      if grabbing and not UIS.TouchEnabled and input.UserInputType == Enum.UserInputType.MouseButton2 then
         local held = os.clock() - rmbDownTime
         local moved = (Vector2.new(input.Position.X, input.Position.Y) - rmbDownPos).Magnitude
         if held < 0.22 and moved < 8 then
            ThrowGrabbed()
         end
      end
   end)

   grabHeartbeatConn = RunService.Heartbeat:Connect(function()
      local cam = workspace.CurrentCamera
      local char = LP.Character
      local hrp = char and char:FindFirstChild("HumanoidRootPart")
      local hum = char and char:FindFirstChildOfClass("Humanoid")

      if not grabbing or not grabPart or not grabPart.Parent or grabPart.Anchored or not cam then
         ReleaseGrab(false, "drop", 0.25)
         return
      end

      -- Keep camera zoom locked ONLY while Shift or Ctrl is held so normal scroll zooms freely
      if not UIS.TouchEnabled then
         local modHeld = UIS:IsKeyDown(Enum.KeyCode.LeftShift)
            or UIS:IsKeyDown(Enum.KeyCode.RightShift)
            or UIS:IsKeyDown(Enum.KeyCode.LeftControl)
            or UIS:IsKeyDown(Enum.KeyCode.RightControl)
         if modHeld then
            LockCameraZoomToCurrent()
         else
            UnlockCameraZoom()
         end
      end

      if hrp and hum and hum.Health > 0 then
         if hrp.AssemblyAngularVelocity.Magnitude > 35 then
            hrp.AssemblyAngularVelocity = Vector3.zero
         end
         if hrp.AssemblyLinearVelocity.Magnitude < 110 then
            lastSafeCharCF = hrp.CFrame
         elseif not hum.PlatformStand and hrp.AssemblyLinearVelocity.Magnitude > 145 then
            hrp.AssemblyLinearVelocity = Vector3.zero
            hrp.AssemblyAngularVelocity = Vector3.zero
            if lastSafeCharCF then hrp.CFrame = lastSafeCharCF end
         end
      end

      grabPart.Transparency = _G.GrabTransparency
      local curMass = math.max(grabPart.AssemblyMass, 1)
      local fLim = math.min(curMass * 2800, 1e7)
      alignPos.MaxForce = fLim
      alignOri.MaxTorque = fLim

      local partRadius = grabPart.Size.Magnitude * 0.5
      local safeDist = math.max(_G.GrabDistance, partRadius + 5)
      local sideOffset = math.min(3.5 + partRadius * 0.25, 10)

      local holdPos = cam.CFrame.Position
         + (cam.CFrame.LookVector * safeDist)
         + (cam.CFrame.RightVector * sideOffset)

      if hrp then
         local toHold = holdPos - hrp.Position
         local minClearance = partRadius + 4.5
         if toHold.Magnitude < minClearance then
            local pushDir = (toHold.Magnitude > 0.01) and toHold.Unit or cam.CFrame.LookVector
            holdPos = hrp.Position + pushDir * minClearance
         end
      end

      alignPos.Position = holdPos
      alignOri.CFrame = cam.CFrame.Rotation
      animTargetWorldPos = grabPart.Position
      UpdateTrajectoryPreview(grabPart, cam)
   end)
end

table.insert(globalConns, UIS.InputBegan:Connect(function(input, gpe)
   if not gpe and input.UserInputType == Enum.UserInputType.MouseButton2 then
      rmbDownTime = os.clock()
      rmbDownPos = Vector2.new(input.Position.X, input.Position.Y)
   end
end))

-- [ 4. DYNAMIC FLASHLIGHT ENGINE (Terrain Attachment SpotLight) ]
local flashAtt, flashLight, flashConn = nil, nil, nil
local flashCurrentCF = nil

local function DisableFlashlight()
   if flashConn then flashConn:Disconnect() flashConn = nil end
   if flashAtt then flashAtt:Destroy() flashAtt = nil end
   flashLight = nil
   flashCurrentCF = nil
end

local function CreateFlashAttachment(cf)
   if flashAtt then flashAtt:Destroy() end
   flashAtt = Instance.new("Attachment")
   flashAtt.Name = "EliteFlashlightAtt"
   flashAtt.WorldCFrame = cf
   flashAtt.Parent = workspace.Terrain

   flashLight = Instance.new("SpotLight")
   flashLight.Face = Enum.NormalId.Front
   flashLight.Shadows = _flashShadows
   flashLight.Range = _flashRange
   flashLight.Brightness = _flashBrightness
   flashLight.Angle = _flashAngle
   flashLight.Color = _flashColor
   flashLight.Enabled = true
   flashLight.Parent = flashAtt
end

local function EnableFlashlight()
   DisableFlashlight()
   local cam = workspace.CurrentCamera
   flashCurrentCF = cam and cam.CFrame or CFrame.new()
   CreateFlashAttachment(flashCurrentCF)

   flashConn = RunService.RenderStepped:Connect(function(dt)
      if not _flashlightEnabled then
         DisableFlashlight()
         return
      end
      local c = workspace.CurrentCamera
      if not c then return end

      if not flashAtt or not flashAtt.Parent or not flashLight or not flashLight.Parent then
         CreateFlashAttachment(flashCurrentCF or c.CFrame)
      end

      local char = LP.Character
      local head = char and char:FindFirstChild("Head")
      local isFirstPerson = (c.CFrame.Position - c.Focus.Position).Magnitude < 1.5

      -- Position clearly ahead of head/hair/accessories so the SpotLight is never blocked
      local origin
      if isFirstPerson or not head then
         origin = c.CFrame.Position + (c.CFrame.LookVector * 1.4)
      else
         origin = head.Position + (c.CFrame.LookVector * 1.5) + (c.CFrame.RightVector * 0.6)
      end

      local targetCF = CFrame.lookAlong(origin, c.CFrame.LookVector)
      local alpha = 1 - math.exp(-24 * math.min(dt, 0.1))
      flashCurrentCF = flashCurrentCF:Lerp(targetCF, alpha)
      flashAtt.WorldCFrame = flashCurrentCF

      local ray = workspace:Raycast(origin, c.CFrame.LookVector * _flashRange, BuildRayParams())
      local distScale = 1
      if ray then
         local d = (ray.Position - origin).Magnitude
         if d < 12 then
            distScale = math.clamp(0.45 + (d / 12) * 0.55, 0.45, 1)
         end
      end

      flashLight.Shadows = _flashShadows
      flashLight.Range = _flashRange
      flashLight.Angle = _flashAngle
      flashLight.Color = _flashColor
      flashLight.Brightness = _flashBrightness * distScale
   end)
end

-- [ 5. WAYPOINT MANAGER ]
local waypoints = {}
local selectedWaypoint = nil
local previousPositionCF = nil
local waypointInputName = ""
local WaypointDropdown = nil

local function GetWaypointNames()
   local list = {}
   for name in pairs(waypoints) do
      table.insert(list, name)
   end
   table.sort(list)
   return #list > 0 and list or { "No waypoints saved" }
end

local function RefreshWaypointDropdown()
   if WaypointDropdown and WaypointDropdown.Refresh then
      pcall(function() WaypointDropdown:Refresh(GetWaypointNames()) end)
   end
end

local function TeleportRootSafely(targetCF)
   local char = LP.Character
   local hrp = char and char:FindFirstChild("HumanoidRootPart")
   if not hrp then return false end
   previousPositionCF = hrp.CFrame
   hrp.AssemblyLinearVelocity = Vector3.zero
   hrp.CFrame = targetCF
   return true
end

-- [ 6. DROPPED TOOL GRABBER ]
local droppedToolsMap = {}
local selectedDroppedTool = nil
local DroppedToolsDropdown = nil

local function ScanDroppedTools()
   table.clear(droppedToolsMap)
   local labels = {}
   for _, obj in ipairs(workspace:GetDescendants()) do
      if obj:IsA("Tool") and obj:FindFirstChild("Handle") then
         local ancModel = obj:FindFirstAncestorOfClass("Model")
         if not (ancModel and Players:GetPlayerFromCharacter(ancModel)) then
            local label = string.format("%s [%d]", obj.Name, #labels + 1)
            droppedToolsMap[label] = obj
            table.insert(labels, label)
         end
      end
   end
   if DroppedToolsDropdown and DroppedToolsDropdown.Refresh then
      pcall(function()
         DroppedToolsDropdown:Refresh(#labels > 0 and labels or { "No dropped tools found" })
      end)
   end
   return #labels
end

local function GrabDroppedTool(tool)
   if not (tool and tool.Parent) then return false end
   local handle = tool:FindFirstChild("Handle")
   local char = LP.Character
   local hrp = char and char:FindFirstChild("HumanoidRootPart")
   if not (handle and hrp) then return false end

   if type(firetouchinterest) == "function" then
      pcall(function()
         firetouchinterest(hrp, handle, 0)
         task.wait()
         firetouchinterest(hrp, handle, 1)
      end)
      return true
   else
      local oldCF = hrp.CFrame
      hrp.CFrame = handle.CFrame
      task.wait(0.08)
      hrp.CFrame = oldCF
      return true
   end
end

-- [ 7. TOOL FACTORY & RESPAWN PERSISTENCE ]
local ActiveTools = {}

local function RemoveToolByKey(key)
   local t = ActiveTools[key]
   if t then
      pcall(function() t:Destroy() end)
      ActiveTools[key] = nil
   end
end

local function BuildTool(key, name, onActivate, onEquip, onUnequip)
   RemoveToolByKey(key)
   local bp = LP:FindFirstChild("Backpack")
   if not bp then return nil end

   local t = Instance.new("Tool")
   t.Name = name
   t.RequiresHandle = false
   t.CanBeDropped = false
   t.ManualActivationOnly = false

   t.Activated:Connect(function()
      if onActivate then pcall(onActivate) end
   end)
   if onEquip then
      t.Equipped:Connect(function() pcall(onEquip) end)
   end
   if onUnequip then
      t.Unequipped:Connect(function() pcall(onUnequip) end)
   end

   t.Parent = bp
   ActiveTools[key] = t
   return t
end

local function SyncAllEnabledTools()
   if _btoolsEnabled then
      BuildTool("B_Deleter", "Elite Deleter", function()
         local hit = GetAimHit(false)
         if hit and hit.Instance then SoftDeletePart(hit.Instance) end
      end)
      BuildTool("B_Cloner", "Elite Cloner", function()
         local hit = GetAimHit(false)
         local target = hit and hit.Instance
         if target and not target:IsA("Terrain") then
            local ok, cl = pcall(target.Clone, target)
            if ok and cl then
               cl.Parent = target.Parent
               cl.CFrame = target.CFrame + Vector3.new(0, 5, 0)
               table.insert(editHistory, { kind = "clone", part = cl })
               Log("Cloned (Undoable): " .. target.Name, "success")
            end
         end
      end)
      BuildTool("B_Grabber", "Elite Grabber", function()
         local hit = GetAimHit(false)
         local target = hit and hit.Instance
         local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
         if target and hrp and not target:IsA("Terrain") and not target.Anchored then
            target.CFrame = hrp.CFrame + (hrp.CFrame.LookVector * 6)
            Log("Pulled: " .. target.Name, "info")
         elseif target and target.Anchored then
            Log("Cannot move anchored part", "warn")
         end
      end)
   else
      RemoveToolByKey("B_Deleter")
      RemoveToolByKey("B_Cloner")
      RemoveToolByKey("B_Grabber")
   end

   if _inspectorEnabled then
      BuildTool("Inspector", "Elite Inspector", function()
         local hit = GetAimHit(false)
         local p = hit and hit.Instance
         if not p then return end
         local info = string.format(
            "[Inspector] %s (%s) | Path: %s | Size: (%.1f, %.1f, %.1f) | Anchored: %s | CanCollide: %s",
            p.Name, p.ClassName, p:GetFullName(), p.Size.X, p.Size.Y, p.Size.Z, tostring(p.Anchored), tostring(p.CanCollide)
         )
         print(info)
         Log(info, "info")
         local clip = GetClipboardFn()
         if type(clip) == "function" then
            clip(p:GetFullName())
         end
      end)
   else
      RemoveToolByKey("Inspector")
   end

   if _collideToolEnabled then
      BuildTool("CollideToggle", "Elite Collision", function()
         local hit = GetAimHit(false)
         local p = hit and hit.Instance
         if p and p:IsA("BasePart") and not p:IsA("Terrain") then
            RecordOriginalProps(p)
            table.insert(editHistory, {
               kind = "prop",
               part = p,
               prev = { CanCollide = p.CanCollide },
            })
            p.CanCollide = not p.CanCollide
            Log(string.format("%s CanCollide -> %s", p.Name, tostring(p.CanCollide)), "info")
         end
      end)
   else
      RemoveToolByKey("CollideToggle")
   end

   if _clickTpEnabled then
      BuildTool("ClickTP", "Elite TP Tool", function()
         local hit = GetAimHit(false, 1500)
         local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
         if hit and hrp then
            TeleportRootSafely(CFrame.new(hit.Position + Vector3.new(0, 3.5, 0)) * hrp.CFrame.Rotation)
            Log("Click Teleport Executed", "success")
         else
            Log("No valid surface in range", "warn")
         end
      end)
   else
      RemoveToolByKey("ClickTP")
   end

   if _telekinesisEnabled then
      BuildTool("Telekinesis", "Elite Telekinesis", TelekinesisActivate,
         function()
            RefreshTeleHudState()
            GravityGui.Enabled = true
         end,
         function()
            GravityGui.Enabled = false
            if grabbing then
               ReleaseGrab(true, "drop", 0.25)
            end
         end
      )
   else
      RemoveToolByKey("Telekinesis")
      GravityGui.Enabled = false
      if grabbing then
         ReleaseGrab(true, "drop", 0.25)
      end
   end
end

table.insert(globalConns, LP.CharacterAdded:Connect(function(newChar)
   StopMagnetoAnimImmediate()
   newChar:WaitForChild("HumanoidRootPart", 10)
   LP:WaitForChild("Backpack", 10)
   task.wait(0.15)
   SyncAllEnabledTools()
end))

-- [ 8. UI CONSTRUCTION ]
Tab:CreateSection("Architect Tools")

Tab:CreateToggle({
   Name = "Elite BTools (Deleter / Cloner / Grabber)",
   CurrentValue = false,
   Flag = "T_BTools",
   Callback = function(Value)
      _btoolsEnabled = Value
      SyncAllEnabledTools()
      Log("Elite BTools " .. (Value and "Enabled (Undoable)" or "Disabled"), Value and "success" or "info")
   end,
})

Tab:CreateToggle({
   Name = "Part Inspector Tool (Copies Path)",
   CurrentValue = false,
   Flag = "T_Inspector",
   Callback = function(Value)
      _inspectorEnabled = Value
      SyncAllEnabledTools()
      Log("Part Inspector " .. (Value and "Equipped to Backpack" or "Removed"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Local CanCollide Toggle Tool",
   CurrentValue = false,
   Flag = "T_Collide",
   Callback = function(Value)
      _collideToolEnabled = Value
      SyncAllEnabledTools()
      Log("Collision Toggle Tool " .. (Value and "Enabled" or "Removed"), "info")
   end,
})

Tab:CreateButton({
   Name = "Undo Last Edit (Ctrl+Z)",
   Callback = UndoLastEdit,
})

Tab:CreateButton({
   Name = "Restore All Modified Parts",
   Callback = RestoreAllEdits,
})

Tab:CreateSection("Tactical & Utility")

Tab:CreateToggle({
   Name = "Click TP Tool",
   CurrentValue = false,
   Flag = "T_ClickTP",
   Callback = function(Value)
      _clickTpEnabled = Value
      SyncAllEnabledTools()
      Log("Click TP Tool " .. (Value and "Enabled" or "Disabled"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Dynamic Tactical Flashlight",
   CurrentValue = false,
   Flag = "T_Flashlight",
   Callback = function(Value)
      _flashlightEnabled = Value
      if Value then
         EnableFlashlight()
         Log("Dynamic Flashlight Enabled", "success")
      else
         DisableFlashlight()
         Log("Dynamic Flashlight Disabled", "info")
      end
   end,
})

Tab:CreateToggle({
   Name = "Flashlight Shadows",
   CurrentValue = false,
   Flag = "T_FlashShadows",
   Callback = function(V) _flashShadows = V end,
})

Tab:CreateSlider({
   Name = "Flashlight Range",
   Range = {20, 140},
   Increment = 5,
   CurrentValue = 80,
   Flag = "T_FlashRange",
   Callback = function(V) _flashRange = V end,
})

Tab:CreateSlider({
   Name = "Flashlight Brightness",
   Range = {1, 8},
   Increment = 0.5,
   CurrentValue = 3.5,
   Flag = "T_FlashBright",
   Callback = function(V) _flashBrightness = V end,
})

Tab:CreateColorPicker({
   Name = "Flashlight Color",
   Color = Color3.fromRGB(255, 244, 214),
   Flag = "T_FlashColor",
   Callback = function(V) _flashColor = V end,
})

Tab:CreateSection("Waypoints & Dropped Tools")

Tab:CreateInput({
   Name = "Waypoint Name",
   PlaceholderText = "Leave blank for auto-name",
   RemoveTextAfterFocusLost = false,
   Callback = function(Text) waypointInputName = Text end,
})

Tab:CreateButton({
   Name = "Save Current Waypoint",
   Callback = function()
      local hrp = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
      if not hrp then return end
      local clean = waypointInputName:match("^%s*(.-)%s*$")
      local name = (clean ~= "") and clean or ("WP_" .. math.floor(os.clock()))
      waypoints[name] = hrp.CFrame
      selectedWaypoint = name
      RefreshWaypointDropdown()
      Log("Saved Waypoint: " .. name, "success")
   end,
})

WaypointDropdown = Tab:CreateDropdown({
   Name = "Saved Waypoints",
   Options = { "No waypoints saved" },
   CurrentOption = {},
   MultipleOptions = false,
   Flag = "T_WaypointDrop",
   Callback = function(Opt)
      selectedWaypoint = (type(Opt) == "table" and Opt[1]) or Opt
   end,
})

Tab:CreateButton({
   Name = "Teleport to Selected Waypoint",
   Callback = function()
      if selectedWaypoint and waypoints[selectedWaypoint] then
         if TeleportRootSafely(waypoints[selectedWaypoint]) then
            Log("Teleported to: " .. selectedWaypoint, "success")
         end
      else
         Log("Select a valid waypoint first", "warn")
      end
   end,
})

Tab:CreateButton({
   Name = "Return to Previous Position",
   Callback = function()
      if previousPositionCF then
         TeleportRootSafely(previousPositionCF)
         Log("Returned to previous position", "info")
      else
         Log("No previous position recorded yet", "warn")
      end
   end,
})

Tab:CreateButton({
   Name = "Delete Selected Waypoint",
   Callback = function()
      if selectedWaypoint and waypoints[selectedWaypoint] then
         waypoints[selectedWaypoint] = nil
         selectedWaypoint = nil
         RefreshWaypointDropdown()
         Log("Waypoint deleted", "info")
      end
   end,
})

DroppedToolsDropdown = Tab:CreateDropdown({
   Name = "Dropped Tools in Workspace",
   Options = { "Click Refresh Dropped Tools" },
   CurrentOption = {},
   MultipleOptions = false,
   Callback = function(Opt)
      selectedDroppedTool = (type(Opt) == "table" and Opt[1]) or Opt
   end,
})

Tab:CreateButton({
   Name = "Refresh Dropped Tools",
   Callback = function()
      local n = ScanDroppedTools()
      Log("Found " .. n .. " dropped tools in workspace", "info")
   end,
})

Tab:CreateButton({
   Name = "Grab Selected Tool",
   Callback = function()
      local t = selectedDroppedTool and droppedToolsMap[selectedDroppedTool]
      if t and GrabDroppedTool(t) then
         Log("Grabbed tool: " .. t.Name, "success")
      else
         Log("Tool no longer available (refresh list)", "warn")
      end
   end,
})

Tab:CreateButton({
   Name = "Grab All Dropped Tools",
   Callback = function()
      ScanDroppedTools()
      local count = 0
      for _, t in pairs(droppedToolsMap) do
         if GrabDroppedTool(t) then count += 1 end
      end
      Log("Attempted grab on " .. count .. " dropped tools", "info")
   end,
})

Tab:CreateSection("Telekinesis & Magnus Trajectory")

Tab:CreateParagraph({
   Title = "Telekinesis Controls — PC",
   Content = "• Left Click: Grab part under mouse cursor (or Drop if holding)\n"
      .. "• Right Click (tap): Shoot / Throw held part (hold & drag RMB rotates camera)\n"
      .. "• Normal Scroll: Zoom camera in/out normally\n"
      .. "• Shift + Scroll: Change Hold Distance (camera zoom locked)\n"
      .. "• Ctrl + Scroll: Change Launch Velocity (camera zoom locked)",
})

Tab:CreateParagraph({
   Title = "Telekinesis Controls — Mobile",
   Content = "• Aim Toggle (AIM: TAP / AIM: CROSSHAIR): Tap parts directly on screen or switch to center crosshair\n"
      .. "• HUD Buttons: THROW (shoot), FREEZE (lock in air), DROP (release)\n"
      .. "• D+ / D-: Change Hold Distance  |  V+ / V-: Change Launch Velocity",
})

Tab:CreateToggle({
   Name = "Elite Telekinesis (Magneto + Magnus)",
   CurrentValue = false,
   Flag = "GravToggle",
   Callback = function(Value)
      _telekinesisEnabled = Value
      SyncAllEnabledTools()
      Log("Elite Telekinesis " .. (Value and "Enabled" or "Disabled"), Value and "success" or "info")
   end,
})

Tab:CreateToggle({
   Name = "Show Magnus Trajectory Arc",
   CurrentValue = true,
   Flag = "T_Traj",
   Callback = function(V)
      _showTrajectory = V
      if not V then HideTrajectory() end
   end,
})

Tab:CreateToggle({
   Name = "Ignore Player Characters",
   CurrentValue = true,
   Flag = "T_IgnorePlrs",
   Callback = function(V) _ignorePlayers = V end,
})

Tab:CreateSlider({
   Name = "Telekinesis Distance",
   Range = {5, 100},
   Increment = 1,
   Suffix = "Studs",
   CurrentValue = 16,
   Flag = "T_GrabDist",
   Callback = function(V)
      _G.GrabDistance = V
      RefreshTeleHudState()
   end,
})

Tab:CreateSlider({
   Name = "Throw Launch Speed",
   Range = {50, 400},
   Increment = 5,
   Suffix = "SPS",
   CurrentValue = 200,
   Flag = "T_ThrowSpd",
   Callback = function(V)
      _throwSpeed = V
      RefreshTeleHudState()
   end,
})

Tab:CreateSlider({
   Name = "Magnus Back/Topspin (Lift/Dip)",
   Range = {-40, 40},
   Increment = 2,
   Suffix = "rad/s",
   CurrentValue = 0,
   Flag = "T_MagPitch",
   Callback = function(V) _magnusPitchSpin = V end,
})

Tab:CreateSlider({
   Name = "Magnus Sidespin (Left/Right Curve)",
   Range = {-40, 40},
   Increment = 2,
   Suffix = "rad/s",
   CurrentValue = 0,
   Flag = "T_MagYaw",
   Callback = function(V) _magnusYawSpin = V end,
})

Tab:CreateSlider({
   Name = "Grab Transparency",
   Range = {0, 1},
   Increment = 0.1,
   CurrentValue = 0.5,
   Flag = "T_GrabTrans",
   Callback = function(V) _G.GrabTransparency = V end,
})

-- [ CLEANUP ON RELOAD ]
_G._EliteToolCleanup = function()
   _btoolsEnabled = false
   _inspectorEnabled = false
   _collideToolEnabled = false
   _clickTpEnabled = false
   _telekinesisEnabled = false
   _flashlightEnabled = false

   StopMagnetoAnimImmediate()
   ReleaseGrab(true, nil, 0)
   DisableFlashlight()
   RestoreAllEdits()

   for key in pairs(ActiveTools) do
      RemoveToolByKey(key)
   end
   for _, conn in ipairs(globalConns) do
      if conn then conn:Disconnect() end
   end
   table.clear(globalConns)

   if GravityGui then GravityGui:Destroy() end
   if ToolFxFolder then ToolFxFolder:Destroy() end
   for _, att in ipairs(trajNodes) do
      if att and att.Parent then att:Destroy() end
   end
end
