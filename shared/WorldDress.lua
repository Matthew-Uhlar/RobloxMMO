--!strict
-- World dressing codec (ReplicatedStorage.AetherWorldDress; docs/DEPTH-CONTRACT.md §59).
-- The static world part budget (4,000) is spent on gameplay: colliders, prompt
-- hosts, node hosts, anchors, walkable surfaces and mesh slots. Purely
-- decorative primitives (shore ledges, tier cliff rocks, tree crowns, lamp
-- feet, stall awnings, flower disks, perch keels, horizon spires ...) are built
-- by world.server.lua as usual, marked with `dress()`, and folded once their
-- area is built: each becomes one record of its parent Model's "IsleDress"
-- string attribute and the server part is destroyed. dress.client.lua
-- (StarterPlayerScripts.IsleWorldDress) rebuilds them client-locally from the
-- records, so every client sees exactly the primitives (and forged meshes) it
-- saw before, at no server-part cost.
--
-- Rules (enforced by world.server.lua's fold, asserted by verify-dressing.luau):
--   * only class Part, Anchored, CanCollide false, no children (no prompt,
--     light, attachment, decal, gui), no tags, no attributes other than the
--     mesh-slot keys below, never a gather-node model, never a name another
--     system looks up;
--   * a ShapeOwnsModel host in the same Model first records the slot box its
--     siblings gave it (ShapeOwnBox / ShapeOwnOffset, in the host's upright
--     frame; forge.client.lua uses it), so its mesh keeps its size and seat.
--
-- Wire format (one string attribute per Model):
--   "1;" .. record .. ";" .. record ...
--   record = name,shape,material,color,transparency,flags,sx,sy,sz,px,py,pz,rx,ry,rz[,key=value ...]
--   shape B (block) | C (cylinder) | S (ball); color RRGGBB; flags: "n" no
--   cast shadow, "q" CanQuery off ("-" none); rotation = CFrame:ToEulerAnglesXYZ.
--   keys: s Shape, t Tint (RRGGBB), f ShapeFit, k ShapeScale, o ShapeOwnsModel (1).
-- Pure apart from build(), which needs the engine globals (Instance, Vector3,
-- CFrame, Color3, Enum).
local W: any = {}
W.ATTR = "IsleDress"          -- Model attribute holding the records
W.MARK = "IsleDressPart"      -- server-only marker on a part waiting to be folded
W.LOCAL = "IsleDressLocal"    -- set on every client-local rebuilt part
W.BUILT = "IsleDressBuilt"    -- local Model attribute: its records are rebuilt (terrain waits for it, QC L7)
W.MAX_CHARS = 50000           -- QC L10: an IsleDress value stays under this (asserted by the fold)
W.OWN_BOX, W.OWN_OFFSET = "ShapeOwnBox", "ShapeOwnOffset"
W.OWN_LIMIT = 40              -- = forge.client.lua OWN_LIMIT (asserted)
W.VERSION = "1"
W.SHAPE_CODE = {Block = "B", Cylinder = "C", Ball = "S"}
W.SHAPE_NAME = {B = "Block", C = "Cylinder", S = "Ball"}
W.KEYS = {s = "Shape", t = "Tint", f = "ShapeFit", k = "ShapeScale", o = "ShapeOwnsModel"}
W.KEY_OF = {}
for k, v in pairs(W.KEYS) do W.KEY_OF[v] = k end
-- Attributes a folded part may carry (the marker plus the mesh-slot keys).
W.ALLOWED_ATTRS = {IsleDressPart = true, Shape = true, Tint = true, ShapeFit = true, ShapeScale = true, ShapeOwnsModel = true}

-- Shortest decimal of x with `places` decimals (no trailing zeros, never "-0").
function W.num(x: number, places: number?): string
	local s = string.format("%." .. tostring(places or 4) .. "f", x)
	if string.find(s, ".", 1, true) then
		s = string.gsub(s, "0+$", "")
		s = string.gsub(s, "%.$", "")
	end
	if s == "-0" then s = "0" end
	return s
end
function W.hex(r: number, g: number, b: number): string
	local function c(v: number): number return math.clamp(math.floor(v * 255 + 0.5), 0, 255) end
	return string.format("%02X%02X%02X", c(r), c(g), c(b))
end
-- A name is safe on the wire when it has no separator characters.
function W.safeName(name: string): boolean
	return type(name) == "string" and #name > 0 and #name <= 60 and not string.find(name, "[,;=|]")
end

-- Encode one record table (the fields decode() returns).
function W.encodeRecord(r: any): string
	local flags = (if r.castShadow == false then "n" else "") .. (if r.canQuery == false then "q" else "")
	local out = {r.name, W.SHAPE_CODE[r.shape] or "B", r.material, r.color, W.num(r.transparency or 0, 3), if flags == "" then "-" else flags,
		W.num(r.size[1]), W.num(r.size[2]), W.num(r.size[3]),
		W.num(r.pos[1], 3), W.num(r.pos[2], 3), W.num(r.pos[3], 3),
		W.num(r.rot[1], 5), W.num(r.rot[2], 5), W.num(r.rot[3], 5)}
	local keys = {}
	for key in pairs(r.attrs or {}) do table.insert(keys, key) end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local short = W.KEY_OF[key]
		local v = r.attrs[key]
		if short then
			local text = if type(v) == "boolean" then (if v then "1" else "0") elseif type(v) == "number" then W.num(v, 4) else tostring(v)
			table.insert(out, short .. "=" .. text)
		end
	end
	return table.concat(out, ",")
end
function W.encode(records: {any}): string
	local list = {W.VERSION}
	for _, r in ipairs(records) do table.insert(list, W.encodeRecord(r)) end
	return table.concat(list, ";")
end
-- Append records to an existing attribute value (nil / "" = none yet).
function W.append(existing: string?, records: {any}): string
	if type(existing) ~= "string" or existing == "" then return W.encode(records) end
	local list = {existing}
	for _, r in ipairs(records) do table.insert(list, W.encodeRecord(r)) end
	return table.concat(list, ";")
end

-- Records of an attribute value, or {} for anything malformed (never errors).
-- record = {name, shape ("Block"|"Cylinder"|"Ball"), material (Enum name),
-- color (RRGGBB), transparency, castShadow, canQuery, size {x,y,z},
-- pos {x,y,z}, rot {rx,ry,rz}, attrs {Shape = ..., Tint = "RRGGBB", ...}}
function W.decode(text: any): {any}
	local out: {any} = {}
	if type(text) ~= "string" or #text < 2 then return out end
	local first = true
	for chunk in string.gmatch(text, "[^;]+") do
		if first then
			first = false
			if chunk ~= W.VERSION then return {} end
		else
			local f = {}
			for field in string.gmatch(chunk, "[^,]+") do table.insert(f, field) end
			if #f >= 15 and W.SHAPE_NAME[f[2]] and string.match(f[4], "^%x%x%x%x%x%x$") then
				local nums: {[number]: number} = {}
				local ok = true
				for i = 5, 15 do
					if i ~= 6 then
						local v = tonumber(f[i])
						if not v or v ~= v or v == math.huge or v == -math.huge then ok = false break end
						nums[i] = v
					end
				end
				if ok then
					local r: any = {name = f[1], shape = W.SHAPE_NAME[f[2]], material = f[3], color = f[4], transparency = nums[5],
						castShadow = not string.find(f[6], "n", 1, true), canQuery = not string.find(f[6], "q", 1, true),
						size = {nums[7], nums[8], nums[9]}, pos = {nums[10], nums[11], nums[12]}, rot = {nums[13], nums[14], nums[15]}, attrs = {}}
					for i = 16, #f do
						local short, value = string.match(f[i], "^(%a)=(.+)$")
						local key = short and W.KEYS[short]
						if key == "ShapeOwnsModel" then r.attrs[key] = value == "1"
						elseif key == "ShapeScale" then r.attrs[key] = tonumber(value)
						elseif key then r.attrs[key] = value end
					end
					table.insert(out, r)
				end
			end
		end
	end
	return out
end

-- Slot box a ShapeOwnsModel host would compute from `siblings` (the forge's
-- slotBox, mirrored exactly): {centre, size} in the host's upright frame,
-- as plain {x, y, z} triples. `host` / siblings: {cframe = CFrame, size =
-- Vector3, cylinder = bool}; CFrame math only (engine or Lune datatypes).
function W.ownBox(host: any, siblings: {any}): ({number}, {number})
	local frame, size = host.cframe, host.size
	if host.cylinder then
		frame = frame * CFrame.Angles(0, 0, -math.pi / 2)
		size = Vector3.new(size.Y, size.X, size.Z)
	end
	local lo = {-size.X / 2, -size.Y / 2, -size.Z / 2}
	local hi = {size.X / 2, size.Y / 2, size.Z / 2}
	for _, other in ipairs(siblings) do
		local rel = frame:ToObjectSpace(other.cframe)
		local h = other.size / 2
		local r, u, l = rel.RightVector, rel.UpVector, rel.LookVector
		local reach = {
			math.abs(r.X) * h.X + math.abs(u.X) * h.Y + math.abs(l.X) * h.Z,
			math.abs(r.Y) * h.X + math.abs(u.Y) * h.Y + math.abs(l.Y) * h.Z,
			math.abs(r.Z) * h.X + math.abs(u.Z) * h.Y + math.abs(l.Z) * h.Z}
		local p = {rel.Position.X, rel.Position.Y, rel.Position.Z}
		for i = 1, 3 do
			lo[i] = math.min(lo[i], p[i] - reach[i])
			hi[i] = math.max(hi[i], p[i] + reach[i])
		end
	end
	return {(lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, (lo[3] + hi[3]) / 2}, {hi[1] - lo[1], hi[2] - lo[2], hi[3] - lo[3]}
end

-- Would the forge hide this part under a ShapeOwnsModel host of its Model?
-- (forge.client.lua ownedSiblings: no Shape, visible, not Neon.)
function W.ownedSibling(r: any): boolean
	return r.attrs.Shape == nil and (r.transparency or 0) < 1 and r.material ~= "Neon"
end

-- Client: rebuild records as local parts in `model`. Returns {part, record}
-- pairs for the records that built (QC L4: a failed record is skipped, so
-- callers never pair a part with the wrong record). Each part carries
-- IsleDressLocal. Needs the engine globals.
function W.build(model: any, records: {any}): {any}
	local built: {any} = {}
	for _, r in ipairs(records) do
		local ok, p = pcall(function()
			local p = Instance.new("Part")
			p.Name = r.name
			p.Anchored = true
			p.Shape = (Enum.PartType :: any)[r.shape]
			p.Size = Vector3.new(r.size[1], r.size[2], r.size[3])
			p.CFrame = CFrame.new(r.pos[1], r.pos[2], r.pos[3]) * CFrame.fromEulerAnglesXYZ(r.rot[1], r.rot[2], r.rot[3])
			p.Color = Color3.fromHex(r.color)
			p.Material = (Enum.Material :: any)[r.material]
			p.Transparency = r.transparency
			p.CastShadow = r.castShadow
			p.CanCollide, p.CanTouch, p.CanQuery = false, false, r.canQuery
			p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
			for key, value in pairs(r.attrs) do
				if key == "Tint" then p:SetAttribute(key, Color3.fromHex(value)) else p:SetAttribute(key, value) end
			end
			p:SetAttribute(W.LOCAL, true)
			p.Parent = model
			return p
		end)
		if ok and p then table.insert(built, {part = p, record = r}) end
	end
	return built
end
-- QC L6: the records appended since `old` (both attribute values), or nil
-- when `new` is not `old` plus records (the caller then rebuilds the Model).
function W.appended(old: any, new: any): {any}?
	if type(old) ~= "string" or type(new) ~= "string" or #old < 2 or #new <= #old then return nil end
	if string.sub(new, 1, #old) ~= old or string.sub(new, #old + 1, #old + 1) ~= ";" then return nil end
	return W.decode(W.VERSION .. string.sub(new, #old + 1))
end

return W
