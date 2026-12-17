-- Movement.lua - Elite-Utility-Hub
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LP = Players.LocalPlayer
local Tab = _G.MoveTab

-- Capture default values safely
local char = LP.Character or LP.CharacterAdded:Wait()
local hum = char:WaitForChild("Humanoid")
local defaultWS = hum.WalkSpeed or 16
local defaultJP = hum.JumpPower or 50

-- States
local _f = false               -- Flight
local _s = 50                  -- Flight Speed
local _flySmooth = 14          -- Acceleration / Braking Responsiveness
local _flyMode = "Dynamic Tilt"-- "Dynamic Tilt" | "Camera Locked"
local _nc = false              -- Noclip
local _ij = false              -- Inf Jump
local canJump = true           -- Jump Debounce

-- Flight Physics Internals
local flyConn, charConn, diedConn
local flyAtt, linVel, alignOrient
local currentVel = Vector3.zero
local lastYawCF = CFrame.identity
local mobileUp, mobileDown = false, false
local mobileHud

-- [ 1. SPEED & JUMP SECTION ]
local SpeedSlider = Tab:CreateSlider({
   Name = "Elite Speed",
   Range = {16, 250},
   Increment = 1,
   Suffix = "SPS",
   CurrentValue = defaultWS,
   Flag = "SpeedSlider",
   Callback = function(Value)
      local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
      if h then
         h.WalkSpeed = Value
         _G.EliteLog("WalkSpeed set to " .. Value, "info")
      end
   end,
})

local JumpSlider = Tab:CreateSlider({
   Name = "Jump Power",
   Range = {50, 500},
   Increment = 1,
   Suffix = "Power",
   CurrentValue = defaultJP,
   Flag = "JumpSlider",
   Callback = function(Value)
      local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
      if h then
         h.JumpPower = Value
         _G.EliteLog("JumpPower set to " .. Value, "info")
      end
   end,
})

Tab:CreateButton({
   Name = "Reset to Game Defaults",
   Callback = function()
      local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
      if h then
         SpeedSlider:Set(defaultWS)
         JumpSlider:Set(defaultJP)
         _G.EliteLog("Movement stats reset to defaults", "success")
      end
   end,
})

Tab:CreateSection("Elite Flight System")

-- [ 2. PRODUCTION FLIGHT ENGINE ]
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
   if diedConn then diedConn:Disconnect() diedConn = nil end

   if linVel then linVel:Destroy() linVel = nil end
   if alignOrient then alignOrient:Destroy() alignOrient = nil end
   if flyAtt then flyAtt:Destroy() flyAtt = nil end

   DestroyMobileHud()
   currentVel = Vector3.zero

   local c = LP.Character
   local h = c and c:FindFirstChildOfClass("Humanoid")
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

   -- Stop looping walk/fall animations before locking posture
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

   flyAtt = Instance.new("Attachment")
   flyAtt.Name = "EliteFlyAttachment"
   flyAtt.Parent = root

   linVel = Instance.new("LinearVelocity")
   linVel.Name = "EliteLinearVelocity"
   linVel.Attachment0 = flyAtt
   linVel.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
   linVel.RelativeTo = Enum.ActuatorRelativeTo.World
   linVel.ForceLimitMode = Enum.ForceLimitMode.Magnitude
   linVel.MaxForce = math.max(root.AssemblyMass * 3000, 100000)
   linVel.VectorVelocity = root.AssemblyLinearVelocity
   linVel.Parent = root

   alignOrient = Instance.new("AlignOrientation")
   alignOrient.Name = "EliteAlignOrientation"
   alignOrient.Mode = Enum.OrientationAlignmentMode.OneAttachment
   alignOrient.Attachment0 = flyAtt
   alignOrient.AlignType = Enum.AlignType.AllAxes
   alignOrient.RigidityEnabled = false
   alignOrient.MaxTorque = math.max(root.AssemblyMass * 3000, 100000)
   alignOrient.MaxAngularVelocity = math.huge
   alignOrient.Responsiveness = 45
   alignOrient.CFrame = root.CFrame.Rotation
   alignOrient.Parent = root

   currentVel = root.AssemblyLinearVelocity
   local initFlat = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
   lastYawCF = (initFlat.Magnitude > 1e-3) and CFrame.lookAlong(Vector3.zero, initFlat.Unit) or CFrame.identity
   CreateMobileHud()

   diedConn = humObj.Died:Connect(function()
      CleanFly()
   end)
end

local function GetYawBasis(camCF)
   local flatLook = Vector3.new(camCF.LookVector.X, 0, camCF.LookVector.Z)
   if flatLook.Magnitude > 1e-3 then
      flatLook = flatLook.Unit
   else
      -- Camera pitched nearly ±90°: derive forward direction from UpVector
      local sign = (camCF.LookVector.Y < 0) and 1 or -1
      local flatUp = Vector3.new(camCF.UpVector.X, 0, camCF.UpVector.Z) * sign
      flatLook = (flatUp.Magnitude > 1e-3) and flatUp.Unit or Vector3.new(0, 0, -1)
   end
   local flatRight = flatLook:Cross(Vector3.yAxis).Unit
   return flatLook, flatRight
end

local function StartFly()
   local c = LP.Character
   local r = c and c:FindFirstChild("HumanoidRootPart")
   local h = c and c:FindFirstChildOfClass("Humanoid")
   if not (c and r and h and h.Health > 0) then return end

   SetupFlyConstraints(r, h)

   flyConn = RunService.Heartbeat:Connect(function(dt)
      local charNow = LP.Character
      local root = charNow and charNow:FindFirstChild("HumanoidRootPart")
      local humNow = charNow and charNow:FindFirstChildOfClass("Humanoid")
      local cam = workspace.CurrentCamera

      if not _f or not root or not humNow or humNow.Health <= 0 or not cam then
         CleanFly()
         return
      end

      if not linVel or not alignOrient or not linVel.Parent then
         SetupFlyConstraints(root, humNow)
         return
      end

      -- Keep Humanoid locked against gravity/seat interference
      if not humNow.PlatformStand then humNow.PlatformStand = true end
      if humNow.AutoRotate then humNow.AutoRotate = false end

      -- 1. Extract cross-platform input (WASD + Mobile Thumbstick + Gamepad)
      local camCF = cam.CFrame
      local flatLook, flatRight = GetYawBasis(camCF)
      local moveDir = humNow.MoveDirection

      local forwardInput = moveDir:Dot(flatLook)
      local strafeInput = moveDir:Dot(flatRight)

      -- 2. Vertical Ascend / Descend (Keyboard guarded against chat + Mobile HUD)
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

      -- 3. 3D Camera-relative wish vector (preserves analog thumbstick scaling)
      local wishDir = (camCF.LookVector * forwardInput)
         + (camCF.RightVector * strafeInput)
         + (Vector3.yAxis * verticalInput)

      if wishDir.Magnitude > 1 then
         wishDir = wishDir.Unit
      end

      local targetVel = wishDir * _s

      -- 4. Frame-rate independent exponential smoothing
      local alpha = 1 - math.exp(-_flySmooth * dt)
      currentVel = currentVel:Lerp(targetVel, alpha)
      if currentVel.Magnitude < 0.05 and targetVel.Magnitude == 0 then
         currentVel = Vector3.zero
      end

      linVel.MaxForce = math.max(root.AssemblyMass * 3000, 100000)
      linVel.VectorVelocity = currentVel

      -- 5. Smooth character orientation (Shift / Shift-Lock follows camera)
      local camDist = (camCF.Position - cam.Focus.Position).Magnitude
      local shiftLockOn = (UIS.MouseBehavior == Enum.MouseBehavior.LockCenter)
      local shiftHeld = not UIS:GetFocusedTextBox()
         and (UIS:IsKeyDown(Enum.KeyCode.LeftShift) or UIS:IsKeyDown(Enum.KeyCode.RightShift))
      local usingShift = shiftLockOn or shiftHeld

      if camDist < 1.5 then
         -- First-person: keep torso upright aligned to camera yaw
         lastYawCF = CFrame.lookAlong(Vector3.zero, flatLook)
         alignOrient.CFrame = lastYawCF
      elseif _flyMode == "Camera Locked" or usingShift then
         -- Shift active (or Camera Locked mode): body pitches & turns with camera
         lastYawCF = CFrame.lookAlong(Vector3.zero, flatLook)
         alignOrient.CFrame = camCF.Rotation
      else
         -- Free-camera flight: face movement direction, hold yaw when hovering
         local horizVel = Vector3.new(currentVel.X, 0, currentVel.Z)
         if horizVel.Magnitude > 1 then
            local targetYaw = CFrame.lookAlong(Vector3.zero, horizVel.Unit)
            lastYawCF = lastYawCF:Lerp(targetYaw, math.clamp(1 - math.exp(-10 * dt), 0, 1))
         end

         local relVel = lastYawCF:VectorToObjectSpace(currentVel)
         local speedRef = math.max(_s, 1)
         local fwdRatio = math.clamp(-relVel.Z / speedRef, -1, 1)
         local rightRatio = math.clamp(relVel.X / speedRef, -1, 1)
         local pitchAngle = -fwdRatio * math.rad(25)
         local rollAngle = -rightRatio * math.rad(20)
         alignOrient.CFrame = lastYawCF * CFrame.Angles(pitchAngle, 0, rollAngle)
      end
      end
   end)
end

-- Re-engage cleanly if player respawns while Flight toggle is still ON
charConn = LP.CharacterAdded:Connect(function(newChar)
   if _f then
      newChar:WaitForChild("HumanoidRootPart", 10)
      newChar:WaitForChild("Humanoid", 10)
      task.wait(0.1)
      if _f then StartFly() end
   end
end)

Tab:CreateToggle({
   Name = "Elite Flight",
   CurrentValue = false,
   Flag = "FlyToggle",
   Callback = function(Value)
      _f = Value
      _G.EliteLog("Flight: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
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
      _G.EliteLog("Flight Speed updated to " .. Value, "info")
   end,
})

Tab:CreateSlider({
   Name = "Fly Smoothness",
   Range = {4, 30},
   Increment = 1,
   Suffix = "Resp",
   CurrentValue = 14,
   Flag = "FlySmoothness",
   Callback = function(Value)
      _flySmooth = Value
   end,
})

Tab:CreateDropdown({
   Name = "Flight Orientation",
   Options = {"Dynamic Tilt", "Camera Locked"},
   CurrentOption = {"Dynamic Tilt"},
   MultipleOptions = false,
   Flag = "FlyMode",
   Callback = function(Option)
      _flyMode = (type(Option) == "table" and Option[1]) or Option
   end,
})

Tab:CreateButton({
   Name = "UP (one stud)",
   Callback = function()
      local r = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
      if r then
         r.CFrame = r.CFrame + Vector3.new(0, 1, 0)
         _G.EliteLog("Position Adjusted: +1 Stud Up", "info")
      end
   end,
})

Tab:CreateButton({
   Name = "DOWN (one stud)",
   Callback = function()
      local r = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
      if r then
         r.CFrame = r.CFrame + Vector3.new(0, -1, 0)
         _G.EliteLog("Position Adjusted: -1 Stud Down", "info")
      end
   end,
})

Tab:CreateSection("Movement Physics")

-- [ 3. INF JUMP ENGINE ]
UIS.JumpRequest:Connect(function()
   if _ij and canJump then
      local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
      if h then
         canJump = false
         h:ChangeState(Enum.HumanoidStateType.Jumping)
         task.wait(0.25)
         canJump = true
      end
   end
end)

Tab:CreateToggle({
   Name = "Elite Inf-Jump",
   CurrentValue = false,
   Flag = "InfJump",
   Callback = function(Value)
      _ij = Value
      _G.EliteLog("Infinite Jump: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
   end,
})

-- [ 4. NOCLIP ENGINE ]
RunService.Stepped:Connect(function()
   if _nc then
      local c = LP.Character
      if c then
         for _, part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") and part.CanCollide then
               part.CanCollide = false
            end
         end
      end
   end
end)

Tab:CreateToggle({
   Name = "Elite Noclip",
   CurrentValue = false,
   Flag = "NoclipToggle",
   Callback = function(Value)
      _nc = Value
      _G.EliteLog("Noclip: " .. (Value and "Enabled" or "Disabled"), Value and "success" or "warn")
      if not Value then
         local c = LP.Character
         if c then
            for _, p in ipairs(c:GetDescendants()) do
               if p:IsA("BasePart") then p.CanCollide = true end
            end
         end
      end
   end,
})

-- ELITE TP-WALK (CFrame Speed)
local TPWalkConnection
local TPWalkSpeed = 2

Tab:CreateSlider({
   Name = "Elite TP-Walk Speed",
   Range = {0, 10},
   Increment = 0.1,
   Suffix = "Mult",
   CurrentValue = 2,
   Callback = function(Value)
      TPWalkSpeed = Value
   end,
})

Tab:CreateToggle({
   Name = "Elite TP-Walk",
   CurrentValue = false,
   Callback = function(Value)
      _G.TPWalkEnabled = Value
      if TPWalkConnection then TPWalkConnection:Disconnect() TPWalkConnection = nil end

      if Value then
         _G.EliteLog("TP-Walk Enabled", "success")
         TPWalkConnection = RunService.PreSimulation:Connect(function()
            local Char = LP.Character
            local Root = Char and Char:FindFirstChild("HumanoidRootPart")
            local Hum = Char and Char:FindFirstChildOfClass("Humanoid")

            if Root and Hum and Hum.MoveDirection.Magnitude > 0 then
               Root.CFrame = Root.CFrame + (Hum.MoveDirection * (TPWalkSpeed / 10))
            end
         end)
      else
         _G.EliteLog("TP-Walk Disabled", "info")
      end
   end,
})
