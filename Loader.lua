-- Elite-Utility-Hub Bootstrapper
local github_url = "https://raw.githubusercontent.com/duckdosa123-art/Elite-Utility-Hub/main/Main.lua?t=" .. tostring(os.time())

local success, result = pcall(function()
	return game:HttpGet(github_url)
end)

if not success or type(result) ~= "string" or #result == 0 then
	return warn("Elite-Utility-Hub HTTP failed: " .. tostring(result))
end

local fn, synErr = loadstring(result)
if not fn then
	return warn("Elite-Utility-Hub syntax error: " .. tostring(synErr))
end

local ok, runErr = pcall(fn)
if not ok then
	warn("Elite-Utility-Hub runtime error: " .. tostring(runErr))
end
