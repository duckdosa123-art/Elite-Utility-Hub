-- Tool.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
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

local _btoolsEnabled = false
local _inspectorEnabled = false
local _collideToolEnabled = false
local _clickTpEnabled = false
local _telekinesisEnabled = false
local _flashlightEnabled = false

local _flashRange = 75
local _flashBrightness = 3.5
local _flashAngle = 55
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
local editHistory = {} -- stack of { kind = "hide"|"clone"|"prop"|"freeze", part = Instance, prev = {...} }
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

-- Ctrl+Z shortcut on PC
table.insert(globalConns, UIS.InputBegan:Connect(function(input, gpe)
   if gpe or UIS:GetFocusedTextBox() then return end
   if input.KeyCode == Enum.KeyCode.Z and (UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.RightControl)) then
      UndoLastEdit()
   end
end))

-- [ 2. TELEKINESIS V7 HUD + MAGNUS TRAJECTORY ENGINE ]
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
   btn.TextSize = 13
   btn.Parent = GravityGui
   Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 8)
   local st = Instance.new("UIStroke", btn)
   st.Color = Color3.new(1, 1, 1)
   st.Transparency = 0.75
   st.Thickness = 1
   return btn
end

-- Positioned clear of topbar/Dynamic Island & mobile thumbstick
local ThrowBtn  = CreateHudButton("THROW",  UDim2.fromOffset(86, 38),  UDim2.new(0.5, -142, 0, 56), Vector2.new(0.5, 0), Color3.fromRGB(200, 50, 50))
local FreezeBtn = CreateHudButton("FREEZE", UDim2.fromOffset(86, 38),  UDim2.new(0.5, -48,  0, 56), Vector2.new(0.5, 0), Color3.fromRGB(45, 115, 210))
local DropBtn   = CreateHudButton("DROP",   UDim2.fromOffset(86, 38),  UDim2.new(0.5, 48,   0, 56), Vector2.new(0.5, 0), Color3.fromRGB(60, 62, 70))
local DistPlus  = CreateHudButton("+",      UDim2.fromOffset(38, 38),  UDim2.new(0.5, 118,  0, 56), Vector2.new(0.5, 0), Color3.fromRGB(35, 38, 45))
local DistMinus = CreateHudButton("-",      UDim2.fromOffset(38, 38),  UDim2.new(0.5, 162,  0, 56), Vector2.new(0.5, 0), Color3.fromRGB(35, 38, 45))

-- Center Crosshair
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
local grabHeartbeatConn, grabWheelConn
local grabOrigTrans = 0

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
   -- Also exclude the held part itself from trajectory self-hit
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

local function ReleaseGrab(zeroVel)
   grabbing = false
   HideTrajectory()
   if grabHeartbeatConn then grabHeartbeatConn:Disconnect() grabHeartbeatConn = nil end
   if grabWheelConn then grabWheelConn:Disconnect() grabWheelConn = nil end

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

   ReleaseGrab(false)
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
   ReleaseGrab(true)
   p.Anchored = true
   Log("Froze in mid-air (Undoable): " .. p.Name, "info")
end

ThrowBtn.MouseButton1Click:Connect(ThrowGrabbed)
FreezeBtn.MouseButton1Click:Connect(FreezeGrabbed)
DropBtn.MouseButton1Click:Connect(function() ReleaseGrab(true) end)
DistPlus.MouseButton1Click:Connect(function()
   _G.GrabDistance = math.clamp(_G.GrabDistance + 4, 5, 100)
end)
DistMinus.MouseButton1Click:Connect(function()
   _G.GrabDistance = math.clamp(_G.GrabDistance - 4, 5, 100)
end)

local function TelekinesisActivate()
   if grabbing then
      ReleaseGrab(true)
      return
   end

   local hit = GetAimHit(true, 350)
   local target = hit and hit.Instance
   if not target or not target:IsA("BasePart") or target:IsA("Terrain") then
      Log("No target in crosshair", "warn")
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

   grabHighlight = Instance.new("Highlight")
   grabHighlight.Name = "EliteTeleHighlight"
   grabHighlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
   grabHighlight.FillColor = Color3.fromRGB(200, 50, 50)
   grabHighlight.FillTransparency = 0.65
   grabHighlight.Parent = target

   local forceLimit = math.max(target.AssemblyMass * 4500, 150000)

   grabAtt = Instance.new("Attachment")
   grabAtt.Name = "EliteTeleAtt"
   grabAtt.Parent = target

   alignPos = Instance.new("AlignPosition")
   alignPos.Name = "EliteTelePos"
   alignPos.Mode = Enum.PositionAlignmentMode.OneAttachment
   alignPos.Attachment0 = grabAtt
   alignPos.MaxForce = forceLimit
   alignPos.MaxVelocity = math.huge
   alignPos.Responsiveness = 40
   alignPos.Position = target.Position
   alignPos.Parent = target

   alignOri = Instance.new("AlignOrientation")
   alignOri.Name = "EliteTeleOri"
   alignOri.Mode = Enum.OrientationAlignmentMode.OneAttachment
   alignOri.Attachment0 = grabAtt
   alignOri.AlignType = Enum.AlignType.AllAxes
   alignOri.MaxTorque = forceLimit
   alignOri.MaxAngularVelocity = math.huge
   alignOri.Responsiveness = 35
   alignOri.CFrame = target.CFrame.Rotation
   alignOri.Parent = target

   Log("Telekinesis Grabbed: " .. target.Name, "info")

   grabWheelConn = UIS.InputChanged:Connect(function(input)
      if grabbing and input.UserInputType == Enum.UserInputType.MouseWheel then
         _G.GrabDistance = math.clamp(_G.GrabDistance + input.Position.Z * 3, 5, 100)
      end
   end)

   grabHeartbeatConn = RunService.Heartbeat:Connect(function()
      local cam = workspace.CurrentCamera
      if not grabbing or not grabPart or not grabPart.Parent or grabPart.Anchored or not cam then
         ReleaseGrab(false)
         return
      end

      grabPart.Transparency = _G.GrabTransparency
      local massForce = math.max(grabPart.AssemblyMass * 4500, 150000)
      alignPos.MaxForce = massForce
      alignOri.MaxTorque = massForce

      local holdPos = cam.CFrame.Position
         + (cam.CFrame.LookVector * _G.GrabDistance)
         + (cam.CFrame.RightVector * 3.5)

      alignPos.Position = holdPos
      alignOri.CFrame = cam.CFrame.Rotation
      UpdateTrajectoryPreview(grabPart, cam)
   end)
end

-- [ 3. DYNAMIC FLASHLIGHT ENGINE ]
local flashPart, flashLight, flashConn = nil, nil, nil
local flashCurrentCF = nil

local function DisableFlashlight()
   if flashConn then flashConn:Disconnect() flashConn = nil end
   if flashPart then flashPart:Destroy() flashPart = nil end
   flashLight = nil
   flashCurrentCF = nil
end

local function EnableFlashlight()
   DisableFlashlight()
   local cam = workspace.CurrentCamera
   flashCurrentCF = cam and cam.CFrame or CFrame.new()

   flashPart = Instance.new("Part")
   flashPart.Name = "EliteFlashlightEmitter"
   flashPart.Size = Vector3.new(0.2, 0.2, 0.2)
   flashPart.Transparency = 1
   flashPart.Anchored = true
   flashPart.CanCollide = false
   flashPart.CanQuery = false
   flashPart.CanTouch = false
   flashPart.CFrame = flashCurrentCF
   flashPart.Parent = ToolFxFolder

   flashLight = Instance.new("SpotLight")
   flashLight.Face = Enum.NormalId.Front
   flashLight.Shadows = true
   flashLight.Range = _flashRange
   flashLight.Brightness = _flashBrightness
   flashLight.Angle = _flashAngle
   flashLight.Color = _flashColor
   flashLight.Parent = flashPart

   flashConn = RunService.RenderStepped:Connect(function(dt)
      if not _flashlightEnabled or not flashPart or not flashLight then
         DisableFlashlight()
         return
      end
      local c = workspace.CurrentCamera
      if not c then return end

      local char = LP.Character
      local head = char and char:FindFirstChild("Head")
      local origin = head and (head.Position + c.CFrame.RightVector * 0.85) or c.CFrame.Position
      local targetCF = CFrame.lookAlong(origin, c.CFrame.LookVector)

      local alpha = 1 - math.exp(-22 * math.min(dt, 0.1))
      flashCurrentCF = flashCurrentCF:Lerp(targetCF, alpha)
      flashPart.CFrame = flashCurrentCF

      -- Dynamic auto-exposure: reduce glare on close walls, boost down corridors
      local ray = workspace:Raycast(origin, c.CFrame.LookVector * _flashRange, BuildRayParams())
      local distScale = 1
      if ray then
         local d = (ray.Position - origin).Magnitude
         if d < 12 then
            distScale = math.clamp(0.45 + (d / 12) * 0.55, 0.45, 1)
         end
      end

      flashLight.Range = _flashRange
      flashLight.Angle = _flashAngle
      flashLight.Color = _flashColor
      flashLight.Brightness = _flashBrightness * distScale
   end)
end

-- [ 4. WAYPOINT MANAGER ]
local waypoints = {} -- [name] = CFrame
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

-- [ 5. DROPPED TOOL GRABBER ]
local droppedToolsMap = {} -- [label] = Tool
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

-- [ 6. TOOL FACTORY & RESPAWN PERSISTENCE ]
local ActiveTools = {} -- [key] = Tool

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
         if hit then
            TeleportRootSafely(CFrame.new(hit.Position + Vector3.new(0, 3.5, 0)))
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
         function() GravityGui.Enabled = true end,
         function() GravityGui.Enabled = false ReleaseGrab(true) end
      )
   else
      RemoveToolByKey("Telekinesis")
      GravityGui.Enabled = false
      ReleaseGrab(true)
   end
end

table.insert(globalConns, LP.CharacterAdded:Connect(function(newChar)
   newChar:WaitForChild("HumanoidRootPart", 10)
   LP:WaitForChild("Backpack", 10)
   task.wait(0.15)
   SyncAllEnabledTools()
end))

-- [ 7. UI CONSTRUCTION ]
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

Tab:CreateSlider({
   Name = "Flashlight Range",
   Range = {20, 140},
   Increment = 5,
   CurrentValue = 75,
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

Tab:CreateToggle({
   Name = "Elite Telekinesis (Crosshair + Magnus)",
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
   Callback = function(V) _G.GrabDistance = V end,
})

Tab:CreateSlider({
   Name = "Throw Launch Speed",
   Range = {50, 400},
   Increment = 5,
   Suffix = "SPS",
   CurrentValue = 200,
   Flag = "T_ThrowSpd",
   Callback = function(V) _throwSpeed = V end,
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

   ReleaseGrab(true)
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
