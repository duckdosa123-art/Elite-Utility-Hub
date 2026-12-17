-- Visual.lua - Elite-Utility-Hub (Production)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local CoreGui = game:GetService("CoreGui")

local LP = Players.LocalPlayer
local Tab = _G.VisualTab
if not Tab then return warn("Elite-Hub: VisualTab not found!") end

-- Clean up prior execution if reloaded
if type(_G._EliteVisualCleanup) == "function" then
   pcall(_G._EliteVisualCleanup)
end

local function Log(msg, level)
   if type(_G.EliteLog) == "function" then
      pcall(_G.EliteLog, msg, level)
   end
end

local function GetGuiParent()
   return (gethui and gethui()) or CoreGui
end

-- Detect Drawing API safely (mobile/PC compatibility)
local hasDrawing = false
if Drawing then
   local ok, probe = pcall(Drawing.new, "Line")
   if ok and probe then
      hasDrawing = true
      pcall(function() probe:Remove() end)
   end
end

-- [ CACHE ORIGINAL SETTINGS ]
local initCam = workspace.CurrentCamera
local LightingDefaults = {
   Ambient = Lighting.Ambient,
   OutdoorAmbient = Lighting.OutdoorAmbient,
   GlobalShadows = Lighting.GlobalShadows,
   FogEnd = Lighting.FogEnd,
   FogStart = Lighting.FogStart,
   MaxZoom = LP.CameraMaxZoomDistance,
   MinZoom = LP.CameraMinZoomDistance,
   FOV = initCam and initCam.FieldOfView or 70,
}

-- [ ELITE GLOBAL SETTINGS ]
_G.ESPSettings = {
   Enabled = false,
   Box3D = false,
   Names = false,
   Outline = false,
   LookLines = false,
   HealthBars = false,
   Distance = false,
   Breadcrumbs = false,
   HeadTags = false,
   -- World
   Fullbright = false,
   NoFog = false,
   -- Local
   FOV = LightingDefaults.FOV,
   FOVOverride = false,
   VMTrans = 0,
   ThirdPerson = false,
   -- Aesthetic
   Rainbow = false,
   Crosshair = false,
   -- Colors
   BoxColor = Color3.fromRGB(200, 50, 50),
   NameColor = Color3.fromRGB(255, 255, 255),
   FillColor = Color3.fromRGB(200, 50, 50),
   OutlineColor = Color3.fromRGB(0, 0, 0),
   CrossColor = Color3.fromRGB(0, 255, 0),
   FillTrans = 0.5,
   OutlineTrans = 0,
}

local TRAIL_MAX_POINTS = 18
local TRAIL_MAX_SEGMENTS = TRAIL_MAX_POINTS - 1
local TRAIL_LIFETIME = 1.6
local TRAIL_MIN_STEP = 1.2

local BOX_EDGES = {
   {1,2},{2,4},{4,3},{3,1},
   {5,6},{6,8},{8,7},{7,5},
   {1,5},{2,6},{3,7},{4,8},
}

local function GetBoxPoints(cam, cframe, size)
   local x, y, z = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
   return {
      cam:WorldToViewportPoint((cframe * CFrame.new(-x,  y,  z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new( x,  y,  z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new(-x, -y,  z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new( x, -y,  z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new(-x,  y, -z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new( x,  y, -z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new(-x, -y, -z)).Position),
      cam:WorldToViewportPoint((cframe * CFrame.new( x, -y, -z)).Position),
   }
end

local function SafeRemoveDrawing(d)
   if d then
      pcall(function() d.Visible = false d:Remove() end)
   end
end

-- [ CROSSHAIR GUI (PC & Mobile Safe) ]
local CrosshairGui, CrossV, CrossH
local function BuildCrosshair()
   if CrosshairGui then return end
   local sg = Instance.new("ScreenGui")
   sg.Name = "EliteCrosshairGui"
   sg.IgnoreGuiInset = true
   sg.ResetOnSpawn = false
   sg.Enabled = false

   local ok = pcall(function() sg.Parent = GetGuiParent() end)
   if not ok or not sg.Parent then
      sg.Parent = LP:WaitForChild("PlayerGui")
   end

   local function makeBar(size)
      local f = Instance.new("Frame")
      f.AnchorPoint = Vector2.new(0.5, 0.5)
      f.Position = UDim2.fromScale(0.5, 0.5)
      f.Size = size
      f.BorderSizePixel = 0
      f.BackgroundColor3 = _G.ESPSettings.CrossColor
      f.Parent = sg

      local stroke = Instance.new("UIStroke")
      stroke.Color = Color3.new(0, 0, 0)
      stroke.Thickness = 1
      stroke.Transparency = 0.2
      stroke.Parent = f
      return f
   end

   CrossV = makeBar(UDim2.fromOffset(2, 16))
   CrossH = makeBar(UDim2.fromOffset(16, 2))
   CrosshairGui = sg
end
BuildCrosshair()

-- [ HEAD TAGS SYSTEM ]
local HeadTagFolder = Instance.new("Folder")
HeadTagFolder.Name = "EliteHeadTags"
pcall(function() HeadTagFolder.Parent = GetGuiParent() end)
if not HeadTagFolder.Parent then
   HeadTagFolder.Parent = LP:WaitForChild("PlayerGui")
end

local TagEntries = {} -- [UserId] = { gui, label, charConn, hum, origDisplayType }

local function RemoveHeadTag(player)
   local entry = TagEntries[player.UserId]
   if not entry then return end
   if entry.charConn then entry.charConn:Disconnect() end
   if entry.gui then entry.gui:Destroy() end
   if entry.hum and entry.hum.Parent and entry.origDisplayType then
      entry.hum.DisplayDistanceType = entry.origDisplayType
   end
   TagEntries[player.UserId] = nil
end

local function AttachHeadTag(player)
   if player == LP then return end
   RemoveHeadTag(player)

   local entry = { gui = nil, label = nil, charConn = nil, hum = nil, origDisplayType = nil }
   TagEntries[player.UserId] = entry

   local function setupChar(char)
      local head = char:WaitForChild("Head", 10)
      local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 10)
      if not head or not hum or not _G.ESPSettings.HeadTags or TagEntries[player.UserId] ~= entry then
         return
      end

      if entry.gui then entry.gui:Destroy() end

      entry.hum = hum
      if hum.DisplayDistanceType ~= Enum.HumanoidDisplayDistanceType.None then
         entry.origDisplayType = hum.DisplayDistanceType
      end
      hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None

      local bgui = Instance.new("BillboardGui")
      bgui.Name = "EliteTag_" .. player.UserId
      bgui.Adornee = head
      bgui.Size = UDim2.fromOffset(150, 34)
      bgui.StudsOffsetWorldSpace = Vector3.new(0, 2.8, 0)
      bgui.AlwaysOnTop = true
      bgui.MaxDistance = math.huge
      bgui.Parent = HeadTagFolder

      local label = Instance.new("TextLabel")
      label.Size = UDim2.fromScale(1, 1)
      label.BackgroundTransparency = 1
      label.Text = player.DisplayName
      label.TextColor3 = _G.ESPSettings.NameColor
      label.TextSize = 13
      label.Font = Enum.Font.GothamBold
      label.TextStrokeTransparency = 0.15
      label.TextStrokeColor3 = Color3.new(0, 0, 0)
      label.Parent = bgui

      entry.gui = bgui
      entry.label = label
   end

   if player.Character then
      task.spawn(setupChar, player.Character)
   end
   entry.charConn = player.CharacterAdded:Connect(function(c)
      task.spawn(setupChar, c)
   end)
end

-- [ DEFAULT ROBLOX HEALTH BAR OVERRIDE CACHE ]
local origHealthDisplay = setmetatable({}, { __mode = "k" })

local function RestoreDefaultHealthBars()
   for hum, orig in pairs(origHealthDisplay) do
      if hum and hum.Parent then
         hum.HealthDisplayType = orig
      end
   end
   table.clear(origHealthDisplay)
end

-- [ ESP DRAWING STORAGE ]
local ESPObjects = {} -- [Player] = { lines, lookLine, hpBg, hpBar, nameText, trailLines, positions, lastChar }

local function CreateESPData(player)
   if player == LP or ESPObjects[player] then return end
   local data = {
      lines = {},
      trailLines = {},
      positions = {},
      lastChar = nil,
   }

   if hasDrawing then
      for i = 1, 12 do
         local l = Drawing.new("Line")
         l.Thickness = 1.5
         l.Visible = false
         data.lines[i] = l
      end

      local look = Drawing.new("Line")
      look.Thickness = 1.5
      look.Visible = false
      data.lookLine = look

      local hpBg = Drawing.new("Line")
      hpBg.Thickness = 5
      hpBg.Color = Color3.new(0, 0, 0)
      hpBg.Visible = false
      data.hpBg = hpBg

      local hpBar = Drawing.new("Line")
      hpBar.Thickness = 3
      hpBar.Visible = false
      data.hpBar = hpBar

      local txt = Drawing.new("Text")
      txt.Size = 14
      if Drawing.Fonts and Drawing.Fonts.UI then
         txt.Font = Drawing.Fonts.UI
      end
      txt.Center = true
      txt.Outline = true
      txt.Visible = false
      data.nameText = txt

      for i = 1, TRAIL_MAX_SEGMENTS do
         local tl = Drawing.new("Line")
         tl.Thickness = 1.5
         tl.Transparency = 1
         tl.Visible = false
         data.trailLines[i] = tl
      end
   end

   ESPObjects[player] = data
end

local function DestroyESPData(player)
   local data = ESPObjects[player]
   if not data then return end

   for _, l in ipairs(data.lines) do SafeRemoveDrawing(l) end
   for _, tl in ipairs(data.trailLines) do SafeRemoveDrawing(tl) end
   SafeRemoveDrawing(data.lookLine)
   SafeRemoveDrawing(data.hpBg)
   SafeRemoveDrawing(data.hpBar)
   SafeRemoveDrawing(data.nameText)

   local char = player.Character
   local hl = char and char:FindFirstChild("EliteHighlight")
   if hl then hl:Destroy() end

   ESPObjects[player] = nil
end

local function HideESPVisuals(data)
   for i = 1, #data.lines do data.lines[i].Visible = false end
   for i = 1, #data.trailLines do data.trailLines[i].Visible = false end
   if data.lookLine then data.lookLine.Visible = false end
   if data.hpBg then data.hpBg.Visible = false end
   if data.hpBar then data.hpBar.Visible = false end
   if data.nameText then data.nameText.Visible = false end
end

local function GetViewerOrigin(cam)
   local lpRoot = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
   return (lpRoot and lpRoot.Position) or cam.CFrame.Position
end

-- Track VM original transparencies so restoring to 0 doesn't unhide invisible parts
local vmOrigTrans = setmetatable({}, { __mode = "k" })

local function RestoreViewmodelTrans()
   for part, orig in pairs(vmOrigTrans) do
      if part and part.Parent then
         part.Transparency = orig
      end
   end
   table.clear(vmOrigTrans)
end

-- Track world restore states so we don't overwrite native game lighting/zoom/FOV every frame
local appliedFullbright = false
local appliedNoFog = false
local appliedThirdPerson = false
local appliedVM = false
local appliedHealthHide = false

-- [ UNIFIED RENDER LOOP ]
local mainRenderConn = RunService.RenderStepped:Connect(function()
   local cam = workspace.CurrentCamera
   if not cam then return end

   local S = _G.ESPSettings
   local now = os.clock()

   -- 1. Rainbow color tick
   if S.Rainbow then
      local color = Color3.fromHSV((now * 0.2) % 1, 1, 1)
      S.BoxColor = color
      S.FillColor = color
   end

   -- 2. World & Local overrides (apply only when active, restore once when off)
   if S.Fullbright then
      Lighting.Ambient = Color3.new(1, 1, 1)
      Lighting.OutdoorAmbient = Color3.new(1, 1, 1)
      Lighting.GlobalShadows = false
      appliedFullbright = true
   elseif appliedFullbright then
      Lighting.Ambient = LightingDefaults.Ambient
      Lighting.OutdoorAmbient = LightingDefaults.OutdoorAmbient
      Lighting.GlobalShadows = LightingDefaults.GlobalShadows
      appliedFullbright = false
   end

   if S.NoFog then
      Lighting.FogEnd = 1e7
      Lighting.FogStart = 1e7
      appliedNoFog = true
   elseif appliedNoFog then
      Lighting.FogEnd = LightingDefaults.FogEnd
      Lighting.FogStart = LightingDefaults.FogStart
      appliedNoFog = false
   end

   if S.FOVOverride then
      cam.FieldOfView = S.FOV
   end

   if S.ThirdPerson then
      LP.CameraMaxZoomDistance = 30
      LP.CameraMinZoomDistance = 30
      appliedThirdPerson = true
   elseif appliedThirdPerson then
      LP.CameraMaxZoomDistance = LightingDefaults.MaxZoom
      LP.CameraMinZoomDistance = LightingDefaults.MinZoom
      appliedThirdPerson = false
   end

   if S.VMTrans > 0 then
      appliedVM = true
      for _, v in ipairs(cam:GetChildren()) do
         if v:IsA("Model") or v:IsA("BasePart") then
            if v:IsA("BasePart") then
               if vmOrigTrans[v] == nil then vmOrigTrans[v] = v.Transparency end
               v.Transparency = S.VMTrans
            end
            for _, p in ipairs(v:GetDescendants()) do
               if p:IsA("BasePart") then
                  if vmOrigTrans[p] == nil then vmOrigTrans[p] = p.Transparency end
                  p.Transparency = S.VMTrans
               end
            end
         end
      end
   elseif appliedVM then
      RestoreViewmodelTrans()
      appliedVM = false
   end

   -- Restore Roblox's default overhead health bars if our Dynamic Health Bar was turned off
   local hideDefaultHealth = (S.Enabled and S.HealthBars)
   if not hideDefaultHealth and appliedHealthHide then
      RestoreDefaultHealthBars()
      appliedHealthHide = false
   end

   -- 3. Crosshair update
   if CrosshairGui then
      CrosshairGui.Enabled = S.Crosshair
      if S.Crosshair then
         CrossV.BackgroundColor3 = S.CrossColor
         CrossH.BackgroundColor3 = S.CrossColor
      end
   end

   -- 4. Update Head Tags (handles dynamic distance display if Show Distance is on)
   local viewerOrigin = GetViewerOrigin(cam)
   if S.HeadTags then
      for userId, entry in pairs(TagEntries) do
         local plr = Players:GetPlayerByUserId(userId)
         local char = plr and plr.Character
         local root = char and char:FindFirstChild("HumanoidRootPart")
         local hum = char and char:FindFirstChildOfClass("Humanoid")
         if entry.label and entry.gui then
            if root and hum and hum.Health > 0 then
               entry.gui.Enabled = true
               if S.Distance then
                  local dist = math.floor((root.Position - viewerOrigin).Magnitude)
                  entry.label.Text = string.format("%s\n[%d studs]", plr.DisplayName, dist)
               else
                  entry.label.Text = plr.DisplayName
               end
               entry.label.TextColor3 = S.NameColor
            else
               entry.gui.Enabled = false
            end
         end
      end
   end

   -- 5. Unified ESP Loop
   for player, data in pairs(ESPObjects) do
      local char = player.Character
      local root = char and char:FindFirstChild("HumanoidRootPart")
      local hum = char and char:FindFirstChildOfClass("Humanoid")
      local head = char and char:FindFirstChild("Head")
      local alive = (root ~= nil and hum ~= nil and hum.Health > 0)

      if char ~= data.lastChar then
         table.clear(data.positions)
         data.lastChar = char
      end

      -- Cartoon Outline (Destroy when off/dead to respect Roblox's 31-Highlight engine cap)
      if S.Enabled and S.Outline and char and alive then
         local hl = char:FindFirstChild("EliteHighlight")
         if not hl then
            hl = Instance.new("Highlight")
            hl.Name = "EliteHighlight"
            hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            hl.Parent = char
         end
         hl.FillColor = S.FillColor
         hl.OutlineColor = S.OutlineColor
         hl.FillTransparency = S.FillTrans
         hl.OutlineTransparency = S.OutlineTrans
         hl.Enabled = true
      elseif char then
         local hl = char:FindFirstChild("EliteHighlight")
         if hl then hl:Destroy() end
      end

      if not (S.Enabled and alive) then
         table.clear(data.positions)
         HideESPVisuals(data)
         continue
      end

      -- Hide old/default Roblox overhead health bar while our Dynamic Health Bar is active
      if hideDefaultHealth then
         appliedHealthHide = true
         if origHealthDisplay[hum] == nil then
            origHealthDisplay[hum] = hum.HealthDisplayType
         end
         if hum.HealthDisplayType ~= Enum.HumanoidHealthDisplayType.AlwaysOff then
            hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
         end
      end

      if not hasDrawing then continue end

      -- Smoothly Fading Breadcrumbs (time decay + tail taper)
      if S.Breadcrumbs then
         local posNow = root.Position
         local latest = data.positions[1]
         if not latest then
            table.insert(data.positions, 1, { pos = posNow, t = now })
         else
            local step = (posNow - latest.pos).Magnitude
            if step > 50 then
               table.clear(data.positions)
               table.insert(data.positions, 1, { pos = posNow, t = now })
            elseif step >= TRAIL_MIN_STEP then
               table.insert(data.positions, 1, { pos = posNow, t = now })
               if #data.positions > TRAIL_MAX_POINTS then
                  table.remove(data.positions)
               end
            end
         end

         -- Prune expired samples from the tail
         while #data.positions > 0 and (now - data.positions[#data.positions].t) > TRAIL_LIFETIME do
            table.remove(data.positions)
         end

         for i = 1, TRAIL_MAX_SEGMENTS do
            local sampleA = data.positions[i]
            local sampleB = data.positions[i + 1]
            local line = data.trailLines[i]
            if sampleA and sampleB then
               local ageAlpha = 1 - math.clamp((now - sampleB.t) / TRAIL_LIFETIME, 0, 1)
               local tailAlpha = 1 - ((i - 1) / TRAIL_MAX_SEGMENTS)
               local alpha = math.clamp(ageAlpha * tailAlpha, 0, 1)

               if alpha > 0.02 then
                  local v1 = cam:WorldToViewportPoint(sampleA.pos)
                  local v2 = cam:WorldToViewportPoint(sampleB.pos)
                  if v1.Z > 0 and v2.Z > 0 then
                     line.From = Vector2.new(v1.X, v1.Y)
                     line.To = Vector2.new(v2.X, v2.Y)
                     line.Color = S.BoxColor
                     line.Transparency = alpha
                     line.Thickness = 0.8 + (1.4 * alpha)
                     line.Visible = true
                  else
                     line.Visible = false
                  end
               else
                  line.Visible = false
               end
            else
               line.Visible = false
            end
         end
      else
         table.clear(data.positions)
         for i = 1, TRAIL_MAX_SEGMENTS do
            data.trailLines[i].Visible = false
         end
      end

      local rootVP = cam:WorldToViewportPoint(root.Position)

      -- 3D Hitbox (near-plane Z > 0 check per edge)
      if S.Box3D then
         local pts = GetBoxPoints(cam, root.CFrame, Vector3.new(4, 5.5, 2.2))
         for i, edge in ipairs(BOX_EDGES) do
            local a, b = pts[edge[1]], pts[edge[2]]
            local line = data.lines[i]
            if a.Z > 0 and b.Z > 0 then
               line.From = Vector2.new(a.X, a.Y)
               line.To = Vector2.new(b.X, b.Y)
               line.Color = S.BoxColor
               line.Visible = true
            else
               line.Visible = false
            end
         end
      else
         for i = 1, 12 do data.lines[i].Visible = false end
      end

      -- Look Direction (from Head forward)
      if S.LookLines and head then
         local sVP = cam:WorldToViewportPoint(head.Position)
         local eVP = cam:WorldToViewportPoint(head.Position + (head.CFrame.LookVector * 6))
         if sVP.Z > 0 and eVP.Z > 0 then
            data.lookLine.From = Vector2.new(sVP.X, sVP.Y)
            data.lookLine.To = Vector2.new(eVP.X, eVP.Y)
            data.lookLine.Color = Color3.new(1, 1, 1)
            data.lookLine.Visible = true
         else
            data.lookLine.Visible = false
         end
      else
         data.lookLine.Visible = false
      end

      -- Dynamic Health Bar (scales to projected character height)
      if S.HealthBars and rootVP.Z > 0 then
         local topPos = (head and head.Position + Vector3.new(0, 1, 0)) or (root.Position + Vector3.new(0, 3, 0))
         local botPos = root.Position - Vector3.new(0, 3, 0)
         local topVP = cam:WorldToViewportPoint(topPos)
         local botVP = cam:WorldToViewportPoint(botPos)
         if topVP.Z > 0 and botVP.Z > 0 then
            local barH = math.clamp(botVP.Y - topVP.Y, 16, 400)
            local xOff = math.max(barH * 0.35, 10)
            local xPos = rootVP.X - xOff
            local hp = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)

            data.hpBg.From = Vector2.new(xPos, botVP.Y + 1)
            data.hpBg.To = Vector2.new(xPos, topVP.Y - 1)
            data.hpBg.Visible = true

            data.hpBar.From = Vector2.new(xPos, botVP.Y)
            data.hpBar.To = Vector2.new(xPos, botVP.Y - (barH * hp))
            data.hpBar.Color = Color3.fromHSV(hp * 0.33, 1, 1)
            data.hpBar.Visible = true
         else
            data.hpBg.Visible = false
            data.hpBar.Visible = false
         end
      else
         data.hpBg.Visible = false
         data.hpBar.Visible = false
      end

      -- Distance / Name Drawing Text (suppressed if Elite Head Tags handles it)
      local showDrawDist = S.Distance and not S.HeadTags
      local showDrawName = S.Names and not S.HeadTags
      if (showDrawDist or showDrawName) and (head or root) then
         local anchor = (head and head.Position + Vector3.new(0, 1.8, 0)) or (root.Position + Vector3.new(0, 3.2, 0))
         local hVP, hOn = cam:WorldToViewportPoint(anchor)
         if hOn and hVP.Z > 0 then
            local textOut
            if showDrawName and showDrawDist then
               local dist = math.floor((root.Position - viewerOrigin).Magnitude)
               textOut = string.format("%s\n[%d studs]", player.DisplayName, dist)
            elseif showDrawDist then
               local dist = math.floor((root.Position - viewerOrigin).Magnitude)
               textOut = string.format("[%d studs]", dist)
            else
               textOut = player.DisplayName
            end
            data.nameText.Text = textOut
            data.nameText.Position = Vector2.new(hVP.X, hVP.Y)
            data.nameText.Color = S.NameColor
            data.nameText.Visible = true
         else
            data.nameText.Visible = false
         end
      else
         data.nameText.Visible = false
      end
   end
end)

for _, p in ipairs(Players:GetPlayers()) do
   if p ~= LP then CreateESPData(p) end
end

local plrAddedConn = Players.PlayerAdded:Connect(function(p)
   if p ~= LP then
      CreateESPData(p)
      if _G.ESPSettings.HeadTags then
         AttachHeadTag(p)
      end
   end
end)

local plrRemovingConn = Players.PlayerRemoving:Connect(function(p)
   DestroyESPData(p)
   RemoveHeadTag(p)
end)

-- [ UI CONSTRUCTION ]
Tab:CreateSection("Tactical Combat")

Tab:CreateToggle({
   Name = "Master Enable",
   CurrentValue = false,
   Flag = "V_M",
   Callback = function(V)
      _G.ESPSettings.Enabled = V
      Log("ESP System " .. (V and "Activated" or "Deactivated"), V and "success" or "warn")
   end,
})

Tab:CreateToggle({
   Name = "3D Hitbox",
   CurrentValue = false,
   Flag = "V_3B",
   Callback = function(V)
      _G.ESPSettings.Box3D = V
      Log("3D Hitbox ESP " .. (V and "On" or "Off"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Look Direction",
   CurrentValue = false,
   Flag = "V_LD",
   Callback = function(V)
      _G.ESPSettings.LookLines = V
      Log("Look Lines " .. (V and "Visible" or "Hidden"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Dynamic Health Bar",
   CurrentValue = false,
   Flag = "V_HB",
   Callback = function(V)
      _G.ESPSettings.HealthBars = V
      Log("Health Bars " .. (V and "Visible" or "Hidden"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Show Distance",
   CurrentValue = false,
   Flag = "V_SD",
   Callback = function(V)
      _G.ESPSettings.Distance = V
      Log("Distance ESP " .. (V and "Enabled" or "Disabled"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Elite Head Tags",
   CurrentValue = false,
   Flag = "V_HT",
   Callback = function(Value)
      _G.ESPSettings.HeadTags = Value
      _G.HeadTagsEnabled = Value
      if Value then
         Log("Head Tags: Persistent Mode Active", "success")
         for _, p in ipairs(Players:GetPlayers()) do
            AttachHeadTag(p)
         end
      else
         for _, p in ipairs(Players:GetPlayers()) do
            RemoveHeadTag(p)
         end
         HeadTagFolder:ClearAllChildren()
         Log("Head Tags: Disabled & Cleaned", "info")
      end
   end,
})

Tab:CreateToggle({
   Name = "Breadcrumbs (Trails)",
   CurrentValue = false,
   Flag = "V_BC",
   Callback = function(V)
      _G.ESPSettings.Breadcrumbs = V
      Log("Player Trails " .. (V and "Active" or "Inactive"), "info")
   end,
})

Tab:CreateSection("Map & Environment")

Tab:CreateToggle({
   Name = "Fullbright",
   CurrentValue = false,
   Flag = "V_FB",
   Callback = function(V)
      _G.ESPSettings.Fullbright = V
      Log("Fullbright Mode " .. (V and "Active" or "Disabled"), V and "success" or "info")
   end,
})

Tab:CreateToggle({
   Name = "No Fog",
   CurrentValue = false,
   Flag = "V_NF",
   Callback = function(V)
      _G.ESPSettings.NoFog = V
      Log("Fog Removal " .. (V and "Active" or "Disabled"), "info")
   end,
})

Tab:CreateSection("Local Enhancements")

Tab:CreateSlider({
   Name = "FOV Changer",
   Range = {50, 120},
   Increment = 1,
   CurrentValue = math.clamp(math.round(LightingDefaults.FOV), 50, 120),
   Flag = "V_FOV",
   Callback = function(V)
      _G.ESPSettings.FOV = V
      _G.ESPSettings.FOVOverride = (V ~= math.round(LightingDefaults.FOV))
      if not _G.ESPSettings.FOVOverride and workspace.CurrentCamera then
         workspace.CurrentCamera.FieldOfView = LightingDefaults.FOV
      end
      Log("Field of View updated: " .. V, "info")
   end,
})

Tab:CreateSlider({
   Name = "VM Transparency",
   Range = {0, 1},
   Increment = 0.1,
   CurrentValue = 0,
   Flag = "V_VM",
   Callback = function(V)
      _G.ESPSettings.VMTrans = V
      Log("Viewmodel Transparency: " .. V, "info")
   end,
})

Tab:CreateToggle({
   Name = "Force Third Person",
   CurrentValue = false,
   Flag = "V_TP",
   Callback = function(V)
      _G.ESPSettings.ThirdPerson = V
      Log("Force Third Person " .. (V and "Enabled" or "Disabled"), "info")
   end,
})

Tab:CreateSection("Elite Aesthetic")

Tab:CreateToggle({
   Name = "Cartoon Outline",
   CurrentValue = false,
   Flag = "V_OL",
   Callback = function(V)
      _G.ESPSettings.Outline = V
      Log("Cartoon Outlines " .. (V and "Enabled" or "Disabled"), "info")
   end,
})

Tab:CreateToggle({
   Name = "Rainbow RGB Mode",
   CurrentValue = false,
   Flag = "V_RB",
   Callback = function(V)
      _G.ESPSettings.Rainbow = V
      Log("Rainbow RGB Mode " .. (V and "Active" or "Inactive"), "success")
   end,
})

Tab:CreateToggle({
   Name = "Center Crosshair",
   CurrentValue = false,
   Flag = "V_CH",
   Callback = function(V)
      _G.ESPSettings.Crosshair = V
      Log("Custom Crosshair " .. (V and "Visible" or "Hidden"), "info")
   end,
})

Tab:CreateColorPicker({
   Name = "Crosshair Color",
   Color = Color3.new(0, 1, 0),
   Flag = "V_CHC",
   Callback = function(V)
      _G.ESPSettings.CrossColor = V
      Log("Crosshair Color updated", "info")
   end,
})

-- [ FULL CLEANUP ON RELOAD ]
_G._EliteVisualCleanup = function()
   if mainRenderConn then mainRenderConn:Disconnect() end
   if plrAddedConn then plrAddedConn:Disconnect() end
   if plrRemovingConn then plrRemovingConn:Disconnect() end

   for _, p in ipairs(Players:GetPlayers()) do
      DestroyESPData(p)
      RemoveHeadTag(p)
   end

   if HeadTagFolder then HeadTagFolder:Destroy() end
   if CrosshairGui then CrosshairGui:Destroy() end

   RestoreDefaultHealthBars()
   RestoreViewmodelTrans()

   if appliedFullbright then
      Lighting.Ambient = LightingDefaults.Ambient
      Lighting.OutdoorAmbient = LightingDefaults.OutdoorAmbient
      Lighting.GlobalShadows = LightingDefaults.GlobalShadows
   end
   if appliedNoFog then
      Lighting.FogEnd = LightingDefaults.FogEnd
      Lighting.FogStart = LightingDefaults.FogStart
   end
   if appliedThirdPerson then
      LP.CameraMaxZoomDistance = LightingDefaults.MaxZoom
      LP.CameraMinZoomDistance = LightingDefaults.MinZoom
   end
   if _G.ESPSettings.FOVOverride and workspace.CurrentCamera then
      workspace.CurrentCamera.FieldOfView = LightingDefaults.FOV
   end
end
