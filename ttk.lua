-- ==========================================================
-- TTK 0.1.0  tier=free
-- built 2026-12-12T20:08:48Z
-- ==========================================================

local api = (function()
-- ============================================================
-- core - the runtime every module binds to.
-- nothing game-specific lives here yet; that comes after probe.
-- ============================================================

local Players = game:GetService("Players")
local RS      = game:GetService("ReplicatedStorage")
local WS      = game:GetService("Workspace")
local Run     = game:GetService("RunService")
local HS      = game:GetService("HttpService")

local genv = (getgenv and getgenv()) or _G
if genv.TTK then return genv.TTK end   -- singleton

local api = {}
api.version = "0.1.0"
api.tier    = genv.TTK_TIER or "free"
api.modules = {}
api.cfg     = {}
api.conns   = {}

-- ------------------------------------------------------------
-- logging
-- ------------------------------------------------------------
local function log(fmt, ...)
	local ok, s = pcall(string.format, fmt, ...)
	pcall(print, "[ttk] " .. (ok and s or tostring(fmt)))
end
api.log = log

-- ------------------------------------------------------------
-- drawing wrapper: null-safe, so a missing Drawing lane never
-- takes the whole build down
-- ------------------------------------------------------------
local Drawing = rawget(_G, "Drawing")
api.hasDrawing = Drawing ~= nil

local Draw = {}
Draw.__index = Draw

function Draw.new(class)
	local obj
	if Drawing and Drawing[class] then
		local ok, d = pcall(function() return Drawing.new(class) end)
		if ok then obj = d end
	end
	local self = setmetatable({ _obj = obj, visible = false }, Draw)
	return self
end

function Draw:set(props)
	if not self._obj then return self end
	for k, v in pairs(props) do
		pcall(function() self._obj[k] = v end)
	end
	return self
end

function Draw:show(v)
	self.visible = v
	if self._obj then pcall(function() self._obj.Visible = v end) end
	return self
end

function Draw:destroy()
	if self._obj then pcall(function() self._obj:Remove() end) end
	self._obj = nil
end
api.Draw = Draw

-- ------------------------------------------------------------
-- player cache, 20 Hz
-- ------------------------------------------------------------
api.players = {}
api.localPlayer = Players.LocalPlayer or nil
api.connections = {}

local function isAlive(plr)
	local c = plr.Character
	if not c then return false, nil end
	local h = c:FindFirstChildOfClass("Humanoid")
	if not h or h.Health <= 0 then return false, h end
	return true, h
end
api.isAlive = isAlive

local function rebuild()
	local list = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= api.localPlayer then
			local alive, hum = isAlive(plr)
			local char = plr.Character
			local root = char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Torso"))
			if alive and root then
				table.insert(list, { plr = plr, char = char, hum = hum, root = root })
			end
		end
	end
	api.players = list
end

local acc = 0
api.conns.heartbeat = Run.Heartbeat:Connect(function(dt)
	acc = acc + dt
	if acc < 0.05 then return end
	acc = 0
	pcall(rebuild)
end)
table.insert(api.connections, api.conns.heartbeat)

-- ------------------------------------------------------------
-- world to screen
-- ------------------------------------------------------------
function api.w2s(pos)
	local cam = WS.CurrentCamera
	if not cam then return nil end
	local ok, sp, onScreen = pcall(function()
		local v = cam:WorldToViewportPoint(pos)
		return v, v.Z > 0
	end)
	if not ok or not sp or not onScreen then return nil end
	local vp = cam.ViewportSize
	return Vector2.new(sp.X, sp.Y), vp
end

-- ------------------------------------------------------------
-- config
-- ------------------------------------------------------------
local CFG_FILE = "ttk_config.json"

function api.saveCfg()
	local ok, enc = pcall(function() return HS:JSONEncode(api.cfg) end)
	if ok and writefile then pcall(writefile, CFG_FILE, enc) end
end

function api.loadCfg()
	if not readfile or not isfile then return end
	if not isfile(CFG_FILE) then return end
	local ok, raw = pcall(readfile, CFG_FILE)
	if not ok or not raw then return end
	local okD, data = pcall(function() return HS:JSONDecode(raw) end)
	if okD and type(data) == "table" then api.cfg = data end
end

function api.get(path, default)
	local node = api.cfg
	for part in tostring(path):gmatch("[^%.]+") do
		if type(node) ~= "table" then return default end
		node = node[part]
	end
	if node == nil then return default end
	return node
end

function api.set(path, value)
	local parts = {}
	for part in tostring(path):gmatch("[^%.]+") do table.insert(parts, part) end
	local node = api.cfg
	for i = 1, #parts - 1 do
		if type(node[parts[i]]) ~= "table" then node[parts[i]] = {} end
		node = node[parts[i]]
	end
	node[parts[#parts]] = value
end

-- ------------------------------------------------------------
-- scheduler
-- ------------------------------------------------------------
local tasks = {}

function api.every(interval, fn)
	table.insert(tasks, { t = 0, i = interval, fn = fn, alive = true })
	return tasks[#tasks]
end

api.conns.taskLoop = Run.Heartbeat:Connect(function(dt)
	for _, task in ipairs(tasks) do
		if task.alive then
			task.t = task.t + dt
			if task.t >= task.i then
				task.t = 0
				pcall(task.fn)
			end
		end
	end
end)
table.insert(api.connections, api.conns.taskLoop)

-- ------------------------------------------------------------
-- remote registry: discovered at boot, refreshed on demand
-- ------------------------------------------------------------
api.remotes = {}

function api.scanRemotes()
	api.remotes = {}
	local function walk(inst, depth)
		if depth > 5 then return end
		for _, c in ipairs(inst:GetChildren()) do
			local cls = c.ClassName
			if cls == "RemoteEvent" or cls == "UnreliableRemoteEvent" or cls == "RemoteFunction" then
				api.remotes[c:GetFullName()] = c
				local short = c.Name
				api.remotes[short] = api.remotes[short] or c
			end
			if #c:GetChildren() > 0 then walk(c, depth + 1) end
		end
	end
	walk(RS, 0)
	local n = 0
	for _ in pairs(api.remotes) do n = n + 1 end
	log("remotes indexed: %d", n)
	return api.remotes
end

function api.remote(fragment)
	for path, obj in pairs(api.remotes) do
		if path:find(fragment, 1, true) then return obj end
	end
	return nil
end

function api.remoteAll(fragment)
	local out = {}
	for path, obj in pairs(api.remotes) do
		if path:find(fragment, 1, true) then table.insert(out, obj) end
	end
	return out
end

-- ------------------------------------------------------------
-- module host
-- ------------------------------------------------------------
function api.load(mod)
	if type(mod) ~= "table" or not mod.id then
		log("bad module")
		return false
	end
	if api.modules[mod.id] then return true end
	if mod.deps then
		for _, dep in ipairs(mod.deps) do
			if dep ~= "core" and not api.modules[dep] then
				log("module %s missing dep %s", mod.id, dep)
				return false
			end
		end
	end
	local ok, err = pcall(mod.init, api)
	if not ok then
		log("module %s failed: %s", mod.id, tostring(err))
		return false
	end
	api.modules[mod.id] = mod
	log("module %s v%s loaded (%s)", mod.id, tostring(mod.version), tostring(mod.tier))
	return true
end

function api.unloadAll()
	for id, mod in pairs(api.modules) do
		if mod.stop then pcall(mod.stop) end
	end
	api.modules = {}
end

-- ------------------------------------------------------------
-- humaniser: shared by anything that automates input
-- ------------------------------------------------------------
api.humaniser = {
	enabled = true,
	chance  = 88,
	jitter  = 0.09,
}

function api.roll()
	if not api.humaniser.enabled then return true end
	return math.random(1, 100) <= api.humaniser.chance
end

function api.jitterPoint(pos)
	local j = api.humaniser.jitter
	if j <= 0 or type(pos) ~= "Vector3" then return pos end
	local function axis()
		return (math.random() * 2 - 1) * j
	end
	return pos + Vector3.new(axis(), axis(), axis())
end

-- ------------------------------------------------------------
-- ban surface watch: anything named like a detection gets
-- listened to and written to disk so the next ban has a reason
-- ------------------------------------------------------------
api.banLog = {}

function api.watchBanSurface()
	if not api.banRemotes then api.scanRemotes() end
	local watched = 0
	for path, obj in pairs(api.remotes) do
		local low = path:lower()
		if low:find("convict") or low:find("ban") or low:find("sanction") or low:find("detect") then
			if obj:IsA("RemoteEvent") or obj:IsA("UnreliableRemoteEvent") then
				local ok = pcall(function()
					obj.OnClientEvent:Connect(function(...)
						local parts = {}
						for i = 1, select("#", ...) do
							local v = select(i, ...)
							if #parts < 4 then table.insert(parts, tostring(v):sub(1, 80)) end
						end
						local line = os.date("%Y-%m-%d %H:%M:%S") .. "  " .. path .. "  " .. table.concat(parts, " ")
						table.insert(api.banLog, line)
						if appendfile then pcall(appendfile, "ttk_ban.txt", line .. "\n") end
						warn("[ttk] SERVER SAYS: " .. line)
					end)
				end)
				if ok then watched = watched + 1 end
			end
		end
	end
	log("ban surface remotes watched: %d", watched)
end

-- ------------------------------------------------------------
-- boot
-- ------------------------------------------------------------
api.startTime = os.clock()
genv.TTK = api

api.loadCfg()
api.scanRemotes()

log("core %s up - tier=%s drawing=%s", api.version, api.tier, tostring(api.hasDrawing))
return api

end)()

local MODS = {
    ["esp"] = function() return (function()
-- ============================================================
-- esp - read only. no packets, no hooks, no writes.
-- boxes, name, distance, health, tracer.
-- ============================================================

local Players = game:GetService("Players")
local WS      = game:GetService("Workspace")

return {
	id = "esp",
	version = "1.0.0",
	tier = "free",
	deps = { "core" },

	init = function(api)
		local maxDist = api.get("esp.maxDistance", 500)
		local enabled  = api.get("esp.enabled", true)

		api.set("esp.enabled", enabled)
		api.set("esp.maxDistance", maxDist)
		api.set("esp.box", api.get("esp.box", true))
		api.set("esp.name", api.get("esp.name", true))
		api.set("esp.distance", api.get("esp.distance", true))
		api.set("esp.health", api.get("esp.health", true))
		api.set("esp.tracer", api.get("esp.tracer", false))

		local cache = {}   -- [player] = { box, name, dist, health, tracer }

		local function make(plr)
			local set = {
				box     = api.Draw.new("Square"),
				outline = api.Draw.new("Square"),
				name    = api.Draw.new("Text"),
				dist    = api.Draw.new("Text"),
				health  = api.Draw.new("Square"),
				tracer  = api.Draw.new("Line"),
			}
			set.box:set({ Color = Color3.fromRGB(90, 220, 255), Thickness = 1, Filled = false, Transparency = 0.4 })
			set.outline:set({ Color = Color3.fromRGB(0, 0, 0), Thickness = 3, Filled = false, Transparency = 0.6 })
			set.name:set({ Color = Color3.fromRGB(255, 255, 255), Size = 13, Center = true, Outline = true, OutlineColor = Color3.new(0, 0, 0) })
			set.dist:set({ Color = Color3.fromRGB(170, 170, 170), Size = 12, Center = true, Outline = true, OutlineColor = Color3.new(0, 0, 0) })
			set.health:set({ Color = Color3.fromRGB(70, 230, 120), Thickness = 2, Filled = true, Transparency = 0.2 })
			set.tracer:set({ Color = Color3.fromRGB(90, 220, 255), Thickness = 1, Transparency = 0.5 })
			cache[plr] = set
			return set
		end

		local function hide(set)
			set.box:show(false)
			set.outline:show(false)
			set.name:show(false)
			set.dist:show(false)
			set.health:show(false)
			set.tracer:show(false)
		end

		local root = nil
		local function localRoot()
			local lp = Players.LocalPlayer
			local c = lp and lp.Character
			return c and (c:FindFirstChild("HumanoidRootPart") or c:FindFirstChild("Torso"))
		end

		local conn = game:GetService("RunService").RenderStepped:Connect(function()
			if not api.get("esp.enabled", true) then
				for _, set in pairs(cache) do hide(set) end
				return
			end
			if not api.hasDrawing then return end

			root = root or localRoot()
			local cam = WS.CurrentCamera
			if not cam then return end
			local camPos = cam.CFrame.Position

			local seen = {}
			for _, entry in ipairs(api.players) do
				local set = cache[entry.plr] or make(entry.plr)
				seen[entry.plr] = true

				local head = entry.char:FindFirstChild("Head")
				local hrp = entry.root
				if not head or not hrp then hide(set) else
					local pos = hrp.Position
					local dist = (pos - camPos).Magnitude
					local maxD = api.get("esp.maxDistance", 500)

					local top, _ = api.w2s((head.Position + Vector3.new(0, 0.6, 0)))
					local bottom, _ = api.w2s(pos - Vector3.new(0, 2.6, 0))

					if dist > maxD or not top or not bottom then
						hide(set)
					else
						local h = bottom.Y - top.Y
						local w = h * 0.55
						local x = top.X - w / 2

						set.outline:set({ Size = Vector2.new(w, h) })
						set.outline:show(true)
						set.outline:set({ Position = Vector2.new(x, top.Y) })

						set.box:set({ Size = Vector2.new(w, h) })
						set.box:set({ Position = Vector2.new(x, top.Y) })
						set.box:show(api.get("esp.box", true))

						if api.get("esp.name", true) then
							set.name:set({ Text = entry.plr.Name })
							set.name:set({ Position = Vector2.new(top.X, top.Y - 16) })
							set.name:show(true)
						else
							set.name:show(false)
						end

						if api.get("esp.distance", true) then
							set.dist:set({ Text = string.format("%dm", math.floor(dist)) })
							set.dist:set({ Position = Vector2.new(top.X, bottom.Y + 2) })
							set.dist:show(true)
						else
							set.dist:show(false)
						end

						if api.get("esp.health", true) then
							local frac = math.clamp(entry.hum.Health / math.max(entry.hum.MaxHealth, 1), 0, 1)
							local bh = h * frac
							set.health:set({ Size = Vector2.new(3, bh) })
							set.health:set({ Position = Vector2.new(x - 5, top.Y + (h - bh)) })
							set.health:show(true)
						else
							set.health:show(false)
						end

						if api.get("esp.tracer", false) then
							local vp = cam.ViewportSize
							set.tracer:set({ From = Vector2.new(vp.X / 2, vp.Y), To = Vector2.new(top.X, bottom.Y) })
							set.tracer:show(true)
						else
							set.tracer:show(false)
						end
					end
				end
			end

			for plr, set in pairs(cache) do
				if not seen[plr] then hide(set) end
			end
		end)

		return {
			stop = function()
				pcall(function() conn:Disconnect() end)
				for _, set in pairs(cache) do
					for _, obj in pairs(set) do obj:destroy() end
				end
				cache = {}
			end,
		}
	end,
}

end)() end,
}

local ORDER = { "esp" }

for _, id in ipairs(ORDER) do
    local ok, mod = pcall(MODS[id])
    if ok and mod then api.load(mod) end
end
