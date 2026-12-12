-- ============================================================
-- TTK loader  -  the only file users run
--
--   loadstring(game:HttpGet("https://raw.githubusercontent.com/OWNER/ttk-dist/main/loader.lua"))()
--
-- resolves the manifest, picks a bundle for the current tier,
-- runs it. tier "pro" is not in the public repo - the manifest
-- only names it when an entitlement was granted.
-- ============================================================

local REPO   = "Clqcks/ttk-dist"
local BRANCH = "main"
local API    = ""   -- empty = no key system yet

local function out(msg)
	local ok = pcall(warn, "[ttk] " .. tostring(msg))
	if not ok then print("[ttk] " .. tostring(msg)) end
end

local function fetch(url)
	local ok, body = pcall(game.HttpGet, game, url)
	if ok and type(body) == "string" and #body > 200 then return body end
	return nil, tostring(body)
end

local function firstOf(urls)
	for _, u in ipairs(urls) do
		local body, err = fetch(u)
		if body then return body, u end
	end
	return nil
end

local stamp = tostring(os.time())
local function mirrors(path)
	return {
		("https://raw.githubusercontent.com/%s/%s/%s?v=%s"):format(REPO, BRANCH, path, stamp),
		("https://cdn.jsdelivr.net/gh/%s@%s/%s?v=%s"):format(REPO, BRANCH, path, stamp),
	}
end

-- ------------------------------------------------------------
-- dev: skip the CDN entirely
-- ------------------------------------------------------------
local genv = (getgenv and getgenv()) or {}
if genv.TTK_DEV then
	local src = select(1, fetch("http://127.0.0.1:8000/ttk.lua"))
	if src then
		local chunk, err = loadstring(src)
		if not chunk then out("dev syntax error: " .. tostring(err)) return end
		pcall(chunk)
		return
	end
	out("dev server down, falling back to CDN")
end

-- ------------------------------------------------------------
-- manifest
-- ------------------------------------------------------------
local raw = firstOf(mirrors("manifest.json"))
if not raw then out("manifest unreachable") return end

local ok, manifest = pcall(function() return game:GetService("HttpService"):JSONDecode(raw) end)
if not ok or type(manifest) ~= "table" then out("manifest malformed") return end

out(("v%s tier=%s"):format(tostring(manifest.version), tostring(manifest.tier)))

-- ------------------------------------------------------------
-- entitlement (dormant until API is set)
-- ------------------------------------------------------------
local tier = "free"
if API ~= "" then
	local cached = genv.TTK_ENTITLEMENT
	if type(cached) == "table" and (cached.exp or 0) > os.time() then
		tier = cached.tier or "free"
	else
		local key = genv.TTK_KEY
		if type(key) == "string" and #key > 0 then
			local url = ("%s/v1/entitle?key=%s"):format(API, key)
			local body = select(1, fetch(url))
			if body then
				local okE, data = pcall(function() return game:GetService("HttpService"):JSONDecode(body) end)
				if okE and type(data) == "table" and data.valid then
					tier = data.tier or "free"
					genv.TTK_ENTITLEMENT = { tier = tier, exp = data.exp or (os.time() + 3600) }
					out("entitlement: " .. tier)
				else
					out("key rejected, running free")
				end
			end
		end
	end
end

-- ------------------------------------------------------------
-- bundle
-- ------------------------------------------------------------
local entry = (manifest.bundles or {})[tier] or manifest.bundles.free
if not entry then out("manifest has no bundle for tier " .. tier) return end

local src = firstOf(mirrors(entry.file))
if not src then out("bundle unreachable: " .. tostring(entry.file)) return end

if entry.sha256 and #entry.sha256 == 64 then
	local h = (crypt and crypt.hash) and crypt.hash(src) or nil
	if h and h:lower() ~= entry.sha256:lower() then
		out("hash mismatch - refusing to run")
		return
	end
end

local chunk, err = loadstring(src)
if not chunk then out("bundle syntax error: " .. tostring(err)) return end

genv.TTK_TIER = tier
genv.TTK_VERSION = manifest.version

local okRun, runErr = pcall(chunk)
if not okRun then out("runtime error: " .. tostring(runErr)) end
