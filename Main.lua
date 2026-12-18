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

-- 4. SEQUENTIAL SAFE INJECTION ENGINE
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
	if type(body) ~= "string" or #body == 0 then return false end
	-- Only inspect the start of the file (avoids heavy pattern matching on 40KB+ modules)
	local head = body:sub(1, 200):match("^%s*(.*)$") or ""
	if head == "" then return false end
	if head:match("^404:") or head:match("^400:") or head:match("^<") then
		return false
	end
	return true
end

local failedModules = {}

local function LoadModule(fileName)
	local ok, result = pcall(function()
		return game:HttpGet(REPO_URL .. fileName .. "?t=" .. tostring(os.time()))
	end)

	if not ok or not IsValidSource(result) then
		local reason = ok and "404 / Empty response" or tostring(result)
		local errMsg = "GitHub File Missing or Unreachable: " .. fileName .. " (" .. reason .. ")"
		warn("Elite-Hub: " .. errMsg)
		_G.EliteLog(errMsg, "error")
		table.insert(failedModules, fileName .. ": HTTP")
		return false, true
	end

	-- Strip UTF-8 BOM if present
	result = result:gsub("^\239\187\191", "")

	local tabVar = ModuleMappings[fileName] or "_G.MainTab"
	local header = string.format(
		"local Tab=%s;local LP=_G.LP;local ActiveTools=_G.ActiveTools;local TeleportService=_G.TeleportService;local RunService=_G.RunService;local HttpService=_G.HttpService;local Rayfield=_G.Rayfield;\n",
		tabVar
	)

	local func, syntaxErr = loadstring(header .. result)
	if not func then
		local errMsg = "Syntax Error in " .. fileName .. " | " .. tostring(syntaxErr)
		warn("Elite-Hub: " .. errMsg)
		_G.EliteLog(errMsg, "error")
		table.insert(failedModules, fileName .. ": Syntax")
		return false, true
	end

	local finished = false
	local succeeded = true
	task.spawn(function()
		local runOk, runErr = pcall(func)
		finished = true
		if not runOk then
			succeeded = false
			local errMsg = "Execution Error in " .. fileName .. " | " .. tostring(runErr)
			warn("Elite-Hub: " .. errMsg)
			_G.EliteLog(errMsg, "error")
			table.insert(failedModules, fileName .. ": Runtime")
		end
	end)

	-- Brief yield for UI stability (and catch immediate runtime errors)
	task.wait(0.15)
	return succeeded, finished
end

-- Expose hub-wide cleanup for reloads
_G._EliteHubCleanup = function()
	if type(_G._ElitePartCleanup) == "function" then
		pcall(_G._ElitePartCleanup)
	end
	if type(_G._EliteTrollCleanup) == "function" then
		pcall(_G._EliteTrollCleanup)
	end
	local oldRf = rawget(_G, "Rayfield")
	if type(oldRf) == "table" and type(oldRf.Destroy) == "function" then
		pcall(oldRf.Destroy, oldRf)
	end
end

-- 5. RUN LOADER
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

	local loadedCount = 0
	for _, moduleName in ipairs(modules) do
		local ok = LoadModule(moduleName)
		if ok then
			loadedCount += 1
		end
	end

	-- Let modules settle briefly before restoring saved Rayfield flags
	task.wait(0.25)
	if type(Rayfield.LoadConfiguration) == "function" then
		pcall(Rayfield.LoadConfiguration, Rayfield)
	end

	local elapsed = os.clock() - startClock
	local summary = string.format("Elite-Utility-Hub Loaded (%d/%d modules in %.2fs)", loadedCount, #modules, elapsed)
	_G.EliteLog(summary, loadedCount == #modules and "success" or "warn")

	local contentText = string.format("Elite-Utility-Hub is now active. Loaded %d/%d modules in %.2fs.", loadedCount, #modules, elapsed)
	if #failedModules > 0 then
		contentText = contentText .. "\nFailed: " .. table.concat(failedModules, ", ")
	end

	_G.MainTab:CreateParagraph({
		Title = "Welcome!",
		Content = contentText,
	})
end)
