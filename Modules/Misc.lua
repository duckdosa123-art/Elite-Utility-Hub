-- Misc.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local StarterGui = game:GetService("StarterGui")
local HttpService = game:GetService("HttpService")
local UIS = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local CoreGui = game:GetService("CoreGui")
local SoundService = game:GetService("SoundService")
local TextChatService = game:GetService("TextChatService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local Stats = game:GetService("Stats")
local VirtualUser = game:GetService("VirtualUser")
local VirtualInputManager = pcall(function() return game:GetService("VirtualInputManager") end)
   and game:GetService("VirtualInputManager") or nil

local LP = Players.LocalPlayer
local Tab = _G.MiscTab
if not Tab then return warn("Elite-Hub: MiscTab not found!") end

-- Clean up previous execution on reload
if type(_G._EliteMiscCleanup) == "function" then
   pcall(_G._EliteMiscCleanup)
end

local function Log(msg, level)
   if type(_G.EliteLog) == "function" then
      pcall(_G.EliteLog, msg, level)
   end
end

local function GetGuiParent()
   return (gethui and gethui()) or CoreGui
end

local function GetHttpRequestFn()
   return request or http_request or (syn and syn.request) or (fluxus and fluxus.request) or (http and http.request)
end

local function GetClipboardFn()
   return setclipboard or toclipboard or (Clipboard and Clipboard.set)
end

local function BruteNotify(title, text, duration)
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

local function BruteExecute(name, func, notifyOnSuccess)
   task.spawn(function()
      local ok, err = pcall(func)
      if ok then
         if notifyOnSuccess then
            BruteNotify("Elite Hub", name .. " executed!")
         end
      else
         BruteNotify("Elite Hub: Error", name .. " failed!")
         Log(name .. " Error: " .. tostring(err), "error")
      end
   end)
end

-- [ STATES ]
local _aafk = false
local _autoclick = false
local _cps = 10
local _antifling = false
local _antivoid = false
local _antiseat = false
local _chatlog = false
local _fpsEnabled = false
local _autoRejoin = false
local _instantPrompt = false
local _freecam = false
local _freecamSpeed = 48
local _isHopping = false
local _isSniping = false

-- Watchers States
local _proxWatcher = false
local _proxRadius = 45
local _staffWatcher = false
local _friendWatcher = false
local _friendConflictMode = "Protect Whitelisted (Warn)"
local _friendAction = "Auto-Hop"

local _jobIdInput = ""
local _sniperUserInput = ""
local SniperStatusPara = nil
local globalConns = {}

local TriggerSmartServerHop

-- [ 1. CHAT LOGGER ]
local chatConns = {}

local function FormatChatMessage(senderName, senderDisplay, msg)
   local tag = (senderDisplay and senderDisplay ~= senderName)
      and string.format("%s (@%s)", senderDisplay, senderName)
      or senderName
   local line = string.format("[CHAT] %s: %s", tag, msg)
   print(line)
   Log(line, "info")
end

local function DisableChatLogger()
   for _, c in ipairs(chatConns) do
      if c then c:Disconnect() end
   end
   table.clear(chatConns)
end

local function EnableChatLogger()
   DisableChatLogger()
   if TextChatService.ChatVersion == Enum.ChatVersion.TextChatService then
      table.insert(chatConns, TextChatService.MessageReceived:Connect(function(textMsg)
         if not _chatlog then return end
         local src = textMsg.TextSource
         local plr = src and Players:GetPlayerByUserId(src.UserId)
         if plr then
            FormatChatMessage(plr.Name, plr.DisplayName, textMsg.Text)
         end
      end))
   else
      local function hookPlayer(plr)
         table.insert(chatConns, plr.Chatted:Connect(function(msg)
            if _chatlog then
               FormatChatMessage(plr.Name, plr.DisplayName, msg)
            end
         end))
      end
      for _, p in ipairs(Players:GetPlayers()) do hookPlayer(p) end
      table.insert(chatConns, Players.PlayerAdded:Connect(hookPlayer))
   end
end

-- [ 2. AUTO-CLICKER ]
local clickThread = nil

local function PerformLeftClick()
   local cam = workspace.CurrentCamera
   local clickPos = (UIS.TouchEnabled and cam) and (cam.ViewportSize * 0.5) or UIS:GetMouseLocation()
   if type(mouse1click) == "function" then
      mouse1click()
   elseif VirtualInputManager then
      VirtualInputManager:SendMouseButtonEvent(clickPos.X, clickPos.Y, 0, true, game, 1)
      VirtualInputManager:SendMouseButtonEvent(clickPos.X, clickPos.Y, 0, false, game, 1)
   else
      local cf = cam and cam.CFrame or CFrame.new()
      VirtualUser:CaptureController()
      VirtualUser:ClickButton1(Vector2.new(clickPos.X, clickPos.Y), cf)
   end
end

local function StartAutoClicker()
   if clickThread then return end
   clickThread = task.spawn(function()
      while _autoclick do
         if not UIS:GetFocusedTextBox() then
            pcall(PerformLeftClick)
         end
         task.wait(1 / math.max(_cps, 1))
      end
      clickThread = nil
   end)
end

-- [ 3. ANTI-FLING GUARD ]
local antiFlingStepConn, antiFlingHeartConn
local antiFlingOrigCollide = setmetatable({}, { __mode = "k" })
local lastFlingSafeCF = nil

local function DisableAntiFling()
   if antiFlingStepConn then antiFlingStepConn:Disconnect() antiFlingStepConn = nil end
   if antiFlingHeartConn then antiFlingHeartConn:Disconnect() antiFlingHeartConn = nil end
   for part, wasCollide in pairs(antiFlingOrigCollide) do
      if part and part.Parent then part.CanCollide = wasCollide end
   end
   table.clear(antiFlingOrigCollide)
   lastFlingSafeCF = nil
end

local function EnableAntiFling()
   DisableAntiFling()
   antiFlingStepConn = RunService.Stepped:Connect(function()
      if not _antifling then return end
      for _, plr in ipairs(Players:GetPlayers()) do
         if plr ~= LP and plr.Character then
            local root = plr.Character:FindFirstChild("HumanoidRootPart")
            local dangerous = root and (
               root.AssemblyLinearVelocity.Magnitude > 65
               or root.AssemblyAngularVelocity.Magnitude > 35
            )
            for _, part in ipairs(plr.Character:GetDescendants()) do
               if part:IsA("BasePart") then
                  if dangerous then
                     if antiFlingOrigCollide[part] == nil then
                        antiFlingOrigCollide[part] = part.CanCollide
                     end
                     part.CanCollide = false
                  elseif antiFlingOrigCollide[part] ~= nil then
                     part.CanCollide = antiFlingOrigCollide[part]
                     antiFlingOrigCollide[part] = nil
                  end
               end
            end
         end
      end
   end)

   antiFlingHeartConn = RunService.Heartbeat:Connect(function()
      if not _antifling then return end
      local char = LP.Character
      local r = char and char:FindFirstChild("HumanoidRootPart")
      local h = char and char:FindFirstChildOfClass("Humanoid")
      if not (r and h and h.Health > 0) then
         lastFlingSafeCF = nil
         return
      end

      local linMag = r.AssemblyLinearVelocity.Magnitude
      local angMag = r.AssemblyAngularVelocity.Magnitude
      if angMag > 50 then r.AssemblyAngularVelocity = Vector3.zero end

      if linMag < 120 and angMag < 20 then
         lastFlingSafeCF = r.CFrame
      elseif linMag > 260 and not h.PlatformStand then
         r.AssemblyLinearVelocity = Vector3.zero
         r.AssemblyAngularVelocity = Vector3.zero
         if lastFlingSafeCF then r.CFrame = lastFlingSafeCF end
      end
   end)
end

-- [ 4. DYNAMIC ANTI-VOID ]
local antiVoidConn = nil
local lastGroundedCF = nil
local lastVoidRecover = 0

local function DisableAntiVoid()
   if antiVoidConn then antiVoidConn:Disconnect() antiVoidConn = nil end
   lastGroundedCF = nil
end

local function EnableAntiVoid()
   DisableAntiVoid()
   antiVoidConn = RunService.Heartbeat:Connect(function()
      if not _antivoid then return end
      local char = LP.Character
      local r = char and char:FindFirstChild("HumanoidRootPart")
      local h = char and char:FindFirstChildOfClass("Humanoid")
      if not (r and h and h.Health > 0) then return end

      local destroyY = workspace.FallenPartsDestroyHeight
      if destroyY ~= destroyY then destroyY = -500 end
      local triggerY = destroyY + 25

      if h.FloorMaterial ~= Enum.Material.Air and r.Position.Y > triggerY + 10 and r.AssemblyLinearVelocity.Magnitude < 100 then
         lastGroundedCF = r.CFrame
      end

      if not h.PlatformStand and r.Position.Y <= triggerY then
         local now = os.clock()
         if now - lastVoidRecover >= 0.75 then
            lastVoidRecover = now
            r.AssemblyLinearVelocity = Vector3.zero
            r.AssemblyAngularVelocity = Vector3.zero
            if lastGroundedCF then
               r.CFrame = lastGroundedCF + Vector3.new(0, 3, 0)
            else
               r.CFrame = CFrame.new(r.Position.X, math.max(destroyY + 80, 25), r.Position.Z)
            end
            Log("Anti-Void recovered character!", "warn")
         end
      end
   end)
end

-- [ 5. ANTI-SEAT / ANTI-GRAB ]
local antiSeatConns = {}
local origSeatTouch = setmetatable({}, { __mode = "k" })

local function DisableAntiSeat()
   for _, c in ipairs(antiSeatConns) do if c then c:Disconnect() end end
   table.clear(antiSeatConns)
   for seat, wasTouch in pairs(origSeatTouch) do
      if seat and seat.Parent then seat.CanTouch = wasTouch end
   end
   table.clear(origSeatTouch)
end

local function LockSeat(inst)
   if inst:IsA("Seat") or inst:IsA("VehicleSeat") then
      if origSeatTouch[inst] == nil then origSeatTouch[inst] = inst.CanTouch end
      inst.CanTouch = false
   end
end

local function EnableAntiSeat()
   DisableAntiSeat()
   for _, d in ipairs(workspace:GetDescendants()) do LockSeat(d) end
   table.insert(antiSeatConns, workspace.DescendantAdded:Connect(function(d)
      if _antiseat then LockSeat(d) end
   end))

   local function hookHum(char)
      local h = char and (char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5))
      if not h then return end
      if h.Sit then h.Sit = false end
      table.insert(antiSeatConns, h:GetPropertyChangedSignal("Sit"):Connect(function()
         if _antiseat and h.Sit then
            h.Sit = false
            h:ChangeState(Enum.HumanoidStateType.GettingUp)
         end
      end))
   end
   if LP.Character then hookHum(LP.Character) end
   table.insert(antiSeatConns, LP.CharacterAdded:Connect(hookHum))
end

-- [ 6. FRIENDS WHITELIST, STAFF & PROXIMITY WATCHER ]
local friendsList = {}
local friendOptionToId = {}
local friendIdsSet = {}
local whitelistedFriends = {}
local FriendsDropdown = nil

local proxHeartbeatConn = nil
local proxInsideState = {}
local proxAlertCooldown = {}
local watcherConns = {}
local alertedStaff = {}
local handledFriendAlert = {}

local STAFF_ROLE_KEYWORDS = { "admin", "mod", "staff", "owner", "dev", "developer", "founder", "creator", "manager" }

local function LoadFriendsAsync()
   table.clear(friendsList)
   table.clear(friendOptionToId)
   table.clear(friendIdsSet)

   local ok, err = pcall(function()
      local pages = Players:GetFriendsAsync(LP.UserId)
      while true do
         for _, item in ipairs(pages:GetCurrentPage()) do
            local label = (item.DisplayName ~= item.Username)
               and string.format("%s (@%s)", item.DisplayName, item.Username)
               or ("@" .. item.Username)
            table.insert(friendsList, {
               Id = item.Id,
               Username = item.Username,
               DisplayName = item.DisplayName,
               Label = label,
            })
            friendOptionToId[label] = item.Id
            friendIdsSet[item.Id] = true
         end
         if pages.IsFinished then break end
         pages:AdvanceToNextPageAsync()
      end
   end)

   if not ok then
      Log("Failed to load friends: " .. tostring(err), "warn")
      return {}
   end

   local labels = {}
   for _, f in ipairs(friendsList) do table.insert(labels, f.Label) end
   table.sort(labels)
   return labels
end

local function IsStaffPlayer(plr)
   if plr == LP then return false end
   if game.CreatorType == Enum.CreatorType.User and plr.UserId == game.CreatorId then
      return true, "Game Owner"
   elseif game.CreatorType == Enum.CreatorType.Group and game.CreatorId > 0 then
      local rankOk, rank = pcall(plr.GetRankInGroup, plr, game.CreatorId)
      local roleOk, role = pcall(plr.GetRoleInGroup, plr, game.CreatorId)
      local roleStr = (roleOk and type(role) == "string") and role or ""
      local lowerRole = string.lower(roleStr)
      for _, kw in ipairs(STAFF_ROLE_KEYWORDS) do
         if string.find(lowerRole, kw, 1, true) then
            return true, roleStr
         end
      end
      if rankOk and rank >= 200 then
         return true, (roleStr ~= "" and roleStr or ("Rank " .. rank))
      end
   end
   return false, nil
end

local function CheckWhitelistedFriendPresent()
   for _, p in ipairs(Players:GetPlayers()) do
      if p ~= LP and whitelistedFriends[p.UserId] then
         return p
      end
   end
   return nil
end

local function EvaluateFriendPlayer(plr)
   if not _friendWatcher or plr == LP then return end
   if not friendIdsSet[plr.UserId] then return end

   if whitelistedFriends[plr.UserId] then
      Log("Whitelisted friend in server: " .. plr.DisplayName, "info")
      return
   end

   local now = os.clock()
   if handledFriendAlert[plr.UserId] and (now - handledFriendAlert[plr.UserId]) < 15 then
      return
   end
   handledFriendAlert[plr.UserId] = now

   local wlPresent = CheckWhitelistedFriendPresent()
   if wlPresent and _friendConflictMode == "Protect Whitelisted (Warn)" then
      local msg = string.format(
         "Non-whitelisted friend %s joined! Staying because whitelisted friend %s is here.",
         plr.DisplayName, wlPresent.DisplayName
      )
      BruteNotify("Friend Watcher Conflict", msg, 5)
      Log(msg, "warn")
      return
   end

   local msg = "Non-whitelisted friend detected: " .. plr.DisplayName .. " (@" .. plr.Name .. ")"
   if _friendAction == "Alert Only" then
      BruteNotify("Friend Watcher", msg, 4)
      Log(msg, "warn")
   elseif _friendAction == "Auto-Hop" then
      BruteNotify("Friend Watcher", msg .. " — Hopping server!", 3)
      Log(msg .. " — Auto-hopping...", "warn")
      if TriggerSmartServerHop then TriggerSmartServerHop() end
   elseif _friendAction == "Leave Game" then
      Log(msg .. " — Leaving experience...", "warn")
      LP:Kick("\n[Elite Friend Watcher] " .. msg)
   end
end

local function CheckStaffPlayer(plr)
   if not _staffWatcher or plr == LP or alertedStaff[plr.UserId] then return end
   task.spawn(function()
      local isStaff, role = IsStaffPlayer(plr)
      if isStaff and _staffWatcher and plr.Parent and not alertedStaff[plr.UserId] then
         alertedStaff[plr.UserId] = true
         local msg = string.format("Staff detected: %s (%s)", plr.DisplayName, role)
         BruteNotify("Staff Watcher Alert", msg, 5)
         Log(msg, "warn")
      end
   end)
end

local function RefreshWatchers()
   if proxHeartbeatConn then proxHeartbeatConn:Disconnect() proxHeartbeatConn = nil end
   for _, c in ipairs(watcherConns) do if c then c:Disconnect() end end
   table.clear(watcherConns)
   table.clear(proxInsideState)

   if not (_proxWatcher or _staffWatcher or _friendWatcher) then
      table.clear(alertedStaff)
      return
   end

   if _staffWatcher or _friendWatcher then
      for _, p in ipairs(Players:GetPlayers()) do
         if _staffWatcher then CheckStaffPlayer(p) end
         if _friendWatcher then EvaluateFriendPlayer(p) end
      end

      table.insert(watcherConns, Players.PlayerAdded:Connect(function(p)
         if _staffWatcher then CheckStaffPlayer(p) end
         if _friendWatcher then EvaluateFriendPlayer(p) end
      end))

      table.insert(watcherConns, Players.PlayerRemoving:Connect(function(p)
         proxInsideState[p.UserId] = nil
         proxAlertCooldown[p.UserId] = nil
         alertedStaff[p.UserId] = nil
      end))
   end

   if _proxWatcher then
      proxHeartbeatConn = RunService.Heartbeat:Connect(function()
         if not _proxWatcher then return end
         local myRoot = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
         if not myRoot then return end

         local now = os.clock()
         for _, p in ipairs(Players:GetPlayers()) do
            if p ~= LP and p.Character then
               local theirRoot = p.Character:FindFirstChild("HumanoidRootPart")
               if theirRoot then
                  local dist = (theirRoot.Position - myRoot.Position).Magnitude
                  local inside = dist <= _proxRadius
                  if inside and not proxInsideState[p.UserId] then
                     proxInsideState[p.UserId] = true
                     local last = proxAlertCooldown[p.UserId] or 0
                     if now - last >= 25 then
                        proxAlertCooldown[p.UserId] = now
                        Log(string.format("[Proximity] %s entered (%d studs)", p.DisplayName, math.floor(dist)), "info")
                     end
                  elseif not inside and dist > (_proxRadius + 8) then
                     proxInsideState[p.UserId] = false
                  end
               end
            end
         end
      end)
   end
end

-- [ 7. INSTANT PROXIMITY PROMPT ]
local promptOrigHold = setmetatable({}, { __mode = "k" })
local promptConn = nil

local function ApplyInstantPrompt(prompt)
   if prompt:IsA("ProximityPrompt") then
      if promptOrigHold[prompt] == nil then
         promptOrigHold[prompt] = prompt.HoldDuration
      end
      prompt.HoldDuration = 0
   end
end

local function DisableInstantPrompt()
   if promptConn then promptConn:Disconnect() promptConn = nil end
   for prompt, origHold in pairs(promptOrigHold) do
      if prompt and prompt.Parent then
         prompt.HoldDuration = origHold
      end
   end
   table.clear(promptOrigHold)
end

local function EnableInstantPrompt()
   DisableInstantPrompt()
   for _, d in ipairs(workspace:GetDescendants()) do
      if d:IsA("ProximityPrompt") then ApplyInstantPrompt(d) end
   end
   promptConn = ProximityPromptService.PromptShown:Connect(function(prompt)
      if _instantPrompt then ApplyInstantPrompt(prompt) end
   end)
end

-- [ 8. FREECAM (MOBILE + PC) ]
local freecamConn = nil
local freecamInputConns = {}
local freecamTouchGui = nil
local freecamState = {
   pos = Vector3.zero,
   targetPos = Vector3.zero,
   yaw = 0,
   pitch = 0,
   targetYaw = 0,
   targetPitch = 0,
   rmbDown = false,
   stickVec = Vector2.zero,
   mobileUp = false,
   mobileDown = false,
   origType = nil,
   origSubject = nil,
   origWS = nil,
   origJP = nil,
   origUseJP = nil,
   origMouseBehavior = nil,
}

local function DestroyFreecamTouchGui()
   freecamState.stickVec = Vector2.zero
   freecamState.mobileUp = false
   freecamState.mobileDown = false
   if freecamTouchGui then
      freecamTouchGui:Destroy()
      freecamTouchGui = nil
   end
end

local function BuildFreecamTouchGui()
   if not UIS.TouchEnabled or freecamTouchGui then return end
   local sg = Instance.new("ScreenGui")
   sg.Name = "EliteFreecamTouchHUD"
   sg.ResetOnSpawn = false
   sg.DisplayOrder = -1
   pcall(function() sg.Parent = GetGuiParent() end)
   if not sg.Parent then sg.Parent = LP:WaitForChild("PlayerGui") end
   freecamTouchGui = sg

   local padRadius = 56
   local pad = Instance.new("Frame")
   pad.Size = UDim2.fromOffset(padRadius * 2, padRadius * 2)
   pad.Position = UDim2.new(0, 88, 1, -108)
   pad.AnchorPoint = Vector2.new(0.5, 0.5)
   pad.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
   pad.BackgroundTransparency = 0.45
   pad.Active = true
   pad.Parent = sg

   local padCorner = Instance.new("UICorner")
   padCorner.CornerRadius = UDim.new(1, 0)
   padCorner.Parent = pad

   local padStroke = Instance.new("UIStroke")
   padStroke.Color = Color3.fromRGB(95, 160, 255)
   padStroke.Thickness = 1.5
   padStroke.Transparency = 0.3
   padStroke.Parent = pad

   local knob = Instance.new("Frame")
   knob.Size = UDim2.fromOffset(44, 44)
   knob.Position = UDim2.fromScale(0.5, 0.5)
   knob.AnchorPoint = Vector2.new(0.5, 0.5)
   knob.BackgroundColor3 = Color3.fromRGB(95, 160, 255)
   knob.BackgroundTransparency = 0.2
   knob.Parent = pad
   local kCorner = Instance.new("UICorner")
   kCorner.CornerRadius = UDim.new(1, 0)
   kCorner.Parent = knob

   local stickTouch = nil
   local function updateStick(pos2d)
      local center = pad.AbsolutePosition + (pad.AbsoluteSize * 0.5)
      local delta = Vector2.new(pos2d.X, pos2d.Y) - center
      local mag = delta.Magnitude
      local clamped = (mag > padRadius) and (delta.Unit * padRadius) or delta
      knob.Position = UDim2.new(0.5, clamped.X, 0.5, clamped.Y)
      freecamState.stickVec = clamped / padRadius
   end

   table.insert(freecamInputConns, pad.InputBegan:Connect(function(input)
      if input.UserInputType == Enum.UserInputType.Touch and not stickTouch then
         stickTouch = input
         updateStick(input.Position)
      end
   end))

   table.insert(freecamInputConns, UIS.TouchMoved:Connect(function(input)
      if input == stickTouch then updateStick(input.Position) end
   end))

   table.insert(freecamInputConns, UIS.TouchEnded:Connect(function(input)
      if input == stickTouch then
         stickTouch = nil
         knob.Position = UDim2.fromScale(0.5, 0.5)
         freecamState.stickVec = Vector2.zero
      end
   end))

   local function makeVertBtn(label, yOff, setter)
      local btn = Instance.new("TextButton")
      btn.Size = UDim2.fromOffset(56, 56)
      btn.Position = UDim2.new(1, -78, 1, yOff)
      btn.AnchorPoint = Vector2.new(0.5, 0.5)
      btn.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
      btn.BackgroundTransparency = 0.25
      btn.Text = label
      btn.TextColor3 = Color3.new(1, 1, 1)
      btn.TextSize = 20
      btn.Font = Enum.Font.GothamBold
      btn.AutoButtonColor = false
      btn.Parent = sg

      local c = Instance.new("UICorner")
      c.CornerRadius = UDim.new(1, 0)
      c.Parent = btn

      local st = Instance.new("UIStroke")
      st.Color = Color3.fromRGB(95, 160, 255)
      st.Thickness = 1.5
      st.Transparency = 0.35
      st.Parent = btn

      btn.InputBegan:Connect(function(input)
         if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            btn.BackgroundTransparency = 0.05
            setter(true)
         end
      end)
      local function rel()
         btn.BackgroundTransparency = 0.25
         setter(false)
      end
      btn.InputEnded:Connect(rel)
      btn.MouseLeave:Connect(rel)
   end

   makeVertBtn("▲", -175, function(v) freecamState.mobileUp = v end)
   makeVertBtn("▼", -105, function(v) freecamState.mobileDown = v end)
end

local function DisableFreecam()
   if freecamConn then freecamConn:Disconnect() freecamConn = nil end
   for _, c in ipairs(freecamInputConns) do if c then c:Disconnect() end end
   table.clear(freecamInputConns)
   DestroyFreecamTouchGui()

   local cam = workspace.CurrentCamera
   if cam then
      cam.CameraType = freecamState.origType or Enum.CameraType.Custom
      if freecamState.origSubject and freecamState.origSubject.Parent then
         cam.CameraSubject = freecamState.origSubject
      end
   end

   pcall(function()
      if freecamState.origMouseBehavior then
         UIS.MouseBehavior = freecamState.origMouseBehavior
      end
   end)

   local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
   if h then
      if freecamState.origWS then h.WalkSpeed = freecamState.origWS end
      if freecamState.origJP then h.JumpPower = freecamState.origJP end
      if freecamState.origUseJP ~= nil then h.UseJumpPower = freecamState.origUseJP end
   end
   freecamState.rmbDown = false
end

local function EnableFreecam()
   DisableFreecam()
   local cam = workspace.CurrentCamera
   if not cam then return end

   freecamState.origType = cam.CameraType
   freecamState.origSubject = cam.CameraSubject
   freecamState.origMouseBehavior = UIS.MouseBehavior

   local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
   if h then
      freecamState.origWS = h.WalkSpeed
      freecamState.origJP = h.JumpPower
      freecamState.origUseJP = h.UseJumpPower
      h.WalkSpeed = 0
      h.UseJumpPower = true
      h.JumpPower = 0
   end

   local cf = cam.CFrame
   local rx, ry = cf:ToOrientation()
   freecamState.pos = cf.Position
   freecamState.targetPos = cf.Position
   freecamState.pitch = math.clamp(rx, -math.rad(85), math.rad(85))
   freecamState.yaw = ry
   freecamState.targetPitch = freecamState.pitch
   freecamState.targetYaw = freecamState.yaw

   cam.CameraType = Enum.CameraType.Scriptable
   BuildFreecamTouchGui()

   local lookTouch = nil
   table.insert(freecamInputConns, UIS.InputBegan:Connect(function(input, gpe)
      if not _freecam then return end
      if input.UserInputType == Enum.UserInputType.MouseButton2 and not gpe then
         freecamState.rmbDown = true
         UIS.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
      elseif input.UserInputType == Enum.UserInputType.Touch and not gpe and not lookTouch then
         lookTouch = input
      end
   end))

   table.insert(freecamInputConns, UIS.InputEnded:Connect(function(input)
      if input.UserInputType == Enum.UserInputType.MouseButton2 then
         freecamState.rmbDown = false
         UIS.MouseBehavior = Enum.MouseBehavior.Default
      elseif input == lookTouch then
         lookTouch = nil
      end
   end))

   table.insert(freecamInputConns, UIS.InputChanged:Connect(function(input)
      if not _freecam then return end
      if input.UserInputType == Enum.UserInputType.MouseMovement and freecamState.rmbDown then
         local sens = 0.004
         freecamState.targetYaw -= input.Delta.X * sens
         freecamState.targetPitch = math.clamp(freecamState.targetPitch - input.Delta.Y * sens, -math.rad(85), math.rad(85))
      elseif input.UserInputType == Enum.UserInputType.MouseWheel then
         _freecamSpeed = math.clamp(_freecamSpeed + input.Position.Z * 6, 8, 250)
      elseif input == lookTouch then
         local sens = 0.006
         freecamState.targetYaw -= input.Delta.X * sens
         freecamState.targetPitch = math.clamp(freecamState.targetPitch - input.Delta.Y * sens, -math.rad(85), math.rad(85))
      end
   end))

   freecamConn = RunService.RenderStepped:Connect(function(rawDt)
      local c = workspace.CurrentCamera
      if not _freecam or not c then
         DisableFreecam()
         return
      end
      if c.CameraType ~= Enum.CameraType.Scriptable then
         c.CameraType = Enum.CameraType.Scriptable
      end

      local dt = math.min(rawDt, 0.1)
      local fwd, right, up = 0, 0, 0

      if not UIS:GetFocusedTextBox() then
         if UIS:IsKeyDown(Enum.KeyCode.W) or UIS:IsKeyDown(Enum.KeyCode.Up) then fwd += 1 end
         if UIS:IsKeyDown(Enum.KeyCode.S) or UIS:IsKeyDown(Enum.KeyCode.Down) then fwd -= 1 end
         if UIS:IsKeyDown(Enum.KeyCode.D) or UIS:IsKeyDown(Enum.KeyCode.Right) then right += 1 end
         if UIS:IsKeyDown(Enum.KeyCode.A) or UIS:IsKeyDown(Enum.KeyCode.Left) then right -= 1 end
         if UIS:IsKeyDown(Enum.KeyCode.E) or UIS:IsKeyDown(Enum.KeyCode.Space) then up += 1 end
         if UIS:IsKeyDown(Enum.KeyCode.Q) or UIS:IsKeyDown(Enum.KeyCode.LeftControl) then up -= 1 end
      end

      right += freecamState.stickVec.X
      fwd -= freecamState.stickVec.Y
      if freecamState.mobileUp then up += 1 end
      if freecamState.mobileDown then up -= 1 end

      local speedMult = UIS:IsKeyDown(Enum.KeyCode.LeftShift) and 2.5 or 1
      local alpha = 1 - math.exp(-16 * dt)

      freecamState.yaw = freecamState.yaw + (freecamState.targetYaw - freecamState.yaw) * alpha
      freecamState.pitch = freecamState.pitch + (freecamState.targetPitch - freecamState.pitch) * alpha

      local rot = CFrame.fromOrientation(freecamState.pitch, freecamState.yaw, 0)
      local moveVec = (rot.LookVector * fwd) + (rot.RightVector * right) + (Vector3.yAxis * up)
      if moveVec.Magnitude > 1 then moveVec = moveVec.Unit end

      freecamState.targetPos += moveVec * (_freecamSpeed * speedMult) * dt
      freecamState.pos = freecamState.pos:Lerp(freecamState.targetPos, alpha)

      c.CFrame = CFrame.new(freecamState.pos) * rot
   end)
end

-- [ 9. FPS BOOSTER ENGINE ]
local _boosterThread = 0
local _lightingCache = nil
local _originalCache = setmetatable({}, { __mode = "k" })
local fpsAddConn = nil

local function IsPlayerCharacterDescendant(inst)
   local model = inst:FindFirstAncestorOfClass("Model")
   while model do
      if Players:GetPlayerFromCharacter(model) then return true end
      model = model.Parent and model.Parent:FindFirstAncestorOfClass("Model")
   end
   return false
end

local function ApplyFPSToInstance(v)
   if _originalCache[v] ~= nil or IsPlayerCharacterDescendant(v) then return end
   if v:IsA("BasePart") then
      _originalCache[v] = { Type = "Part", Mat = v.Material, SH = v.CastShadow }
      v.CastShadow = false
      v.Material = Enum.Material.SmoothPlastic
   elseif v:IsA("Decal") or v:IsA("Texture") then
      _originalCache[v] = { Type = "Decal", TR = v.Transparency }
      v.Transparency = 1
   elseif v:IsA("ParticleEmitter") or v:IsA("Trail") or v:IsA("Smoke") or v:IsA("Fire") or v:IsA("Sparkles") then
      _originalCache[v] = { Type = "FX", En = v.Enabled }
      v.Enabled = false
   end
end

local function ToggleEliteFPS(Value)
   _fpsEnabled = Value
   _boosterThread += 1
   local currentThread = _boosterThread
   if fpsAddConn then fpsAddConn:Disconnect() fpsAddConn = nil end

   if Value then
      if not _lightingCache then
         _lightingCache = {
            GS = Lighting.GlobalShadows,
            BR = Lighting.Brightness,
            EDS = Lighting.EnvironmentDiffuseScale,
            ESS = Lighting.EnvironmentSpecularScale,
         }
      end
      Lighting.GlobalShadows = false
      Lighting.Brightness = 1
      Lighting.EnvironmentDiffuseScale = 0
      Lighting.EnvironmentSpecularScale = 0

      fpsAddConn = workspace.DescendantAdded:Connect(function(desc)
         if _fpsEnabled and _boosterThread == currentThread then
            ApplyFPSToInstance(desc)
         end
      end)

      task.spawn(function()
         local objects = workspace:GetDescendants()
         for i, v in ipairs(objects) do
            if _boosterThread ~= currentThread or not _fpsEnabled then return end
            ApplyFPSToInstance(v)
            if i % 500 == 0 then task.wait() end
         end
      end)
   else
      if _lightingCache then
         Lighting.GlobalShadows = _lightingCache.GS
         Lighting.Brightness = _lightingCache.BR
         Lighting.EnvironmentDiffuseScale = _lightingCache.EDS
         Lighting.EnvironmentSpecularScale = _lightingCache.ESS
         _lightingCache = nil
      end
      task.spawn(function()
         local count = 0
         for inst, data in pairs(_originalCache) do
            if _boosterThread ~= currentThread or _fpsEnabled then return end
            if inst and inst.Parent then
               if data.Type == "Part" then
                  inst.CastShadow, inst.Material = data.SH, data.Mat
               elseif data.Type == "Decal" then
                  inst.Transparency = data.TR
               elseif data.Type == "FX" then
                  inst.Enabled = data.En
               end
            end
            count += 1
            if count % 500 == 0 then task.wait() end
         end
         if _boosterThread == currentThread and not _fpsEnabled then
            table.clear(_originalCache)
         end
      end)
   end
end

-- [ 10. SERVER HOP / JOBID JOIN / SAME-GAME AVATAR TOKEN SNIPER ]
local function RunServerHop(sortOrder)
   if _isHopping then
      Log("Server hop already in progress...", "warn")
      return
   end
   _isHopping = true

   task.spawn(function()
      Log("Scanning servers (" .. sortOrder .. ")...", "info")
      local PlaceId = game.PlaceId
      local JobId = game.JobId
      local maxPages = 5
      local rateRetries = 0
      local nextCursor = nil
      local tpFailedFlag = false

      local failConn = TeleportService.TeleportInitFailed:Connect(function(plr)
         if plr == LP then tpFailedFlag = true end
      end)

      local function FetchServers(cursor)
         local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100%s",
            PlaceId, sortOrder, cursor and ("&cursor=" .. cursor) or ""
         )
         local ok, raw = pcall(function() return game:HttpGet(url) end)
         if not ok or not raw then return nil end
         local decOk, data = pcall(function() return HttpService:JSONDecode(raw) end)
         return decOk and data or nil
      end

      local page = 0
      while page < maxPages and _isHopping do
         local serverList = FetchServers(nextCursor)
         if not serverList or not serverList.data then
            rateRetries += 1
            if rateRetries > 3 then
               Log("Server API rate-limited/unavailable", "error")
               break
            end
            Log("API Rate Limit hit, retrying (" .. rateRetries .. "/3)...", "warn")
            task.wait(2)
         else
            page += 1
            for _, server in ipairs(serverList.data) do
               local playing = tonumber(server.playing) or 0
               local maxPlr = tonumber(server.maxPlayers) or 0
               if server.id ~= JobId and playing > 0 and playing < (maxPlr - 1) then
                  tpFailedFlag = false
                  Log("Found server (" .. playing .. "/" .. maxPlr .. ")! Teleporting...", "success")
                  local tpOk = pcall(function()
                     TeleportService:TeleportToPlaceInstance(PlaceId, server.id, LP)
                  end)
                  if tpOk then
                     local elapsed = 0
                     while elapsed < 3 do
                        if tpFailedFlag then break end
                        task.wait(0.25)
                        elapsed += 0.25
                     end
                     if not tpFailedFlag then
                        failConn:Disconnect()
                        _isHopping = false
                        return
                     end
                  end
                  Log("Teleport failed, checking next server...", "warn")
               end
            end

            if serverList.nextPageCursor then
               nextCursor = serverList.nextPageCursor
            else
               break
            end
         end
         task.wait(0.2)
      end

      failConn:Disconnect()
      _isHopping = false
      BruteNotify("Elite Hub", "No matching slot found; using standard teleport fallback.")
      pcall(function() TeleportService:Teleport(PlaceId, LP) end)
   end)
end

TriggerSmartServerHop = function()
   RunServerHop("Desc")
end

local function IsUUID(str)
   return type(str) == "string" and str:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local function JoinByJobId(rawInput)
   local input = (rawInput or ""):match("^%s*(.-)%s*$")
   if input == "" then
      Log("Enter a JobID or PlaceId:JobId first!", "warn")
      BruteNotify("JobID Join", "Please enter a JobID.")
      return
   end

   local customPlace, customJob = input:match("^(%d+):([%w%-]+)$")
   if customPlace and IsUUID(customJob) then
      Log("Teleporting to Place " .. customPlace .. " | JobID " .. customJob, "info")
      TeleportService:TeleportToPlaceInstance(tonumber(customPlace), customJob, LP)
      return
   end

   if IsUUID(input) then
      Log("Teleporting to JobID: " .. input, "info")
      TeleportService:TeleportToPlaceInstance(game.PlaceId, input, LP)
      return
   end

   Log("Invalid JobID format (expected UUID or PlaceId:JobId)", "error")
   BruteNotify("JobID Join", "Invalid JobID format!")
end

-- Live Status Helper for Token Sniper
local function UpdateSniperUI(title, content, logLevel)
   if SniperStatusPara then
      pcall(function()
         SniperStatusPara:Set({ Title = title, Content = content })
      end)
   end
   if logLevel then
      Log("[Sniper] " .. content, logLevel)
   end
end

local function SleepAbortable(seconds)
   local elapsed = 0
   while elapsed < seconds and _isSniping do
      local step = math.min(0.25, seconds - elapsed)
      task.wait(step)
      elapsed += step
   end
   return _isSniping
end

local function ExtractThumbHash(url)
   if type(url) ~= "string" then return nil end
   return url:match("AvatarHeadshot%-([%w]+)%-") or url:match("/([%x]+)$")
end

local function RunAvatarTokenSniper(rawUsername)
   local username = (rawUsername or ""):match("^%s*(.-)%s*$")
   if username == "" then
      UpdateSniperUI("Sniper Status: Idle", "Enter a target username first.", "warn")
      return
   end

   local reqFn = GetHttpRequestFn()
   if type(reqFn) ~= "function" then
      UpdateSniperUI(
         "Sniper Status: Unsupported ❌",
         "Your client/executor lacks an HTTP POST 'request' API. Use JobID Join instead.",
         "error"
      )
      BruteNotify("Token Sniper", "Unsupported on this client (no HTTP POST request API).")
      return
   end

   if _isSniping then
      Log("[Sniper] Already scanning! Press 'Stop Sniper' to cancel.", "warn")
      return
   end

   _isSniping = true
   local startClock = os.clock()

   local function SafeHttpGet(url)
      local rOk, rRes = pcall(reqFn, {
         Url = url,
         Method = "GET",
         Headers = {
            ["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            ["Accept"] = "application/json",
         },
      })
      if rOk and type(rRes) == "table" then
         local body = rRes.Body or rRes.body
         if type(body) == "string" and body ~= "" then
            return body
         end
      end
      local ok, res = pcall(function() return game:HttpGet(url) end)
      if ok and type(res) == "string" and res ~= "" then
         return res
      end
      return nil
   end

   task.spawn(function()
      -- Step 1: Resolve Username -> UserId
      UpdateSniperUI("Sniper Status: Resolving User", "Looking up UserId for '" .. username .. "'...", "info")
      local okId, targetUserId = pcall(Players.GetUserIdFromNameAsync, Players, username)
      if not _isSniping then
         UpdateSniperUI("Sniper Status: Cancelled", "Cancelled by user.", "warn")
         return
      end
      if not okId or not targetUserId then
         _isSniping = false
         UpdateSniperUI("Sniper Status: Failed", "Username '" .. username .. "' does not exist.", "error")
         BruteNotify("Token Sniper", "Username not found!")
         return
      end

      if Players:GetPlayerByUserId(targetUserId) then
         _isSniping = false
         UpdateSniperUI("Sniper Status: Found Locally!", username .. " is already in your current server.", "success")
         BruteNotify("Token Sniper", username .. " is already in this server!")
         return
      end

      -- Step 2: Online Friend Fast-Path
      UpdateSniperUI("Sniper Status: Checking Online Friends", "Checking if " .. username .. " has direct friend joins available...", nil)
      local fOk, onlineFriends = pcall(LP.GetFriendsOnlineAsync, LP, 200)
      if fOk and type(onlineFriends) == "table" then
         for _, f in ipairs(onlineFriends) do
            if f.VisitorId == targetUserId and f.PlaceId and f.GameId and IsUUID(tostring(f.GameId)) then
               if tonumber(f.PlaceId) == game.PlaceId then
                  _isSniping = false
                  UpdateSniperUI("Sniper Status: Found via Friend Join!", "Joining " .. username .. " (" .. tostring(f.GameId) .. ")...", "success")
                  BruteNotify("Token Sniper", "Found " .. username .. " via friend join! Teleporting...")
                  TeleportService:TeleportToPlaceInstance(f.PlaceId, tostring(f.GameId), LP)
                  return
               end
            end
         end
      end

      -- Step 3: Fetch Target Avatar Headshot Signature
      UpdateSniperUI("Sniper Status: Fetching Avatar", "Downloading headshot signature for UserId " .. targetUserId .. "...", "info")
      local thumbUrl = string.format(
         "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=%d&size=150x150&format=Png&isCircular=false",
         targetUserId
      )
      local tRaw = SafeHttpGet(thumbUrl)
      local tDecOk, tData = pcall(function() return HttpService:JSONDecode(tRaw) end)
      local targetImg = (tRaw and tDecOk and tData and tData.data and tData.data[1] and tData.data[1].imageUrl) or nil
      local targetHash = ExtractThumbHash(targetImg)

      if type(targetImg) ~= "string" or targetImg == "" then
         _isSniping = false
         UpdateSniperUI("Sniper Status: Failed", "Could not retrieve avatar headshot for " .. username .. ".", "error")
         return
      end

      -- Step 4: Dual-Pass Public Server Scan (Desc + Asc)
      local pagesScanned = 0
      local serversChecked = 0
      local rawTokensSeen = 0
      local tokensChecked = 0
      local lastBatchErr = nil
      local seenServers = {}
      local tpFailedFlag = false

      local failConn = TeleportService.TeleportInitFailed:Connect(function(plr)
         if plr == LP then tpFailedFlag = true end
      end)

      local function FlushBatch(batchBody, tokenToServer)
         if #batchBody == 0 then return nil end

         for attempt = 1, 3 do
            if not _isSniping then return nil end
            local reqOk, res = pcall(reqFn, {
               Url = "https://thumbnails.roblox.com/v1/batch",
               Method = "POST",
               Headers = {
                  ["Content-Type"] = "application/json",
               },
               Body = HttpService:JSONEncode(batchBody),
            })

            local status = type(res) == "table" and (res.StatusCode or res.status_code or res.Status) or nil
            local body = type(res) == "table" and (res.Body or res.body) or nil

            if not reqOk then
               lastBatchErr = "request() error: " .. tostring(res)
               if not SleepAbortable(0.6) then return nil end
            elseif status == 429 then
               lastBatchErr = "HTTP 429 Rate Limit"
               UpdateSniperUI(
                  "Sniper Status: Rate Limit Backoff",
                  string.format("Thumbnail API rate-limited (retry %d/3) | %d tokens checked (%ds)", attempt, tokensChecked, math.floor(os.clock() - startClock)),
                  "warn"
               )
               if not SleepAbortable(2.5) then return nil end
            elseif status and status >= 400 then
               lastBatchErr = string.format("HTTP %d: %s", status, tostring(body or ""):sub(1, 80))
               Log("[Sniper] Batch " .. lastBatchErr, "warn")
               if not SleepAbortable(0.8) then return nil end
            elseif type(body) == "string" and body ~= "" then
               local bOk, bJson = pcall(HttpService.JSONDecode, HttpService, body)
               if bOk and type(bJson) == "table" and type(bJson.data) == "table" then
                  tokensChecked += #batchBody
                  lastBatchErr = nil
                  for _, entry in ipairs(bJson.data) do
                     if entry.state == "Completed" and type(entry.imageUrl) == "string" then
                        local entryHash = ExtractThumbHash(entry.imageUrl)
                        local isMatch = (entry.imageUrl == targetImg)
                           or (targetHash ~= nil and entryHash == targetHash)
                        if isMatch then
                           local foundJob = tokenToServer[entry.requestId]
                           if foundJob then return foundJob end
                        end
                     end
                  end
                  return nil
               else
                  lastBatchErr = "Invalid batch JSON: " .. body:sub(1, 80)
                  if not SleepAbortable(0.5) then return nil end
               end
            else
               lastBatchErr = "Empty response (status=" .. tostring(status) .. ")"
               if not SleepAbortable(0.5) then return nil end
            end
         end
         return nil
      end

      local function TryTeleportMatch(matchedJob)
         tpFailedFlag = false
         UpdateSniperUI("Sniper Status: MATCH FOUND!", "Joining server " .. matchedJob .. "...", "success")
         BruteNotify("Token Sniper", "Found " .. username .. "! Teleporting...")
         local tpOk = pcall(function()
            TeleportService:TeleportToPlaceInstance(game.PlaceId, matchedJob, LP)
         end)
         if tpOk then
            local waitTp = 0
            while waitTp < 3 and not tpFailedFlag and _isSniping do
               task.wait(0.25)
               waitTp += 0.25
            end
            if not tpFailedFlag and _isSniping then
               return true
            end
         end
         UpdateSniperUI("Sniper Status: Server Full / Retry", "Matched server failed to join; continuing scan...", "warn")
         return false
      end

      local printedDebug = false
      for _, sortOrder in ipairs({ "Desc", "Asc" }) do
         if not _isSniping then break end
         local sortNum = (sortOrder == "Desc") and 2 or 1
         local cursor = nil

         while _isSniping do
            local sUrl = string.format(
               "https://games.roblox.com/v1/games/%d/servers/0?sortOrder=%d&excludeFullGames=false&limit=100%s",
               game.PlaceId,
               sortNum,
               cursor and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
            )

            local sJson = nil
            for retry = 1, 4 do
               if not _isSniping then break end
               local sRaw = SafeHttpGet(sUrl)
               local sDecOk, decoded = pcall(function() return HttpService:JSONDecode(sRaw) end)
               if sRaw and sDecOk and decoded and type(decoded.data) == "table" then
                  sJson = decoded
                  break
               end
               UpdateSniperUI(
                  "Sniper Status: API Backoff (" .. sortOrder .. ")",
                  string.format("Server list rate-limited (retry %d/4) | Page %d | %d tokens checked", retry, pagesScanned, tokensChecked),
                  "warn"
               )
               if not SleepAbortable(2.5) then break end
            end

            if not _isSniping or not sJson then
               if _isSniping and not sJson then
                  UpdateSniperUI("Sniper Status: Stopped", "Roblox Server API rate-limited after retries. Try again shortly.", "error")
               end
               break
            end

            pagesScanned += 1
            if not printedDebug and sJson.data[1] then
               printedDebug = true
               local s1 = sJson.data[1]
               print(string.format(
                  "[SNIPER DEBUG] Server1 playing=%s | playerTokens=%s | count=%d",
                  tostring(s1.playing),
                  type(s1.playerTokens),
                  type(s1.playerTokens) == "table" and #s1.playerTokens or -1
               ))
            end
            local tokenToServer = {}
            local batchBody = {}

            for _, srv in ipairs(sJson.data) do
               if not _isSniping then break end
               if srv.id and srv.id ~= game.JobId and not seenServers[srv.id] then
                  seenServers[srv.id] = true
                  serversChecked += 1

                  if type(srv.playerTokens) == "table" then
                     rawTokensSeen += #srv.playerTokens
                     for _, tok in ipairs(srv.playerTokens) do
                        local reqId = "0:" .. tok .. ":AvatarHeadshot:150x150:png:regular"
                        tokenToServer[reqId] = srv.id
                        table.insert(batchBody, {
                           requestId = reqId,
                           targetId = 0,
                           token = tok,
                           type = "AvatarHeadShot",
                           size = "150x150",
                           format = "png",
                        })

                        if #batchBody >= 100 then
                           local matchedJob = FlushBatch(batchBody, tokenToServer)
                           table.clear(batchBody)

                           UpdateSniperUI(
                              "Sniper Status: Scanning (" .. sortOrder .. ")...",
                              string.format(
                                 "Target: %s | Page: %d | Servers: %d | Tokens: %d/%d | Elapsed: %ds",
                                 username, pagesScanned, serversChecked, tokensChecked, rawTokensSeen, math.floor(os.clock() - startClock)
                              ),
                              nil
                           )

                           if matchedJob and TryTeleportMatch(matchedJob) then
                              failConn:Disconnect()
                              _isSniping = false
                              return
                           end
                        end
                     end
                  end
               end
            end

            if _isSniping and #batchBody > 0 then
               local matchedJob = FlushBatch(batchBody, tokenToServer)
               UpdateSniperUI(
                  "Sniper Status: Scanning (" .. sortOrder .. ")...",
                  string.format(
                     "Target: %s | Page: %d | Servers: %d | Tokens: %d/%d | Elapsed: %ds",
                     username, pagesScanned, serversChecked, tokensChecked, rawTokensSeen, math.floor(os.clock() - startClock)
                  ),
                  nil
               )
               if matchedJob and TryTeleportMatch(matchedJob) then
                  failConn:Disconnect()
                  _isSniping = false
                  return
               end
            end

            Log(string.format("[Sniper:%s] Page %d done (%d servers, %d/%d tokens)", sortOrder, pagesScanned, serversChecked, tokensChecked, rawTokensSeen), "info")

            if type(sJson.nextPageCursor) == "string" and sJson.nextPageCursor ~= "" then
               cursor = sJson.nextPageCursor
            else
               break
            end
            if not SleepAbortable(0.2) then break end
         end
      end

      failConn:Disconnect()
      if _isSniping then
         local elapsed = math.floor(os.clock() - startClock)
         if rawTokensSeen == 0 then
            UpdateSniperUI(
               "Sniper Status: No Tokens Exposed",
               string.format("Scanned %d servers in %ds, but Roblox returned 0 playerTokens for this place.", serversChecked, elapsed),
               "warn"
            )
         elseif tokensChecked == 0 and lastBatchErr then
            UpdateSniperUI(
               "Sniper Status: Batch Request Failed",
               string.format("Found %d tokens across %d servers, but Thumbnail Batch failed (%s).", rawTokensSeen, serversChecked, lastBatchErr),
               "error"
            )
         else
            UpdateSniperUI(
               "Sniper Status: Not Found",
               string.format(
                  "Scanned %d servers (%d/%d tokens in %ds). Not found—Roblox only exposes up to 5 tokens per server, or %s is in a private server / another game / joins off.",
                  serversChecked, tokensChecked, rawTokensSeen, elapsed, username
               ),
               "warn"
            )
            BruteNotify("Token Sniper", username .. " not found in exposed public server tokens.")
         end
      else
         UpdateSniperUI(
            "Sniper Status: Cancelled",
            string.format("Stopped after %d servers (%d tokens, %ds).", serversChecked, tokensChecked, math.floor(os.clock() - startClock)),
            "warn"
         )
      end
      _isSniping = false
   end)
end

-- Auto-Rejoin on Kick / Disconnect
table.insert(globalConns, GuiService.ErrorMessageChanged:Connect(function()
   if not _autoRejoin then return end
   local msg = GuiService:GetErrorMessage()
   if msg and msg ~= "" then
      Log("Disconnect detected (" .. msg .. ") — Auto-rejoining...", "warn")
      task.delay(1.5, function()
         if _autoRejoin then
            pcall(function() TeleportService:Teleport(game.PlaceId, LP) end)
         end
      end)
   end
end))

-- Anti-AFK
table.insert(globalConns, LP.Idled:Connect(function()
   if not _aafk then return end
   local cam = workspace.CurrentCamera
   local cf = cam and cam.CFrame or CFrame.new()
   pcall(function()
      VirtualUser:CaptureController()
      VirtualUser:ClickButton2(Vector2.new(0, 0), cf)
   end)
end))

-- [ UI CONSTRUCTION ]
Tab:CreateSection("Detective Suite")

Tab:CreateToggle({
   Name = "Chat Logger (F9 Console)",
   CurrentValue = false,
   Flag = "ChatLog",
   Callback = function(Value)
      BruteExecute("Chat Logger", function()
         _chatlog = Value
         if Value then EnableChatLogger() else DisableChatLogger() end
         Log("Chat Logger " .. (Value and "Enabled" or "Disabled"), "info")
      end, false)
   end,
})

Tab:CreateButton({
   Name = "Audio Logger (Print IDs)",
   Callback = function()
      BruteExecute("Audio Logger", function()
         print("--- ELITE AUDIO LOG ---")
         local seen, count = {}, 0
         for _, container in ipairs({ workspace, SoundService, Players }) do
            local ok, desc = pcall(function() return container:GetDescendants() end)
            if ok and desc then
               for _, v in ipairs(desc) do
                  if v:IsA("Sound") and (v.IsPlaying or v.Playing) and v.SoundId ~= "" and not seen[v.SoundId] then
                     seen[v.SoundId] = true
                     count += 1
                     print(string.format("Audio: %s | ID: %s | Path: %s", v.Name, v.SoundId, v:GetFullName()))
                  end
               end
            end
         end
         Log("Logged " .. count .. " unique active audio IDs", "success")
      end, true)
   end,
})

Tab:CreateButton({
   Name = "Device & Capability Status",
   Callback = function()
      local ping = math.floor(Stats.Network.ServerStatsItem["Data Ping"]:GetValue())
      local mem = math.floor(Stats:GetTotalMemoryUsageMb())
      local hasDraw = (Drawing ~= nil) and pcall(function() local t = Drawing.new("Line") t:Remove() end)
      local hasClip = type(GetClipboardFn()) == "function"
      local hasFps = type(setfpscap) == "function"
      local hasReq = type(GetHttpRequestFn()) == "function"
      local plat = UIS.TouchEnabled and "Mobile/Touch" or "PC"
      local summary = string.format(
         "[Status] %s | Ping: %dms | Mem: %dMB | Drawing:%s Clip:%s FPSCap:%s HttpPost:%s",
         plat, ping, mem, tostring(hasDraw), tostring(hasClip), tostring(hasFps), tostring(hasReq)
      )
      print(summary)
      Log(summary, "info")
   end,
})

Tab:CreateSection("Automation & Camera")

Tab:CreateToggle({
   Name = "Universal Auto-Clicker",
   CurrentValue = false,
   Flag = "AutoClick",
   Callback = function(Value)
      BruteExecute("Auto-Clicker", function()
         _autoclick = Value
         if Value then StartAutoClicker() end
         Log("Auto-Clicker " .. (Value and "Enabled" or "Disabled"), "info")
      end, false)
   end,
})

Tab:CreateSlider({
   Name = "Auto-Clicker Speed (CPS)",
   Range = {1, 50},
   Increment = 1,
   CurrentValue = 10,
   Flag = "CPS_Slider",
   Callback = function(Value)
      _cps = Value
      Log("Auto-Click CPS set to: " .. Value, "info")
   end,
})

Tab:CreateParagraph({
   Title = "⚠️ Instant Proximity Warning",
   Content = "Instant Proximity sets HoldDuration = 0 locally. Games with server-side hold-timing checks can detect instant triggers and ban you from the experience.",
})

Tab:CreateToggle({
   Name = "Instant ProximityPrompt (Risky)",
   CurrentValue = false,
   Flag = "InstantPrompt",
   Callback = function(Value)
      _instantPrompt = Value
      if Value then
         EnableInstantPrompt()
         Log("Instant Proximity Enabled (WARNING: Detectable via server timing checks!)", "warn")
      else
         DisableInstantPrompt()
         Log("Instant Proximity Disabled & Restored", "info")
      end
   end,
})

Tab:CreateToggle({
   Name = "Freecam (PC + Mobile)",
   CurrentValue = false,
   Flag = "FreecamToggle",
   Callback = function(Value)
      _freecam = Value
      if Value then
         EnableFreecam()
         Log("Freecam Enabled (PC: RMB+WASD+Q/E | Mobile: Stick+Drag)", "success")
      else
         DisableFreecam()
         Log("Freecam Disabled", "info")
      end
   end,
})

Tab:CreateSlider({
   Name = "Freecam Speed",
   Range = {8, 250},
   Increment = 2,
   CurrentValue = 48,
   Flag = "FreecamSpeed",
   Callback = function(Value)
      _freecamSpeed = Value
   end,
})

Tab:CreateButton({
   Name = "Quick Reset Character",
   Callback = function()
      local h = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
      if h then
         h.Health = 0
         Log("Character reset triggered", "info")
      end
   end,
})

Tab:CreateSection("Protection & Watchers")

Tab:CreateToggle({
   Name = "Anti-Fling Guard",
   CurrentValue = false,
   Flag = "AntiFling",
   Callback = function(Value)
      _antifling = Value
      if Value then EnableAntiFling() else DisableAntiFling() end
      Log("Anti-Fling Guard " .. (Value and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Dynamic Anti-Void",
   CurrentValue = false,
   Flag = "AntiVoid",
   Callback = function(Value)
      _antivoid = Value
      if Value then EnableAntiVoid() else DisableAntiVoid() end
      Log("Dynamic Anti-Void " .. (Value and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Anti-Seat / Anti-Grab",
   CurrentValue = false,
   Flag = "AntiSeat",
   Callback = function(Value)
      _antiseat = Value
      if Value then EnableAntiSeat() else DisableAntiSeat() end
      Log("Anti-Seat " .. (Value and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Staff Watcher",
   CurrentValue = false,
   Flag = "StaffWatcher",
   Callback = function(Value)
      _staffWatcher = Value
      RefreshWatchers()
      Log("Staff Watcher " .. (Value and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Proximity Watcher",
   CurrentValue = false,
   Flag = "ProxWatcher",
   Callback = function(Value)
      _proxWatcher = Value
      RefreshWatchers()
      Log("Proximity Watcher " .. (Value and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateSlider({
   Name = "Proximity Alert Radius",
   Range = {15, 150},
   Increment = 5,
   Suffix = "Studs",
   CurrentValue = 45,
   Flag = "ProxRadius",
   Callback = function(Value)
      _proxRadius = Value
   end,
})

Tab:CreateToggle({
   Name = "Friend Watcher (Non-Whitelisted)",
   CurrentValue = false,
   Flag = "FriendWatcher",
   Callback = function(Value)
      _friendWatcher = Value
      RefreshWatchers()
      Log("Friend Watcher " .. (Value and "Active" or "Inactive"), "info")
   end,
})

FriendsDropdown = Tab:CreateDropdown({
   Name = "Whitelisted Friends (Stay If Joined)",
   Options = {"Loading friends..."},
   CurrentOption = {},
   MultipleOptions = true,
   Flag = "WhitelistedFriends",
   Callback = function(Selected)
      table.clear(whitelistedFriends)
      if type(Selected) == "table" then
         for _, label in ipairs(Selected) do
            local uid = friendOptionToId[label]
            if uid then whitelistedFriends[uid] = true end
         end
      end
   end,
})

task.spawn(function()
   local labels = LoadFriendsAsync()
   if FriendsDropdown and FriendsDropdown.Refresh then
      pcall(function()
         FriendsDropdown:Refresh(#labels > 0 and labels or {"No friends found"})
      end)
   end
end)

Tab:CreateButton({
   Name = "Refresh Friends List",
   Callback = function()
      task.spawn(function()
         local labels = LoadFriendsAsync()
         if FriendsDropdown and FriendsDropdown.Refresh then
            pcall(function()
               FriendsDropdown:Refresh(#labels > 0 and labels or {"No friends found"})
            end)
         end
         Log("Loaded " .. #labels .. " friends into Whitelist", "success")
      end)
   end,
})

Tab:CreateDropdown({
   Name = "Friend Watcher Action",
   Options = {"Auto-Hop", "Alert Only", "Leave Game"},
   CurrentOption = {"Auto-Hop"},
   MultipleOptions = false,
   Flag = "FriendAction",
   Callback = function(Opt)
      _friendAction = (type(Opt) == "table" and Opt[1]) or Opt
   end,
})

Tab:CreateDropdown({
   Name = "Friend Conflict Mode (WL + Non-WL)",
   Options = {"Protect Whitelisted (Warn)", "Strict (Always Hop)"},
   CurrentOption = {"Protect Whitelisted (Warn)"},
   MultipleOptions = false,
   Flag = "FriendConflict",
   Callback = function(Opt)
      _friendConflictMode = (type(Opt) == "table" and Opt[1]) or Opt
   end,
})

Tab:CreateSection("Performance & AFK")

Tab:CreateToggle({
   Name = "Elite FPS Booster",
   CurrentValue = false,
   Flag = "EliteFPS",
   Callback = function(Value)
      BruteExecute("FPS Booster", function()
         ToggleEliteFPS(Value)
         Log("FPS Booster " .. (Value and "Enabled" or "Disabled"), "info")
      end, false)
   end,
})

Tab:CreateToggle({
   Name = "Anti-AFK",
   CurrentValue = false,
   Flag = "AntiAFK",
   Callback = function(Value)
      _aafk = Value
      Log("Anti-AFK " .. (Value and "Enabled" or "Disabled"), "info")
   end,
})

Tab:CreateSlider({
   Name = "FPS Cap (Battery Saver)",
   Range = {15, 240},
   Increment = 5,
   CurrentValue = 60,
   Flag = "FPSCap",
   Callback = function(Value)
      if type(setfpscap) == "function" then
         pcall(setfpscap, Value)
         Log("FPS Cap set to: " .. Value, "info")
      else
         Log("FPS Cap unsupported on this client", "warn")
      end
   end,
})

Tab:CreateSection("Server & Network")

Tab:CreateToggle({
   Name = "Auto-Rejoin on Kick/Disconnect",
   CurrentValue = false,
   Flag = "AutoRejoin",
   Callback = function(Value)
      _autoRejoin = Value
      Log("Auto-Rejoin " .. (Value and "Enabled" or "Disabled"), "info")
   end,
})

-- 1) Normal JobID Join
Tab:CreateInput({
   Name = "Join by JobID",
   PlaceholderText = "Paste JobId or PlaceId:JobId",
   RemoveTextAfterFocusLost = false,
   Callback = function(Text)
      _jobIdInput = Text
   end,
})

Tab:CreateButton({
   Name = "Join JobID",
   Callback = function()
      JoinByJobId(_jobIdInput)
   end,
})

-- 2) Same-Game Avatar Token Sniper
local sniperCapText = (type(GetHttpRequestFn()) == "function")
   and "Executor Support: Supported ✅ (HTTP POST ready)"
   or "Executor Support: Unsupported ❌ (HTTP POST 'request' missing)"

Tab:CreateParagraph({
   Title = "Avatar Token Sniper (Same Experience)",
   Content = sniperCapText
      .. "\nNote: THIS PROBABALY WON'T WORK SINCE ROBLOX BACKEND SENDS EMPTY ARRYS TO UNAUTHENTICATED REQUESTS BUT YOU CAN JOIN YOUR FRIEND IN THE SAME EXPERIENCE. Scans both Desc & Asc public server lists and takes time on large games. Roblox only exposes up to 5 avatar tokens per server (and caps server lists at 700), so players in slots #6+ of large servers, private servers, or cross-game with joins off cannot be seen.",
})

SniperStatusPara = Tab:CreateParagraph({
   Title = "Sniper Status: Idle",
   Content = "Enter a username below and press Start Token Sniper.",
})

Tab:CreateInput({
   Name = "Target Username (Sniper)",
   PlaceholderText = "Exact Roblox Username",
   RemoveTextAfterFocusLost = false,
   Callback = function(Text)
      _sniperUserInput = Text
   end,
})

Tab:CreateButton({
   Name = "Start Token Sniper",
   Callback = function()
      RunAvatarTokenSniper(_sniperUserInput)
   end,
})

Tab:CreateButton({
   Name = "Stop Sniper",
   Callback = function()
      if _isSniping then
         _isSniping = false
         UpdateSniperUI("Sniper Status: Stopping...", "Cancelling active scan...", "warn")
      else
         Log("[Sniper] Not currently running.", "info")
      end
   end,
})

Tab:CreateButton({
   Name = "Copy Server JobID",
   Callback = function()
      BruteExecute("JobID Copier", function()
         local clipFn = GetClipboardFn()
         if type(clipFn) ~= "function" then error("Clipboard API unsupported") end
         clipFn(tostring(game.JobId))
         Log("JobID copied to clipboard", "success")
      end, true)
   end,
})

Tab:CreateButton({
   Name = "Copy Join Script + Server Info",
   Callback = function()
      local plrCount = #Players:GetPlayers()
      local maxPlr = Players.MaxPlayers
      local ping = math.floor(Stats.Network.ServerStatsItem["Data Ping"]:GetValue())
      local snippet = string.format(
         'game:GetService("TeleportService"):TeleportToPlaceInstance(%d, "%s", game.Players.LocalPlayer)',
         game.PlaceId, game.JobId
      )
      Log(string.format("Server: %d/%d players | Ping: %dms | PlaceId: %d", plrCount, maxPlr, ping, game.PlaceId), "info")
      local clipFn = GetClipboardFn()
      if type(clipFn) == "function" then
         clipFn(snippet)
         BruteNotify("Server Info", "Join script copied! (" .. plrCount .. "/" .. maxPlr .. " players)")
      else
         print(snippet)
         Log("Clipboard unsupported; printed join script to F9 console", "warn")
      end
   end,
})

Tab:CreateButton({
   Name = "Rejoin Server",
   Callback = function()
      BruteExecute("Rejoin", function()
         Log("Attempting server rejoin...", "warn")
         if #Players:GetPlayers() <= 1 then
            LP:Kick("\nRejoining...")
            task.wait()
            TeleportService:Teleport(game.PlaceId, LP)
         else
            TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LP)
         end
      end, false)
   end,
})

Tab:CreateButton({
   Name = "Elite Server Hop (Balanced)",
   Callback = function()
      RunServerHop("Desc")
   end,
})

Tab:CreateButton({
   Name = "Join Smallest Server",
   Callback = function()
      RunServerHop("Asc")
   end,
})

-- [ CLEANUP ON RELOAD ]
_G._EliteMiscCleanup = function()
   _aafk = false
   _autoclick = false
   _antifling = false
   _antivoid = false
   _antiseat = false
   _chatlog = false
   _autoRejoin = false
   _instantPrompt = false
   _freecam = false
   _proxWatcher = false
   _staffWatcher = false
   _friendWatcher = false
   _isHopping = false
   _isSniping = false

   DisableChatLogger()
   DisableAntiFling()
   DisableAntiVoid()
   DisableAntiSeat()
   DisableInstantPrompt()
   DisableFreecam()
   RefreshWatchers()
   if _fpsEnabled then ToggleEliteFPS(false) end

   for _, c in ipairs(globalConns) do
      if c then c:Disconnect() end
   end
   table.clear(globalConns)
end
