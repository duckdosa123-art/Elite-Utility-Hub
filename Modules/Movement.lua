-- Movement.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LP = Players.LocalPlayer
local Tab = _G.MoveTab

-- Tear down any previous instance if script is re-executed
if type(_G._EliteMovementCleanup) == "function" then
   pcall(_G._EliteMovementCleanup)
end

local function Log(msg, level)
   if type(_G.EliteLog) == "function" then
      pcall(_G.EliteLog, msg, level)
   end
end

local function GetCharParts()
   local c = LP.Character
   if not c then return nil, nil, nil end
   local r = c:FindFirstChild("HumanoidRootPart")
   local h = c:FindFirstChildOfClass("Humanoid")
   return c, r, h
end

-- Capture initial game defaults safely
local initChar = LP.Character or LP.CharacterAdded:Wait()
local initHum = initChar:FindFirstChildOfClass("Humanoid") or initChar:WaitForChild("Humanoid", 10)
local defaultWS = (initHum and initHum.WalkSpeed) or 16
local defaultJP = (initHum and initHum.JumpPower) or 50
local defaultUseJP = (initHum and initHum.UseJumpPower) ~= false

-- Module States
local _f = false                 -- Flight
local _s = 50                    -- Flight Speed
local _flySmooth = 16            -- Flight Acceleration/Braking Responsiveness
local _flyMode = "Camera Locked" -- "Camera Locked" | "Dynamic Tilt"
local _nc = false                -- Noclip
local _ij = false                -- Infinite Jump
local _tpWalk = false            -- TP-Walk
local _tpWalkSpeed = 2

local customWS = nil             -- Nil until user modifies SpeedSlider
local customJP = nil             -- Nil until user modifies JumpSlider
local lastJumpTime = 0

-- Connections & Instances
local globalConns = {}
local flyConn, flyDiedConn
local flyAtt, linVel, alignOrient
local currentVel = Vector3.zero
local mobileUp, mobileDown = false, false
local mobileHud

local noclipStepConn, noclipAddConn, noclipRemConn
local noclipParts = {}
local origCanCollide = {}

local infJumpConn
local tpWalkConn

-- [ 1. SPEED & JUMP SECTION ]
local SpeedSlider = Tab:CreateSlider({
   Name = "Elite Speed",
   Range = {16, 250},
   Increment = 1,
   Suffix = "SPS",
   CurrentValue = math.clamp(defaultWS, 16, 250),
   Flag = "SpeedSlider",
   Callback = function(Value)
      customWS = Value
      local _, _, h = GetCharParts()
      if h then
         h.WalkSpeed = Value
         Log("WalkSpeed set to " .. Value, "info")
      end
   end,
})

local JumpSlider = Tab:CreateSlider({
   Name = "Jump Power",
   Range = {50, 500},
   Increment = 1,
   Suffix = "Power",
   CurrentValue = math.clamp(defaultJP, 50, 500),
   Flag = "JumpSlider",
   Callback = function(Value)
      customJP = Value
      local _, _, h = GetCharParts()
      if h then
         h.UseJumpPower = true
         h.JumpPower = Value
         Log("JumpPower set to " .. Value, "info")
      end
   end,
})

Tab:CreateButton({
   Name = "Reset to Game Defaults",
   Callback = function()
      customWS = nil
      customJP = nil
      SpeedSlider:Set(math.clamp(defaultWS, 16, 250))
      JumpSlider:Set(math.clamp(defaultJP, 50, 500))
      local _, _, h = GetCharParts()
      if h then
         h.WalkSpeed = defaultWS
         h.JumpPower = defaultJP
         h.UseJumpPower = defaultUseJP
      end
      Log("Movement stats reset to defaults", "success")
   end,
})

Tab:CreateSection("Elite Flight System")

-- [ 2. FLIGHT ENGINE ]
local FLIGHT_DISABLED_STATES = {
   Enum.HumanoidStateType.FallingDown,
   Enum.HumanoidStateType.Ragdoll,
   Enum.HumanoidStateType.Climbing,
   Enum.HumanoidStateType.GettingUp,
   Enum.HumanoidStateType.Swimming,
}

local function DestroyMobileHud()
   mobileUp = false
   mobileDown = false
   if mobileHud then
      mobileHud:Destroy()
      mobileHud = nil
   end
end

local function CreateMobileHud()
   if not UIS.TouchEnabled or mobileHud then return end

   local parentGui = (gethui and gethui()) or CoreGui
   local ok = pcall(function()
      local sg = Instance.new("ScreenGui")
      sg.Name = "EliteFlightMobileHUD"
      sg.ResetOnSpawn = false
      sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
      sg.Parent = parentGui
      mobileHud = sg
   end)
   if not ok or not mobileHud then
      local sg = Instance.new("ScreenGui")
      sg.Name = "EliteFlightMobileHUD"
      sg.ResetOnSpawn = false
      sg.Parent = LP:WaitForChild("PlayerGui")
      mobileHud = sg
   end

   local function makeBtn(label, yOffset, onChange)
      local btn = Instance.new("TextButton")
      btn.Size = UDim2.fromOffset(58, 58)
      btn.Position = UDim2.new(1, -84, 1, yOffset)
      btn.AnchorPoint = Vector2.new(0.5, 0.5)
      btn.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
      btn.BackgroundTransparency = 0.25
      btn.Text = label
      btn.TextColor3 = Color3.fromRGB(240, 240, 245)
      btn.TextSize = 22
      btn.Font = Enum.Font.GothamBold
      btn.AutoButtonColor = false
      btn.Parent = mobileHud

      local corner = Instance.new("UICorner")
      corner.CornerRadius = UDim.new(1, 0)
      corner.Parent = btn

      local stroke = Instance.new("UIStroke")
      stroke.Color = Color3.fromRGB(95, 160, 255)
      stroke.Thickness = 1.5
      stroke.Transparency = 0.35
      stroke.Parent = btn

      btn.InputBegan:Connect(function(input)
         if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            btn.BackgroundTransparency = 0.05
            onChange(true)
         end
      end)

      local function release()
         btn.BackgroundTransparency = 0.25
         onChange(false)
      end

      btn.InputEnded:Connect(release)
      btn.MouseLeave:Connect(release)
   end

   makeBtn("▲", -225, function(active) mobileUp = active end)
   makeBtn("▼", -155, function(active) mobileDown = active end)
end

local function CleanFly()
   if flyConn then flyConn:Disconnect() flyConn = nil end
   if flyDiedConn then flyDiedConn:Disconnect() flyDiedConn = nil end

   if linVel then linVel:Destroy() linVel = nil end
   if alignOrient then alignOrient:Destroy() alignOrient = nil end
   if flyAtt then flyAtt:Destroy() flyAtt = nil end

   DestroyMobileHud()
   currentVel = Vector3.zero

   local _, _, h = GetCharParts()
   if h then
      for _, state in ipairs(FLIGHT_DISABLED_STATES) do
         h:SetStateEnabled(state, true)
      end
      h:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
      h.PlatformStand = false
      h.AutoRotate = true
      if h.Health > 0 then
         h:ChangeState(Enum.HumanoidStateType.Freefall)
      end
   end
end

local function SetupFlyConstraints(root, humObj)
   CleanFly()

   local animator = humObj:FindFirstChildOfClass("Animator")
   if animator then
      for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
         track:Stop(0.15)
      end
   end

   for _, state in ipairs(FLIGHT_DISABLED_STATES) do
      humObj:SetStateEnabled(state, false)
   end
   humObj.AutoRotate = false
   humObj.PlatformStand = true

   local forceLimit = math.max(root.AssemblyMass * 3000, 100000)

   flyAtt = Instance.new("Attachment")
   flyAtt.Name = "EliteFlyAttachment"
   flyAtt.Parent = root

   linVel = Instance.new("LinearVelocity")
   linVel.Name = "EliteLinearVelocity"
   linVel.Attachment0 = flyAtt
   linVel.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
   linVel.RelativeTo = Enum.ActuatorRelativeTo.World
   linVel.ForceLimitMode = Enum.ForceLimitMode.Magnitude
   linVel.MaxForce = forceLimit
   linVel.VectorVelocity = root.AssemblyLinearVelocity
   linVel.Parent = root

   alignOrient = Instance.new("AlignOrientation")
   alignOrient.Name = "EliteAlignOrientation"
   alignOrient.Mode = Enum.OrientationAlignmentMode.OneAttachment
   alignOrient.Attachment0 = flyAtt
   alignOrient.AlignType = Enum.AlignType.AllAxes
   alignOrient.RigidityEnabled = false
   alignOrient.MaxTorque = forceLimit
   alignOrient.MaxAngularVelocity = math.huge
   alignOrient.Responsiveness = 60
   alignOrient.CFrame = (workspace.CurrentCamera and workspace.CurrentCamera.CFrame.Rotation) or root.CFrame.Rotation
   alignOrient.Parent = root

   currentVel = root.AssemblyLinearVelocity
   CreateMobileHud()

   flyDiedConn = humObj.Died:Connect(function()
      CleanFly()
   end)
end

local function GetYawBasis(camCF)
   local flatLook = Vector3.new(camCF.LookVector.X, 0, camCF.LookVector.Z)
   if flatLook.Magnitude > 1e-3 then
      flatLook = flatLook.Unit
   else
      local sign = (camCF.LookVector.Y < 0) and 1 or -1
      local flatUp = Vector3.new(camCF.UpVector.X, 0, camCF.UpVector.Z) * sign
      flatLook = (flatUp.Magnitude > 1e-3) and flatUp.Unit or Vector3.new(0, 0, -1)
   end
   local flatRight = flatLook:Cross(Vector3.yAxis).Unit
   return flatLook, flatRight
end

local function StartFly()
   local c, r, h = GetCharParts()
   if not (c and r and h and h.Health > 0) then return end

   SetupFlyConstraints(r, h)

   flyConn = RunService.Heartbeat:Connect(function(rawDt)
      local _, root, humNow = GetCharParts()
      local cam = workspace.CurrentCamera

      if not _f or not root or not humNow or humNow.Health <= 0 or not cam then
         CleanFly()
         return
      end

      if not linVel or not alignOrient or not linVel.Parent then
         SetupFlyConstraints(root, humNow)
         return
      end

      if not humNow.PlatformStand then humNow.PlatformStand = true end
      if humNow.AutoRotate then humNow.AutoRotate = false end

      local dt = math.min(rawDt, 0.1)
      local camCF = cam.CFrame
      local flatLook, flatRight = GetYawBasis(camCF)
      local moveDir = humNow.MoveDirection

      local forwardInput = moveDir:Dot(flatLook)
      local strafeInput = moveDir:Dot(flatRight)

      local verticalInput = 0
      if not UIS:GetFocusedTextBox() then
         if UIS:IsKeyDown(Enum.KeyCode.Space) then verticalInput += 1 end
         if UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.C) then
            verticalInput -= 1
         end
      end
      if mobileUp then verticalInput += 1 end
      if mobileDown then verticalInput -= 1 end
      verticalInput = math.clamp(verticalInput, -1, 1)

      local wishDir = (camCF.LookVector * forwardInput)
         + (camCF.RightVector * strafeInput)
         + (Vector3.yAxis * verticalInput)

      if wishDir.Magnitude > 1 then
         wishDir = wishDir.Unit
      end

      local targetVel = wishDir * _s
      local alpha = 1 - math.exp(-_flySmooth * dt)
      currentVel = currentVel:Lerp(targetVel, alpha)
      if currentVel.Magnitude < 0.05 and targetVel.Magnitude == 0 then
         currentVel = Vector3.zero
      end

      local forceLimit = math.max(root.AssemblyMass * 3000, 100000)
      linVel.MaxForce = forceLimit
      linVel.VectorVelocity = currentVel

      alignOrient.MaxTorque = forceLimit
      if _flyMode == "Camera Locked" then
         alignOrient.CFrame = camCF.Rotation
      else
         local baseYaw = CFrame.lookAlong(Vector3.zero, flatLook)
         local camDist = (camCF.Position - cam.Focus.Position).Magnitude
         if camDist < 1.5 then
            alignOrient.CFrame = baseYaw
         else
            local relVel = baseYaw:VectorToObjectSpace(currentVel)
            local speedRef = math.max(_s, 1)
            local fwdRatio = math.clamp(-relVel.Z / speedRef, -1, 1)
            local rightRatio = math.clamp(relVel.X / speedRef, -1, 1)
            alignOrient.CFrame = baseYaw * CFrame.Angles(-fwdRatio * math.rad(25), 0, -rightRatio * math.rad(20))
         end
      end
   end)
end

Tab:CreateToggle({
   Name = "Elite Flight",
   CurrentValue = false,
   Flag = "FlyToggle",
   Callback = function(Value)
      _f = Value
      Log("Flight: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
      if Value then
         StartFly()
      else
         CleanFly()
      end
   end,
})

Tab:CreateSlider({
   Name = "Fly Speed",
   Range = {10, 300},
   Increment = 1,
   Suffix = "SPS",
   CurrentValue = 50,
   Flag = "FlySpeed",
   Callback = function(Value)
      _s = Value
      Log("Flight Speed updated to " .. Value, "info")
   end,
})

Tab:CreateSlider({
   Name = "Fly Smoothness",
   Range = {4, 30},
   Increment = 1,
   Suffix = "Resp",
   CurrentValue = 16,
   Flag = "FlySmoothness",
   Callback = function(Value)
      _flySmooth = Value
   end,
})

Tab:CreateDropdown({
   Name = "Flight Orientation",
   Options = {"Camera Locked", "Dynamic Tilt"},
   CurrentOption = {"Camera Locked"},
   MultipleOptions = false,
   Flag = "FlyMode",
   Callback = function(Option)
      _flyMode = (type(Option) == "table" and Option[1]) or Option
   end,
})

Tab:CreateButton({
   Name = "UP (one stud)",
   Callback = function()
      local _, r = GetCharParts()
      if r then
         r.CFrame = r.CFrame + Vector3.new(0, 1, 0)
         Log("Position Adjusted: +1 Stud Up", "info")
      end
   end,
})

Tab:CreateButton({
   Name = "DOWN (one stud)",
   Callback = function()
      local _, r = GetCharParts()
      if r then
         r.CFrame = r.CFrame + Vector3.new(0, -1, 0)
         Log("Position Adjusted: -1 Stud Down", "info")
      end
   end,
})

Tab:CreateSection("Movement Physics")

-- [ 3. INF JUMP ENGINE ]
local function EnableInfJump()
   if infJumpConn then return end
   infJumpConn = UIS.JumpRequest:Connect(function()
      if not _ij or _f then return end
      local now = os.clock()
      if now - lastJumpTime < 0.18 then return end

      local _, _, h = GetCharParts()
      if h and h.Health > 0 and not h.PlatformStand then
         lastJumpTime = now
         h:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
         if h:GetState() == Enum.HumanoidStateType.Jumping then
            h:ChangeState(Enum.HumanoidStateType.Freefall)
         end
         h:ChangeState(Enum.HumanoidStateType.Jumping)
      end
   end)
end

local function DisableInfJump()
   if infJumpConn then
      infJumpConn:Disconnect()
      infJumpConn = nil
   end
end

Tab:CreateToggle({
   Name = "Elite Inf-Jump",
   CurrentValue = false,
   Flag = "InfJump",
   Callback = function(Value)
      _ij = Value
      Log("Infinite Jump: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
      if Value then
         EnableInfJump()
      else
         DisableInfJump()
      end
   end,
})

-- [ 4. NOCLIP ENGINE ]
local function ClearNoclipState(restoreCollisions)
   if noclipStepConn then noclipStepConn:Disconnect() noclipStepConn = nil end
   if noclipAddConn then noclipAddConn:Disconnect() noclipAddConn = nil end
   if noclipRemConn then noclipRemConn:Disconnect() noclipRemConn = nil end

   if restoreCollisions then
      for part, wasCollidable in pairs(origCanCollide) do
         if part and part.Parent then
            part.CanCollide = wasCollidable
         end
      end
   end

   table.clear(noclipParts)
   table.clear(origCanCollide)
end

local function RegisterNoclipPart(inst)
   if inst:IsA("BasePart") and origCanCollide[inst] == nil then
      origCanCollide[inst] = inst.CanCollide
      table.insert(noclipParts, inst)
      inst.CanCollide = false
   end
end

local function EnableNoclipForChar(charObj)
   ClearNoclipState(false)
   if not charObj then return end

   for _, desc in ipairs(charObj:GetDescendants()) do
      RegisterNoclipPart(desc)
   end

   noclipAddConn = charObj.DescendantAdded:Connect(RegisterNoclipPart)
   noclipRemConn = charObj.DescendantRemoving:Connect(function(desc)
      if origCanCollide[desc] ~= nil then
         origCanCollide[desc] = nil
         local idx = table.find(noclipParts, desc)
         if idx then table.remove(noclipParts, idx) end
      end
   end)

   noclipStepConn = RunService.Stepped:Connect(function()
      if not _nc then return end
      for i = #noclipParts, 1, -1 do
         local part = noclipParts[i]
         if part and part.Parent then
            if part.CanCollide then
               part.CanCollide = false
            end
         else
            table.remove(noclipParts, i)
            origCanCollide[part] = nil
         end
      end
   end)
end

Tab:CreateToggle({
   Name = "Elite Noclip",
   CurrentValue = false,
   Flag = "NoclipToggle",
   Callback = function(Value)
      _nc = Value
      Log("Noclip: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
      if Value then
         EnableNoclipForChar(LP.Character)
      else
         ClearNoclipState(true)
      end
   end,
})

-- [ 5. ELITE TP-WALK (Frame-Rate Normalized CFrame Speed) ]
local function EnableTPWalk()
   if tpWalkConn then tpWalkConn:Disconnect() end
   tpWalkConn = RunService.PreSimulation:Connect(function(rawDt)
      if not _tpWalk or _f then return end
      local _, root, humNow = GetCharParts()
      if root and humNow and humNow.Health > 0 and not humNow.Sit and humNow.MoveDirection.Magnitude > 0 then
         local dt = math.min(rawDt, 0.1)
         -- Equivalent to (_tpWalkSpeed / 10) per frame at 60 FPS
         root.CFrame = root.CFrame + (humNow.MoveDirection * (_tpWalkSpeed * 6) * dt)
      end
   end)
end

local function DisableTPWalk()
   if tpWalkConn then
      tpWalkConn:Disconnect()
      tpWalkConn = nil
   end
end

Tab:CreateSlider({
   Name = "Elite TP-Walk Speed",
   Range = {0, 10},
   Increment = 0.1,
   Suffix = "Mult",
   CurrentValue = 2,
   Flag = "TPWalkSpeed",
   Callback = function(Value)
      _tpWalkSpeed = Value
   end,
})

Tab:CreateToggle({
   Name = "Elite TP-Walk",
   CurrentValue = false,
   Flag = "TPWalkToggle",
   Callback = function(Value)
      _tpWalk = Value
      _G.TPWalkEnabled = Value
      if Value then
         Log("TP-Walk Enabled (Bypass Mode)", "success")
         EnableTPWalk()
      else
         DisableTPWalk()
         Log("TP-Walk Disabled", "info")
      end
   end,
})

-- [ 6. CHARACTER LIFECYCLE & RELOAD CLEANUP ]
table.insert(globalConns, LP.CharacterAdded:Connect(function(newChar)
   local r = newChar:WaitForChild("HumanoidRootPart", 10)
   local h = newChar:FindFirstChildOfClass("Humanoid") or newChar:WaitForChild("Humanoid", 10)
   if not (r and h) then return end

   defaultWS = h.WalkSpeed or 16
   defaultJP = h.JumpPower or 50
   defaultUseJP = h.UseJumpPower ~= false

   if customWS then
      h.WalkSpeed = customWS
   end
   if customJP then
      h.UseJumpPower = true
      h.JumpPower = customJP
   end

   if _nc then
      EnableNoclipForChar(newChar)
   end

   if _f then
      task.wait(0.1)
      if _f then StartFly() end
   end
end))

_G._EliteMovementCleanup = function()
   _f = false
   _nc = false
   _ij = false
   _tpWalk = false
   CleanFly()
   ClearNoclipState(true)
   DisableInfJump()
   DisableTPWalk()
   for _, conn in ipairs(globalConns) do
      if conn then conn:Disconnect() end
   end
   table.clear(globalConns)
end
