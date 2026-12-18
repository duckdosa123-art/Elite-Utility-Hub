-- [[ ELITE-UTILITY-HUB: PRODUCTION LOADER ]]
if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")

local LP = Players.LocalPlayer
while not LP do
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	LP = Players.LocalPlayer
end

-- 0. IDEMPOTENT RELOAD CLEANUP
if type(_G._EliteHubCleanup) == "function" then
	pcall(_G._EliteHubCleanup)
end

-- Fetch & validate Rayfield safely
local rfOk, rfChunk = pcall(function()
	return game:HttpGet("https://sirius.menu/rayfield")
end)
if not rfOk or type(rfChunk) ~= "string" or #rfChunk == 0 then
	return warn("Elite-Hub: Failed to download Rayfield UI library.")
end

local rfLoader, rfSyntaxErr = loadstring(rfChunk)
if not rfLoader then
	return warn("Elite-Hub: Rayfield syntax error | " .. tostring(rfSyntaxErr))
end

local rfExecOk, Rayfield = pcall(rfLoader)
if not rfExecOk or type(Rayfield) ~= "table" then
	return warn("Elite-Hub: Rayfield failed to initialize | " .. tostring(Rayfield))
end

-- 1. GLOBAL CONSTANTS
_G.LP = LP
_G.HttpService = HttpService
_G.TeleportService = TeleportService
_G.RunService = RunService
_G.Rayfield = Rayfield
_G.ActiveTools = {}

local Window = Rayfield:CreateWindow({
	Name = "Elite-Utility-Hub",
	LoadingTitle = "Modular System Loading...",
	LoadingSubtitle = "by Ducky",
	Theme = "Default",
	ConfigurationSaving = {
		Enabled = true,
		FolderName = "EliteUtilHub",
		FileName = "MainConfig",
	},
})

-- 2. CREATE TABS (Global Assignment)
_G.MainTab   = Window:CreateTab("Home", 4483362458)
_G.MoveTab   = Window:CreateTab("Movement", 4483362458)
_G.VisualTab = Window:CreateTab("Visuals", 4483362458)
_G.MiscTab   = Window:CreateTab("Misc", 4483362458)
_G.ToolTab   = Window:CreateTab("Tools", 4483362458)
_G.PartTab   = Window:CreateTab("Part control", 4483362458)
_G.TrollTab  = Window:CreateTab("Fun", 4483362458)
_G.FeTab     = Window:CreateTab("FE Scripts", 4483362458)
_G.AdminTab  = Window:CreateTab("Admin and dev", 4483362458)
_G.LogTab    = Window:CreateTab("Logs", 4483362458)

-- 3. GLOBAL LOGGER (Crash-Safe)
_G.EliteLogs = {}
_G.EliteLog = function(msg, logType)
	local timestamp = os.date("%H:%M:%S")
	local prefix = (logType == "success" and "🟢 SUCCESS")
		or (logType == "warn" and "🟡 WARN")
		or (logType == "error" and "🔴 ERROR")
		or "⚪ INFO"

	table.insert(_G.EliteLogs, 1, string.format("[%s] %s: %s", timestamp, prefix, tostring(msg)))
	while #_G.EliteLogs > 50 do
		table.remove(_G.EliteLogs)
	end

	if type(_G.UpdateLogUI) == "function" then
		pcall(_G.UpdateLogUI)
	end
end

-- 4. SMART PARALLEL FETCH + DETERMINISTIC INJECTION ENGINE
local REPO_URL = "https://raw.githubusercontent.com/duckdosa123-art/Elite-Utility-Hub/main/Modules/"

local ModuleMappings = {
	["Movement.lua"]  = "_G.MoveTab",
	["Visual.lua"]    = "_G.VisualTab",
	["Misc.lua"]      = "_G.MiscTab",
	["Tool.lua"]      = "_G.ToolTab",
	["Part.lua"]      = "_G.PartTab",
	["Troll.lua"]     = "_G.TrollTab",
	["Fescripts.lua"] = "_G.FeTab",
	["AdminCmd.lua"]  = "_G.AdminTab",
	["Log.lua"]       = "_G.LogTab",
}

local function IsValidSource(body)
	if type(body) ~= "string" then return false end
	local trimmed = body:match("^%s*(.-)%s*$") or ""
	if trimmed == "" then return false end
	if trimmed:match("^404:") or trimmed:match("^400:") or trimmed:match("^<") then
		return false
	end
	return true
end

local function FetchModuleSource(fileName)
	local url = REPO_URL .. fileName
	for attempt = 1, 2 do
		local ok, res = pcall(function()
			return game:HttpGet(url)
		end)
		if ok and IsValidSource(res) then
			-- Strip UTF-8 BOM if present so header concatenation never fails syntax check
			res = res:gsub("^\239\187\191", "")
			return true, res
		end
		if attempt == 1 then
			task.wait(0.2)
		end
	end
	return false, nil
end

local function ExecuteModule(fileName, source, onDone)
	local tabVar = ModuleMappings[fileName] or "_G.MainTab"
	-- Single-line header keeps module error line numbers off by at most 1
	local header = string.format(
		"local Tab=%s;local LP=_G.LP;local ActiveTools=_G.ActiveTools;local TeleportService=_G.TeleportService;local RunService=_G.RunService;local HttpService=_G.HttpService;local Rayfield=_G.Rayfield;\n",
		tabVar
	)

	local func, syntaxErr = loadstring(header .. source, "@" .. fileName)
	if not func then
		local errMsg = "Syntax Error in " .. fileName .. " | " .. tostring(syntaxErr)
		warn("Elite-Hub: " .. errMsg)
		_G.EliteLog(errMsg, "error")
		onDone(false)
		return
	end

	task.spawn(function()
		local ok, runErr = xpcall(func, debug.traceback)
		if not ok then
			local errMsg = "Execution Error in " .. fileName .. " | " .. tostring(runErr)
			warn("Elite-Hub: " .. errMsg)
			_G.EliteLog(errMsg, "error")
		end
		onDone(ok)
	end)
end

-- Expose hub-wide cleanup for reloads
_G._EliteHubCleanup = function()
	if type(_G._ElitePartCleanup) == "function" then
		pcall(_G._ElitePartCleanup)
	end
	local oldRf = rawget(_G, "Rayfield")
	if type(oldRf) == "table" and type(oldRf.Destroy) == "function" then
		pcall(oldRf.Destroy, oldRf)
	end
end

-- 5. RUN LOADER (Parallel Fetch -> Ordered UI Injection -> Restore Saved Config)
task.spawn(function()
	local startClock = os.clock()
	local modules = {
		"Log.lua",
		"Movement.lua",
		"Visual.lua",
		"Misc.lua",
		"Tool.lua",
		"Part.lua",
		"Troll.lua",
		"Fescripts.lua",
		"AdminCmd.lua",
	}

	local fetched = {}
	local remainingFetch = #modules

	for _, moduleName in ipairs(modules) do
		task.spawn(function()
			local ok, src = FetchModuleSource(moduleName)
			fetched[moduleName] = ok and src or false
			remainingFetch -= 1
		end)
	end

	-- Wait for parallel downloads (capped at 8s)
	local fetchDeadline = os.clock() + 8
	while remainingFetch > 0 and os.clock() < fetchDeadline do
		task.wait(0.05)
	end

	local loadedCount = 0
	local totalCount = #modules
	local pendingExec = 0

	for _, moduleName in ipairs(modules) do
		local src = fetched[moduleName]
		if type(src) == "string" then
			pendingExec += 1
			ExecuteModule(moduleName, src, function(success)
				if success then
					loadedCount += 1
				end
				pendingExec -= 1
			end)
			-- Brief frame yield keeps Rayfield UI responsive during tab population
			task.wait(0.05)
		else
			local errMsg = "GitHub File Missing or Unreachable: " .. moduleName
			warn("Elite-Hub: " .. errMsg)
			_G.EliteLog(errMsg, "error")
		end
	end

	-- Wait briefly for module init threads to finish creating flags before loading config
	local execDeadline = os.clock() + 2.5
	while pendingExec > 0 and os.clock() < execDeadline do
		task.wait(0.05)
	end

	if type(Rayfield.LoadConfiguration) == "function" then
		pcall(Rayfield.LoadConfiguration, Rayfield)
	end

	local elapsed = os.clock() - startClock
	local summary = string.format("Elite-Utility-Hub Loaded (%d/%d modules in %.2fs)", loadedCount, totalCount, elapsed)
	_G.EliteLog(summary, loadedCount == totalCount and "success" or "warn")
	_G.MainTab:CreateParagraph({
		Title = "Welcome!",
		Content = string.format("Elite-Utility-Hub is now active. Loaded %d/%d modules in %.2fs.", loadedCount, totalCount, elapsed),
	})
end)
