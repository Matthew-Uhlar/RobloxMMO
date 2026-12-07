-- §65 Clipping detector (library for verify-clipping.luau and tools/clip-report.luau).
--
-- Turns the built world AS A CLIENT SEES IT (tools/world-harness.luau W.client():
-- server parts + folded IsleDress records rebuilt locally) plus the forged
-- meshes (forge.client.lua `describe` = the exact MeshPart box the forge would
-- place, from the catalog fit boxes) plus the terrain dressing (shared/TerrainArt
-- T.plan, placed as terrain.client.lua's frameFor does) into "bodies": each body
-- is a few oriented boxes (OBBs). A forged mesh is cut into horizontal bands
-- (`BANDS`) and each band is the tight box of the mesh triangles clipped to it,
-- so a tree is a thin trunk box under a wide canopy box, not one big box.
--
-- Detectors (each returns findings {kind, severity, at = {x, y, z}, island, a, b, depth, note}):
--   overlaps      (a) two bodies of different groups interpenetrating beyond the
--                     pair tolerance (props / rocks / trees / signs / decor inside
--                     buildings; trees through roofs).
--   walkways      (b) visible or colliding geometry inside a walkable volume (paths,
--                     plazas, courts, ramps, bridge / pier decks, steps, doorways
--                     under a lintel), 0.4 studs in from the edges, 0.15..5.5 up.
--   support       (c) floating (no support within tolerance under any of five
--                     footprint samples) and sinking (buried deeper than the kind
--                     allows under the centre).
--   stands        (d) NPC bodies embedded in colliders / geometry, NPC feet off the
--                     ground, prompts / waypoints with no standable spot in range.
--   (e) creatures, (f) outfits / held items and (g) HUD overlaps live in
--   verify-clipping.luau (they need the combat / NPC / UI harnesses).
--
-- Everything is deterministic: bodies and findings are sorted, so the report
-- diff only moves when the world does.
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame

local C = {}

------------------------------------------------------------------------------
-- Tolerances (studs) and the allowlist. Documented in contract §65.
------------------------------------------------------------------------------
C.BANDS = 4
-- (a) pair tolerance: the larger of the two classes' entries.
C.OVERLAP_TOL = {prop = 0.3, rock = 0.8, tree = 0.6, plant = 0.5, building = 0.35, sign = 0.25, statue = 0.3, station = 0.3,
	lamp = 0.25, stall = 0.3, crop = 0.6, ore = 0.6, node = 0.6, terrainTree = 0.8, terrainRock = 0.9, agility = 0.4, float = 0.4}
-- Severity by penetration depth (studs).
C.SEVERITY = {high = 1.5, medium = 0.6}
-- (b) walkable volumes.
C.WALK_INSET, C.WALK_FLOOR, C.WALK_HEADROOM, C.WALK_TOL = 0.4, 0.15, 5.5, 0.3
-- (c) support.
C.FLOAT_TOL = 0.35
C.CONTACT = 0.06 -- bodies closer than this touch (a roof resting on its walls is held)
C.BURY = {prop = {0.25, 0.15}, rock = {0.6, 0.55}, tree = {1.2, 0.3}, plant = {0.5, 0.4}, building = {0.6, 0.1}, statue = {0.4, 0.15},
	station = {0.35, 0.2}, lamp = {0.5, 0.2}, stall = {0.4, 0.2}, crop = {0.6, 0.5}, ore = {0.8, 0.6}, node = {0.8, 0.6}, sign = {1.0, 0.3}}
-- (d) stands.
C.NPC_TOL, C.NPC_FEET = 0.25, 0.45
C.PROMPT_RANGE = 10
-- (e) creatures: limb vs limb (rig units) and hitbox vs walls (studs).
C.RIG_SELF_TOL, C.CREATURE_TOL = 0.3, 0.5

-- Walkable surfaces by part name (a walkway's volume is its top face).
C.WALK_NAMES = {Path = true, Ramp = true, ["Continuous bridge deck"] = true, ["Rope bridge deck"] = true, ["Pier deck"] = true,
	["Galley boardwalk"] = true, ["Harbor plaza"] = true, ["Plaza ring"] = true, ["Compass court"] = true,
	["Guild court"] = true, ["Terrace court"] = true, ["Council step"] = true, ["Raid portal step"] = true, ["Altar step"] = true,
	["Hall floor"] = true, ["Lodge floor"] = true}
C.WALK_SHAPES = {SkyDock = true, FishingPier = true}
-- Corridors: the walkways whose whole volume must stay clear (open plazas,
-- courts, floors and steps are walk surfaces that hold furniture by design).
C.CORRIDOR_NAMES = {Path = true, Ramp = true, ["Continuous bridge deck"] = true, ["Rope bridge deck"] = true, ["Pier deck"] = true,
	["Galley boardwalk"] = true}
-- Report scope: harness stand-ins are not world content.
C.SKIP_ISLANDS = {CrewHaven_test = true}
-- Ground: island bodies, terraces and beds (support, never "props").
C.GROUND_NAMES = {Meadow = true, ["Upper meadow"] = true, ["Floating foundation"] = true, ["Island underside"] = true, ["Tier cliff"] = true,
	["Pond bank"] = true, ["Pond bed"] = true, ["Pool bed"] = true, Lagoon = true, ["Lagoon deep"] = true, ["Grassy hillock"] = true,
	["Plot soil"] = true, ["Soil bed"] = true, ["Herb bed"] = true, ["Bed border"] = true, ["Cavern wall"] = true, ["Monument plinth"] = true,
	["Cavern roof"] = true}
C.WATER_NAMES = {["Pond water"] = true, ["Fishing water"] = true, Ripple = true, ["Lagoon spray"] = true, ["Lily pad"] = true}
C.MESH_CLASS = {building = "building", tree = "tree", rock = "rock", plant = "plant", crop = "crop", prop = "prop", statue = "statue",
	station = "station", stall = "stall", sign = "sign", tower = "statue", trap = "prop", ore = "ore", node = "node", lamp = "lamp",
	pier = "walk", agility = "agility", ship = "float", warp = "float", bridge = "walk", water = "water"}

-- Explicit allowlist of intentional overlaps / hovering. Each entry is a rule and
-- the reason it is intended; a finding matching a rule is counted as "allowed"
-- (listed in the JSON with the rule id, never in the markdown tables).
-- Fields: kind (finding kind or "*"); a / b = plain substrings (";" separates
-- alternatives) of a body's label "name|shape|class|src|island", either body
-- order; a rule without b matches when either body (or the lone body) matches a;
-- reason.
C.ALLOW = {
	{id = "rock-cluster", kind = "overlap", a = "|rock|;|terrainRock|", b = "|rock|;|terrainRock|", reason = "boulders, outcrops and cliff rocks are authored as nestled clusters"},
	{id = "canopy-merge", kind = "overlap", a = "|tree|;|terrainTree|", b = "|tree|;|terrainTree|;|plant|", reason = "neighbouring canopies interleave (a trunk inside another trunk band still reports)"},
	{id = "roots-into-ground", kind = "sink", a = "|tree|", reason = "tree roots and trunk flares are sunk into the meadow on purpose"},
	{id = "rocks-bedded", kind = "sink", a = "|rock|", reason = "rocks are bedded into the ground (only deeper than the class limit reports at all)"},
	{id = "nodes-bedded", kind = "sink", a = "|ore|;|node|", reason = "ore veins and gather nodes grow out of the ground"},
	{id = "hanging-light", kind = "float", a = "antern", reason = "lanterns hang from posts, hooks and bridges"},
	{id = "drifting", kind = "*", a = "Drift;Distant", reason = "drifting spires / stones / shards and horizon dressing hover by design"},
	{id = "clouds", kind = "*", a = "loud", reason = "storm clouds are soft volumes that wrap spires"},
	{id = "floating-crystal", kind = "float", a = "rystal", reason = "beacon / pylon / crown crystals hover over their bases"},
	{id = "banners", kind = "float", a = "anner;ennant;Flag", reason = "banners and pennants hang from poles and beams"},
	{id = "lines", kind = "float", a = "ope;ine|;able|;Zip;Net;net|", reason = "ropes, lines, cables and nets span between posts"},
	{id = "agility", kind = "*", a = "|agility|", reason = "agility courses are floating perches, beams and holds by design"},
	{id = "floaters", kind = "*", a = "|float|", reason = "airships, warp crystals and vents hover by design"},
	{id = "sky-landmarks", kind = "float", a = "|Skyways", reason = "§51 chart landmarks (reefs, wrecks, buoys) drift in open sky"},
	{id = "fx-bits", kind = "*", a = "Bobber;Swarm;Mote;mote;Sigil;Orb", reason = "bobbers, swarms, motes and floating sigils"},
	{id = "mounted", kind = "float", a = "orch;conce;Brazier;Bell;Chime;Hook;Plaque;Board;board;Awning;awning;canvas;intel;rieze;Ridge beam;roof;Roof", reason = "wall / post / column mounted fixtures and roofs carried by their walls"},
	{id = "perches", kind = "float", a = "erch;Hold;edge", reason = "perches, holds and ledges cantilever from cliffs"},
	{id = "spans", kind = "float", a = "ridge;Span;span;Arch|;Beam;Rail;rail", reason = "bridges, arches and beams are supported at their ends"},
	{id = "rim-dressing", kind = "*", a = "Shore ledge|;Cliff rock|;Perch keel|;Ledge wall|", reason = "rim dressing is set into and hangs off the cliff lip (§54 / §59)"},
	{id = "shattered-crown", kind = "*", a = "Circlet fragment|;Crown spire|", reason = "the Shattered Crown sculpture is a broken circlet hovering over its dais"},
	{id = "emblems", kind = "float", a = "|sculpture|", reason = "AetherSculpture shop emblems hover over their stalls"},
	{id = "stepping-stones", kind = "*", a = "Stepping stone|;Updraft hold|;Altar keystone|", reason = "agility stepping stones / holds and floating altar keystones"},
	{id = "cave-roof", kind = "*", a = "crag|;Roof crag|;Stalactite|", reason = "cave crags and stalactites grow out of the cavern roof"},
	{id = "stall-dressing", kind = "overlap", a = "Counter top|;Wares|;Striped canvas|;Awning", reason = "stall tops, wares and awnings sit on their counters"},
	{id = "signs-on-posts", kind = "overlap", a = "|sign|", b = "ost|;ole|;all|;|building|", reason = "signboards are fixed to posts, poles and walls"},
	{id = "lamp-on-post", kind = "overlap", a = "|lamp|;antern|", b = "ost|;ier|;ail|;|building|;all|", reason = "lamps mounted on posts and walls"},
	{id = "nodes-in-rock", kind = "overlap", a = "|ore|;|node|", b = "|rock|;|terrainRock|", reason = "ore and crystal nodes grow out of rock outcrops"},
	{id = "wraps", kind = "*", a = "band|;Band|;strap|;Strap|;hoop|;Hoop|;trim|;Trim|", reason = "iron bands, straps, hoops and trims wrap the chest or barrel they bind"},
	{id = "crops-in-beds", kind = "overlap", a = "|crop|;|plant|", b = "|plant|;|crop|", reason = "crop rows and herb tufts fill their beds"},
}

------------------------------------------------------------------------------
-- Oriented boxes.
------------------------------------------------------------------------------
-- box = {c, x, y, z (unit axes), h (half extents), lo, hi (world AABB)}
function C.box(cf: CFrame, size: Vector3)
	local h = size / 2
	local x, y, z = cf.RightVector, cf.UpVector, -cf.LookVector
	local ext = Vector3.new(
		math.abs(x.X) * h.X + math.abs(y.X) * h.Y + math.abs(z.X) * h.Z,
		math.abs(x.Y) * h.X + math.abs(y.Y) * h.Y + math.abs(z.Y) * h.Z,
		math.abs(x.Z) * h.X + math.abs(y.Z) * h.Y + math.abs(z.Z) * h.Z)
	local c = cf.Position
	return {c = c, x = x, y = y, z = z, h = h, lo = c - ext, hi = c + ext}
end
local function aabbOverlap(a, b, pad)
	pad = pad or 0
	return a.lo.X <= b.hi.X + pad and b.lo.X <= a.hi.X + pad and a.lo.Y <= b.hi.Y + pad and b.lo.Y <= a.hi.Y + pad
		and a.lo.Z <= b.hi.Z + pad and b.lo.Z <= a.hi.Z + pad
end
C.aabbOverlap = aabbOverlap
-- Penetration depth of two OBBs (separating-axis theorem): the smallest overlap
-- over the 15 candidate axes, 0 when they are apart.
function C.depth(A, B): number
	if not aabbOverlap(A, B) then return 0 end
	local T = B.c - A.c
	local ax, bx = {A.x, A.y, A.z}, {B.x, B.y, B.z}
	local ah, bh = {A.h.X, A.h.Y, A.h.Z}, {B.h.X, B.h.Y, B.h.Z}
	local best = math.huge
	local function test(L: Vector3): boolean
		local m = L.Magnitude
		if m < 1e-6 then return true end
		L = L / m
		local ra = ah[1] * math.abs(ax[1]:Dot(L)) + ah[2] * math.abs(ax[2]:Dot(L)) + ah[3] * math.abs(ax[3]:Dot(L))
		local rb = bh[1] * math.abs(bx[1]:Dot(L)) + bh[2] * math.abs(bx[2]:Dot(L)) + bh[3] * math.abs(bx[3]:Dot(L))
		local d = ra + rb - math.abs(T:Dot(L))
		if d <= 0 then return false end
		if d < best then best = d end
		return true
	end
	for i = 1, 3 do if not test(ax[i]) then return 0 end end
	for i = 1, 3 do if not test(bx[i]) then return 0 end end
	for i = 1, 3 do
		for j = 1, 3 do if not test(ax[i]:Cross(bx[j])) then return 0 end end
	end
	return best
end
-- A box grown by `pad` on every side.
function C.grow(B, pad: number)
	local ext = (B.hi - B.c) + Vector3.one * pad
	return {c = B.c, x = B.x, y = B.y, z = B.z, h = B.h + Vector3.one * pad, lo = B.c - ext, hi = B.c + ext}
end
-- Deepest penetration between two bodies (their box lists).
function C.bodyDepth(a, b): number
	if not aabbOverlap(a, b) then return 0 end
	local best = 0
	for _, p in ipairs(a.boxes) do
		for _, q in ipairs(b.boxes) do
			local d = C.depth(p, q)
			if d > best then best = d end
		end
	end
	return best
end
-- Is a point inside a box (with a margin)?
function C.inside(B, p: Vector3, margin: number?): boolean
	local m = margin or 0
	local d = p - B.c
	return math.abs(d:Dot(B.x)) <= B.h.X - m and math.abs(d:Dot(B.y)) <= B.h.Y - m and math.abs(d:Dot(B.z)) <= B.h.Z - m
end
-- Highest point of a box's surface on the vertical line through (x, z), or nil.
-- (Slab clip of the line against the box.)
function C.topAt(B, x: number, z: number): number?
	local o = Vector3.new(x, 0, z) - B.c
	local tmin, tmax = -math.huge, math.huge
	for _, k in ipairs({{B.x, B.h.X}, {B.y, B.h.Y}, {B.z, B.h.Z}}) do
		local axis, half = k[1], k[2]
		local po, dv = o:Dot(axis), axis.Y -- the line is o + t * (0, 1, 0)
		if math.abs(dv) < 1e-9 then
			if math.abs(po) > half then return nil end
		else
			local t1, t2 = (-half - po) / dv, (half - po) / dv
			if t1 > t2 then t1, t2 = t2, t1 end
			tmin, tmax = math.max(tmin, t1), math.min(tmax, t2)
			if tmin > tmax then return nil end
		end
	end
	return tmax
end
-- Does the segment p0 -> p1 pass through the box (shrunk by `shrink`)?
function C.segmentHits(B, p0: Vector3, p1: Vector3, shrink: number?): boolean
	local s = shrink or 0
	local o, dir = p0 - B.c, p1 - p0
	local tmin, tmax = 0, 1
	for _, k in ipairs({{B.x, B.h.X}, {B.y, B.h.Y}, {B.z, B.h.Z}}) do
		local axis, half = k[1], k[2] - s
		if half <= 0 then return false end
		local po, dv = o:Dot(axis), dir:Dot(axis)
		if math.abs(dv) < 1e-9 then
			if math.abs(po) > half then return false end
		else
			local t1, t2 = (-half - po) / dv, (half - po) / dv
			if t1 > t2 then t1, t2 = t2, t1 end
			tmin, tmax = math.max(tmin, t1), math.min(tmax, t2)
			if tmin > tmax then return false end
		end
	end
	return true
end

------------------------------------------------------------------------------
-- Mesh bands: per shape, BANDS horizontal slices of the triangles, each the
-- tight local box {lo, hi} of the triangle pieces inside it.
------------------------------------------------------------------------------
local bandCache = {}
function C.bands(data, n: number?)
	n = n or C.BANDS
	local cached = bandCache[data]
	if cached and cached.n == n then return cached.list, cached.lo, cached.hi end
	local verts, faces = data.vertices, data.faces
	local lo, hi = {math.huge, math.huge, math.huge}, {-math.huge, -math.huge, -math.huge}
	for _, v in ipairs(verts) do
		for k = 1, 3 do lo[k] = math.min(lo[k], v[k]); hi[k] = math.max(hi[k], v[k]) end
	end
	local y0, step = lo[2], (hi[2] - lo[2]) / n
	local boxes = {}
	for i = 1, n do boxes[i] = {{math.huge, math.huge, math.huge}, {-math.huge, -math.huge, -math.huge}} end
	local function grow(i, p)
		local b = boxes[i]
		for k = 1, 3 do b[1][k] = math.min(b[1][k], p[k]); b[2][k] = math.max(b[2][k], p[k]) end
	end
	local function bandOf(y)
		if step <= 0 then return 1 end
		return math.clamp(math.floor((y - y0) / step) + 1, 1, n)
	end
	for _, f in ipairs(faces) do
		local tri = {verts[f[1]], verts[f[2]], verts[f[3]]}
		local fy0 = math.min(tri[1][2], tri[2][2], tri[3][2])
		local fy1 = math.max(tri[1][2], tri[2][2], tri[3][2])
		for i = bandOf(fy0), bandOf(fy1) do
			local b0, b1 = y0 + (i - 1) * step, y0 + i * step
			for _, p in ipairs(tri) do if p[2] >= b0 - 1e-9 and p[2] <= b1 + 1e-9 then grow(i, p) end end
			for e = 1, 3 do
				local p, q = tri[e], tri[e % 3 + 1]
				for _, y in ipairs({b0, b1}) do
					if (p[2] - y) * (q[2] - y) < 0 then
						local t = (y - p[2]) / (q[2] - p[2])
						grow(i, {p[1] + (q[1] - p[1]) * t, y, p[3] + (q[3] - p[3]) * t})
					end
				end
			end
		end
	end
	local list = {}
	for _, b in ipairs(boxes) do
		if b[1][1] <= b[2][1] then
			table.insert(list, {lo = Vector3.new(b[1][1], b[1][2], b[1][3]), hi = Vector3.new(b[2][1], b[2][2], b[2][3])})
		end
	end
	local vlo, vhi = Vector3.new(lo[1], lo[2], lo[3]), Vector3.new(hi[1], hi[2], hi[3])
	bandCache[data] = {n = n, list = list, lo = vlo, hi = vhi}
	return list, vlo, vhi
end
-- World boxes of a mesh whose local vertex v sits at frame * (v * k + offset).
function C.meshBoxes(data, frame: CFrame, k: Vector3, offset: Vector3?)
	local list = C.bands(data)
	local out = {}
	offset = offset or Vector3.zero
	for _, b in ipairs(list) do
		local lo, hi = b.lo * k + offset, b.hi * k + offset
		local mn, mx = lo:Min(hi), lo:Max(hi)
		table.insert(out, C.box(frame * CFrame.new((mn + mx) / 2), (mx - mn):Max(Vector3.one * 0.02)))
	end
	return out
end
-- The forge's MeshPart for a describe() result {size, cframe}: vertex v sits at
-- cframe * ((v - centre) * size / extent).
function C.forgedBoxes(data, d)
	local _, lo, hi = C.bands(data)
	local extent = (hi - lo):Max(Vector3.one * 0.01)
	local centre = (lo + hi) / 2
	local k = d.size / extent
	return C.meshBoxes(data, d.cframe, k, -centre * k)
end
-- A primitive part: blocks are themselves; balls / cylinders the box of equal
-- cross-section (0.82 r / 0.886 r half extents) so contact is not overstated.
function C.partBoxes(p)
	local size = p.Size
	local shape = p.Shape
	if shape == roblox.Enum.PartType.Ball then
		local r = math.min(size.X, size.Y, size.Z) / 2
		return {C.box(p.CFrame, Vector3.one * r * 1.64)}
	elseif shape == roblox.Enum.PartType.Cylinder then
		local r = math.min(size.Y, size.Z) / 2
		return {C.box(p.CFrame, Vector3.new(size.X, r * 1.772, r * 1.772))}
	end
	return {C.box(p.CFrame, size)}
end
local function finish(body)
	local lo, hi = Vector3.new(math.huge, math.huge, math.huge), Vector3.new(-math.huge, -math.huge, -math.huge)
	for _, b in ipairs(body.boxes) do lo, hi = lo:Min(b.lo), hi:Max(b.hi) end
	body.lo, body.hi = lo, hi
	return body
end
C.finish = finish

------------------------------------------------------------------------------
-- Spatial hash over the XZ plane.
------------------------------------------------------------------------------
local CELL = 16
function C.grid(bodies)
	local cells = {}
	for i, b in ipairs(bodies) do
		for gx = math.floor(b.lo.X / CELL), math.floor(b.hi.X / CELL) do
			for gz = math.floor(b.lo.Z / CELL), math.floor(b.hi.Z / CELL) do
				local key = gx * 65536 + gz
				local list = cells[key]
				if not list then list = {}; cells[key] = list end
				table.insert(list, i)
			end
		end
	end
	local G = {cells = cells, bodies = bodies}
	-- Bodies whose AABB touches [lo, hi] (each once, ascending index).
	function G.query(lo: Vector3, hi: Vector3)
		local seen, out = {}, {}
		for gx = math.floor(lo.X / CELL), math.floor(hi.X / CELL) do
			for gz = math.floor(lo.Z / CELL), math.floor(hi.Z / CELL) do
				for _, i in ipairs(cells[gx * 65536 + gz] or {}) do
					if not seen[i] then
						seen[i] = true
						local b = bodies[i]
						if b.lo.X <= hi.X and b.hi.X >= lo.X and b.lo.Y <= hi.Y and b.hi.Y >= lo.Y and b.lo.Z <= hi.Z and b.hi.Z >= lo.Z then
							table.insert(out, i)
						end
					end
				end
			end
		end
		table.sort(out)
		return out
	end
	return G
end

------------------------------------------------------------------------------
-- Collecting bodies from the client view.
------------------------------------------------------------------------------
-- deps = {world (Instance), describe(part) -> forge layout or nil, catalogs =
-- {World, Props}, terrain = {T, TerrainCatalog, islands = {model...}, Data}}
local function islandOf(inst)
	local node = inst
	while node and node.Parent do
		local parent = node.Parent
		if parent.Name == "Islands" or parent.Name == "AetherIsles" then return node end
		node = parent
	end
	return nil
end
C.islandOf = islandOf
-- The assembly a part belongs to: the highest Model below its island with at
-- most 30 parts and no ground in it (a stall, a hall, a tree, a lamp post).
local partCount = setmetatable({}, {__mode = "k"})
local function countOf(model)
	local n = partCount[model]
	if n then return n end
	n = 0
	local ground = false
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			n += 1
			if C.GROUND_NAMES[d.Name] then ground = true end
		end
	end
	if ground then n = math.huge end
	partCount[model] = n
	return n
end
function C.groupOf(part)
	local island = islandOf(part)
	-- A small archipelago model that is not an island (a drifting spire) is one assembly.
	if island and not island:FindFirstChild("Meadow") and countOf(island) <= 30 then return island end
	local best = part
	local node = part.Parent
	while node and node ~= island and node.Parent do
		if node:IsA("Model") and countOf(node) <= 120 then best = node end
		node = node.Parent
	end
	return best
end
-- Class of a body from its name, material and forged kind.
function C.classOf(part, meshKind: string?): string
	local name = part.Name
	if string.sub(name, 1, 7) == "Anchor_" then return "marker" end
	if C.WATER_NAMES[name] or part.Material == roblox.Enum.Material.Water then return "water" end
	if part.Material == roblox.Enum.Material.Neon or part.Material == roblox.Enum.Material.ForceField then return "fx" end
	if C.GROUND_NAMES[name] then return "ground" end
	local shape = part:GetAttribute("Shape")
	if type(shape) == "string" and string.sub(shape, 1, 6) == "Island" then return "hull" end
	if C.WALK_NAMES[name] or (type(shape) == "string" and C.WALK_SHAPES[shape]) then return "walk" end
	local lower = string.lower(name)
	if meshKind then
		local cls = C.MESH_CLASS[meshKind] or "prop"
		if cls == "prop" and (string.find(lower, "pine") or string.find(lower, "tree")) then cls = "tree" end
		return cls
	end
	local s = part.Size
	if math.min(s.X, s.Y, s.Z) < 0.35 and s.Y < 0.35 and part.CanCollide == false then return "decal" end
	if string.find(lower, "rock") or string.find(lower, "boulder") or string.find(lower, "stone") or string.find(lower, "crag") then return "rock" end
	if string.find(lower, "canopy") or string.find(lower, "trunk") or string.find(lower, "pine") or string.find(lower, "bough") or string.find(lower, "frond") then return "tree" end
	return "prop"
end
local function label(body) return body.name .. "|" .. (body.shape or "") .. "|" .. body.class .. "|" .. (body.src or "") .. "|" .. (body.island or "") end
C.label = label

local SOLIDISH_EARLY = {prop = true, rock = true, tree = true, plant = true, statue = true, sign = true, lamp = true}
function C.collect(deps)
	local bodies = {}
	local hidden = {} -- parts the forge hides locally once its mesh stands
	local world = deps.world
	local parts = {}
	for _, d in ipairs(world:GetDescendants()) do
		if d:IsA("BasePart") then
			local island = islandOf(d)
			if not (island and C.SKIP_ISLANDS[island.Name]) then table.insert(parts, d) end
		end
	end
	local layouts = {}
	for _, p in ipairs(parts) do
		local shape = p:GetAttribute("Shape")
		if type(shape) == "string" then
			local legacy = p:GetAttribute("SculptureScale") ~= nil and p:GetAttribute("ShapeScale") == nil
			if legacy then
				local data = deps.catalogs.Props.shapes[shape]
				if data then layouts[p] = {legacy = true, data = data, shape = shape} end
			else
				local d = deps.describe(p)
				if d then
					local data = deps.catalogs.World.shapes[d.shape] or deps.catalogs.Props.shapes[d.shape]
					if data then
						layouts[p] = {d = d, data = data, shape = d.shape}
						hidden[p] = true
						for _, s in ipairs(d.siblings or {}) do hidden[s] = true end
					end
				end
			end
		end
	end
	for _, p in ipairs(parts) do
		local lay = layouts[p]
		local island = islandOf(p)
		local body = {name = p.Name, part = p, island = island and island.Name or "(world)", group = C.groupOf(p),
			solid = p.CanCollide, src = "part", boxes = nil}
		if lay and lay.legacy then
			local scale = p:GetAttribute("SculptureScale")
			body.src, body.shape, body.class = "sculpture", lay.shape, C.classOf(p, "prop")
			body.boxes = C.meshBoxes(lay.data, p.CFrame, Vector3.one * (if type(scale) == "number" then scale else 1))
			body.visible = true
		elseif lay then
			body.src, body.shape, body.class = "mesh", lay.shape, C.classOf(p, lay.d.kind or lay.data.kind)
			body.boxes = C.forgedBoxes(lay.data, lay.d)
			body.visible = true
			body.meshKind = lay.d.kind or lay.data.kind
			-- The host stays the collider: keep its own box for (b) / (d).
			if p.CanCollide then
				table.insert(bodies, finish({name = p.Name, part = p, island = body.island, group = body.group, solid = true, src = "collider",
					class = "collider", visible = false, boxes = C.partBoxes(p)}))
			end
		else
			body.class = C.classOf(p, nil)
			body.boxes = C.partBoxes(p)
			body.visible = p.Transparency < 0.95 and not hidden[p]
			if not body.visible then body.class = if p.CanCollide and body.class ~= "marker" then "collider" else "marker" end
			if hidden[p] and p.CanCollide then body.class = "collider" end
		end
		table.insert(bodies, finish(body))
	end
	-- Terrain dressing (trees, rocks, cliff pieces, satellites; not ground clutter).
	if deps.terrain then
		local T, Cat = deps.terrain.T, deps.terrain.Catalog
		for _, model in ipairs(deps.terrain.islands) do
			if C.SKIP_ISLANDS[model.Name] then continue end
			local desc = T.collect(model, deps.terrain.Data.Island.ProtectedCircles)
			if desc then
				for _, item in ipairs(T.plan(desc)) do
					if item.class == "tree" or item.class == "rock" or item.class == "satellite" or item.class == "cliff" then
						local data = Cat.shapes[item.shape]
						if data then
							local base
							if item.class == "cliff" then
								local x, y, z = T.cliffPosition(item, true, T.Budgets.High.hullLevels)
								local pos = Vector3.new(x, y, z)
								base = CFrame.lookAt(pos, pos + Vector3.new(item.out[1], 0, item.out[2]))
							else
								local y = if item.class == "satellite" then item.flatY else item.y
								base = CFrame.new(item.x, y, item.z) * CFrame.Angles(0, item.yaw, 0)
							end
							local cls = if item.class == "tree" then "terrainTree" elseif item.class == "rock" then "terrainRock" else "terrainCliff"
							table.insert(bodies, finish({name = "Terrain " .. item.shape, shape = item.shape, part = nil, island = model.Name,
								group = item, solid = false, src = "terrain", class = cls, visible = true, item = item,
								boxes = C.meshBoxes(data, base, Vector3.one * item.scale)}))
						end
					end
				end
			end
		end
	end
	-- Underside dressing (keel rocks, hull strata, shore ledges under the rim)
	-- composes the island's hull: it is never a "prop" that can clip.
	local tops = {}
	for _, b in ipairs(bodies) do
		if b.part and b.name == "Meadow" and b.part.Parent and islandOf(b.part) == b.part.Parent then
			tops[b.island] = b.part.CFrame.Position.Y + b.part.Size.X / 2
		end
	end
	for _, b in ipairs(bodies) do
		local top = tops[b.island]
		if top and b.src ~= "terrain" and SOLIDISH_EARLY[b.class] and b.hi.Y < top - 1.0 then b.class = "hull" end
	end
	for i, b in ipairs(bodies) do b.id = i end
	return bodies
end

------------------------------------------------------------------------------
-- The production forge (forge.client.lua) loaded headless over a world, only to
-- read describe(part): the exact MeshPart box it would place (fit box, slot
-- box, ShapeScale / ShapeFit / owner boxes / along axes). Its AssetService
-- refuses meshes, so nothing is forged or hidden by the load itself.
------------------------------------------------------------------------------
function C.loadForge(world, World, Props)
	local fs = require("@lune/fs")
	local luau = require("@lune/luau")
	local attrs = {}
	local function service()
		return {WaitForChild = function(_, name) return if name == "AetherWorldArt" then "world" elseif name == "AetherArt" then "props" else nil end,
			SetAttribute = function(_, k, v) attrs[k] = v end, GetAttribute = function(_, k) return attrs[k] end,
			FindFirstChild = function() return nil end}
	end
	local refuse = {CreateEditableMesh = function() error("headless: no meshes") end, CreateMeshPartAsync = function() error("headless: no meshes") end}
	local services = {AssetService = refuse, ReplicatedStorage = service(), Players = {LocalPlayer = {Character = nil}},
		UserInputService = {TouchEnabled = false, KeyboardEnabled = true}}
	local test = {}
	local env = {
		game = {GetService = function(_, name) return services[name] or service() end},
		workspace = {GetDescendants = function() return world:GetDescendants() end, DescendantAdded = {Connect = function() return {Disconnect = function() end} end}},
		Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, Instance = roblox.Instance, Enum = roblox.Enum, Font = roblox.Font,
		require = function(token) return if token == "world" then World elseif token == "props" then Props else error("unknown module") end,
		Content = {fromObject = function(object) return {object = object} end},
		MeshForgeTest = test, warn = function() end, print = function() end,
		task = {spawn = function() end, defer = function() end, wait = function() end, delay = function() end},
	}
	luau.load(fs.readFile("forge.client.lua"), {environment = env, injectGlobals = true})()
	return test.forge
end

------------------------------------------------------------------------------
-- Findings.
------------------------------------------------------------------------------
local function severity(depth: number): string
	if depth >= C.SEVERITY.high then return "high" end
	if depth >= C.SEVERITY.medium then return "medium" end
	return "low"
end
C.severity = severity
-- The allowlist rule matching a finding, or nil.
local function matches(text: string, alternatives: string?): boolean
	if alternatives == nil then return true end
	for alt in string.gmatch(alternatives, "[^;]+") do
		if string.find(text, alt, 1, true) then return true end
	end
	return false
end
C.matches = matches
function C.allowed(kind: string, a, b)
	local la = if type(a) == "table" then label(a) else tostring(a or "")
	local lb = if type(b) == "table" then label(b) elseif b ~= nil then tostring(b) else nil
	for _, rule in ipairs(C.ALLOW) do
		if rule.kind == "*" or rule.kind == kind then
			if rule.b == nil then
				if matches(la, rule.a) or (lb ~= nil and matches(lb, rule.a)) then return rule end
			elseif lb ~= nil then
				if (matches(la, rule.a) and matches(lb, rule.b)) or (matches(lb, rule.a) and matches(la, rule.b)) then return rule end
			end
		end
	end
	return nil
end
local function pathOf(body)
	if body.part then return body.part:GetFullName() end
	return body.island .. "." .. body.name
end
C.pathOf = pathOf
local function round(v: number): number return math.floor(v * 100 + 0.5) / 100 end
C.round = round
function C.finding(kind: string, depth: number, at: Vector3, island: string, a, b, note: string?, sev: string?)
	local rule = C.allowed(kind, a, b)
	return {kind = kind, severity = sev or severity(depth), depth = round(depth), at = {round(at.X), round(at.Y), round(at.Z)}, island = island,
		a = if type(a) == "table" then pathOf(a) else a, b = if type(b) == "table" then pathOf(b) elseif b ~= nil then b else nil,
		aClass = if type(a) == "table" then a.class else nil, bClass = if type(b) == "table" then b.class else nil,
		note = note, allowed = rule and rule.id or nil, owner = "layout"}
end

-- Classes that take part in visual overlap checks.
local SOLIDISH = {prop = true, rock = true, tree = true, plant = true, building = true, sign = true, statue = true, station = true,
	lamp = true, stall = true, crop = true, ore = true, node = true, terrainTree = true, terrainRock = true, agility = true, float = true}
C.SOLIDISH = SOLIDISH
local function tolOf(a, b)
	return math.max(C.OVERLAP_TOL[a.class] or 0.3, C.OVERLAP_TOL[b.class] or 0.3)
end
local function centreOf(a, b)
	return ((a.lo:Max(b.lo)) + (a.hi:Min(b.hi))) / 2
end

-- (a) Overlaps between visible bodies of different groups.
function C.overlaps(bodies, G)
	local out = {}
	for i, a in ipairs(bodies) do
		if a.visible and SOLIDISH[a.class] then
			for _, j in ipairs(G.query(a.lo, a.hi)) do
				local b = bodies[j]
				if j > i and b.visible and SOLIDISH[b.class] and a.group ~= b.group and not (a.src == "terrain" and b.src == "terrain") then
					local d = C.bodyDepth(a, b)
					if d > tolOf(a, b) then
						local kind = "overlap"
						local note
						if a.class == "building" or b.class == "building" then
							local shell, other = if a.class == "building" then a else b, if a.class == "building" then b else a
							if other.class ~= "building" and C.inside(shell.boxes[1], (other.lo + other.hi) / 2, 0) then note = "inside the building shell" end
						end
						table.insert(out, C.finding(kind, d, centreOf(a, b), a.island, a, b, note))
					end
				end
			end
		end
	end
	return out
end

-- (a') Inside one assembly: a forged mesh against a visible primitive sibling
-- it does not own (the builder aligned the sibling with the primitive host;
-- the catalog fit box decides where the mesh really is).
function C.fits(bodies, G)
	local out = {}
	for _, a in ipairs(bodies) do
		if a.visible and a.src == "mesh" and SOLIDISH[a.class] and a.class ~= "building" then
			for _, j in ipairs(G.query(a.lo, a.hi)) do
				local b = bodies[j]
				if b ~= a and b.visible and b.src == "part" and b.group == a.group and b.part ~= a.part and SOLIDISH[b.class] and b.group ~= b.part then
					local d = C.bodyDepth(a, b)
					if d > tolOf(a, b) + 0.2 then
						local f = C.finding("fit", d, centreOf(a, b), a.island, a, b, "forged " .. tostring(a.shape) .. " mesh vs its assembly's primitive")
						f.owner = "art"
						table.insert(out, f)
					end
				end
			end
		end
	end
	return out
end

-- (b) Walkable volumes: the top face of each walkway (and the doorway under each
-- lintel) extruded up; anything visible-solid or colliding inside is a block.
function C.walkVolumes(bodies)
	local vols = {}
	for _, b in ipairs(bodies) do
		if b.class == "walk" and b.part and (C.CORRIDOR_NAMES[b.name] or C.WALK_SHAPES[b.shape or ""]) then
			local p = b.part
			local cf, size = p.CFrame, p.Size
			-- Cylinders (plazas) lie on their side: the disc's axis is X.
			local upAxis, w, d
			if p.Shape == roblox.Enum.PartType.Cylinder then
				local r = math.min(size.Y, size.Z) / 2 * 0.886
				w, d = r * 2, r * 2
				upAxis = "X"
			else
				w, d = size.X, size.Z
				upAxis = "Y"
			end
			local up = if upAxis == "X" then cf.RightVector else cf.UpVector
			if up.Y < 0 then up = -up end
			if up.Y > 0.5 then -- only roughly horizontal surfaces are walked on
				local thick = if upAxis == "X" then size.X else size.Y
				local topCentre = cf.Position + up * (thick / 2)
				local iw, id = math.max(0.2, w - 2 * C.WALK_INSET), math.max(0.2, d - 2 * C.WALK_INSET)
				local height = C.WALK_HEADROOM - C.WALK_FLOOR
				local frame
				if upAxis == "X" then
					local right = up:Cross(Vector3.new(0, 0, 1))
					if right.Magnitude < 0.1 then right = up:Cross(Vector3.new(1, 0, 0)) end
					frame = CFrame.fromMatrix(topCentre, right.Unit, up)
				else
					frame = cf - cf.Position + topCentre
				end
				local box = C.box(frame * CFrame.new(0, C.WALK_FLOOR + height / 2, 0), Vector3.new(iw, height, id))
				table.insert(vols, {body = b, box = box, kind = "walk"})
			end
		end
	end
	-- Doorways: under every hall lintel, to the floor, and 1.5 studs either side.
	local function wallAt(group, point: Vector3, self)
		for _, o in ipairs(bodies) do
			if o.group == group and o ~= self and o.part and string.find(string.lower(o.name), "wall") then
				for _, q in ipairs(o.boxes) do if C.inside(q, point, -0.3) then return true end end
			end
		end
		return false
	end
	for _, b in ipairs(bodies) do
		if b.part and b.src == "part" and string.find(string.lower(b.name), "lintel") then
			local p = b.part
			local long = if p.Size.X >= p.Size.Z then p.CFrame.RightVector * (p.Size.X / 2 + 0.3) else -p.CFrame.LookVector * (p.Size.Z / 2 + 0.3)
			local below = p.CFrame.Position - Vector3.new(0, p.Size.Y / 2 + 1.5, 0)
			if not (wallAt(b.group, below + long, b) and wallAt(b.group, below - long, b)) then continue end
			local bottom = p.CFrame.Position.Y - p.Size.Y / 2
			local floor = bottom - 7.2
			local cf = p.CFrame
			local h = bottom - (floor + 0.3)
			local w = math.max(0.5, math.max(p.Size.X, p.Size.Z) - 2 * C.WALK_INSET)
			local along = if p.Size.X >= p.Size.Z then "X" else "Z"
			local size = if along == "X" then Vector3.new(w, h, p.Size.Z + 3) else Vector3.new(p.Size.X + 3, h, w)
			local box = C.box(cf * CFrame.new(0, -(p.Size.Y / 2) - h / 2 - 0.15, 0), size)
			table.insert(vols, {body = b, box = box, kind = "doorway"})
		end
	end
	return vols
end
local WALK_BLOCKERS = {prop = true, rock = true, tree = true, plant = true, building = true, sign = true, statue = true, station = true,
	lamp = true, stall = true, crop = true, ore = true, node = true, terrainTree = true, terrainRock = true, collider = true, float = true}
function C.walkways(bodies, G)
	local out = {}
	for _, v in ipairs(C.walkVolumes(bodies)) do
		local hits, byPart = {}, {}
		for _, j in ipairs(G.query(v.box.lo, v.box.hi)) do
			local o = bodies[j]
			if o ~= v.body and WALK_BLOCKERS[o.class] and (o.visible or o.solid) and o.group ~= v.body.group then
				local best = 0
				for _, q in ipairs(o.boxes) do best = math.max(best, C.depth(v.box, q)) end
				if best > C.WALK_TOL then
					-- One finding per blocking part (its mesh and its collider merge).
					local key = o.part or o
					local seen = byPart[key]
					if not seen then
						seen = {o = o, d = best}
						byPart[key] = seen
						table.insert(hits, seen)
					elseif best > seen.d then seen.d = best end
					if o.visible then seen.o = o end
				end
			end
		end
		for _, h in ipairs(hits) do
			local f = C.finding(if v.kind == "doorway" then "doorway" else "walkway", h.d, (h.o.lo:Max(v.box.lo) + h.o.hi:Min(v.box.hi)) / 2,
				v.body.island, h.o, v.body, if v.kind == "doorway" then "blocks the doorway under the lintel" else "inside the walkable volume")
			table.insert(out, f)
		end
	end
	return out
end

-- (c) Floating and sinking.
local SUPPORTS = {ground = true, walk = true, prop = true, rock = true, tree = true, building = true, statue = true, station = true,
	stall = true, plant = true, crop = true, ore = true, node = true, sign = true, lamp = true, decal = true, water = true, collider = true, agility = true, float = true}
local CHECK_SUPPORT = {prop = true, rock = true, tree = true, plant = true, building = true, statue = true, station = true, stall = true,
	lamp = true, crop = true, ore = true, node = true, sign = true}
-- The lowest box of a body and five footprint samples under it.
local function footprint(body)
	local low
	for _, b in ipairs(body.boxes) do if not low or b.lo.Y < low.lo.Y then low = b end end
	local pts = {Vector3.new(low.c.X, 0, low.c.Z)}
	for _, s in ipairs({{0.35, 0.35}, {-0.35, 0.35}, {0.35, -0.35}, {-0.35, -0.35}}) do
		local p = low.c + low.x * (low.h.X * 2 * s[1]) + low.z * (low.h.Z * 2 * s[2])
		table.insert(pts, Vector3.new(p.X, 0, p.Z))
	end
	return low.lo.Y, pts, low
end
C.footprint = footprint
-- Highest support top at (x, z) at or below `limit`, from bodies other than self.
local function supportAt(bodies, G, self, x: number, z: number, limit: number, groundOnly: boolean?)
	local group = self and self.group
	local best = nil
	local q = Vector3.new(x, -1e5, z)
	for _, j in ipairs(G.query(Vector3.new(x - 0.01, -1e5, z - 0.01), Vector3.new(x + 0.01, limit, z + 0.01))) do
		local o = bodies[j]
		if o ~= self and SUPPORTS[o.class] and (not groundOnly or ((o.class == "ground" or o.class == "walk") and (o.group ~= group or o.src == "mesh"))) then
			for _, b in ipairs(o.boxes) do
				local top
				if o.part and o.part.Shape == roblox.Enum.PartType.Cylinder and o.class ~= "collider" and #o.boxes == 1 then
					-- Discs: test the true radius, not the square.
					local p = o.part
					local axis = p.CFrame.RightVector
					local rel = Vector3.new(x, p.CFrame.Position.Y, z) - p.CFrame.Position
					local radial = (rel - axis * rel:Dot(axis)).Magnitude
					if math.abs(axis.Y) > 0.9 and radial <= math.min(p.Size.Y, p.Size.Z) / 2 then top = p.CFrame.Position.Y + p.Size.X / 2 end
				else
					top = C.topAt(b, x, z)
				end
				if top and top <= limit and (not best or top > best) then best = top; C.lastSupport = o end
			end
		end
	end
	local _ = q
	return best
end
C.supportAt = supportAt
function C.support(bodies, G)
	local out = {}
	for _, a in ipairs(bodies) do
		if a.visible and CHECK_SUPPORT[a.class] and a.src ~= "terrain" then
			local bottom, pts = footprint(a)
			local height = a.hi.Y - a.lo.Y
			local gaps = {}
			local minGap = math.huge
			for _, pt in ipairs(pts) do
				local s = supportAt(bodies, G, a, pt.X, pt.Z, bottom + C.FLOAT_TOL + 0.05)
				local gap = if s then bottom - s else math.huge
				table.insert(gaps, gap)
				minGap = math.min(minGap, gap)
			end
			-- Floating: no support within tolerance under any sample (and not
			-- held up from its side by another body of its own group).
			if minGap > C.FLOAT_TOL then
				local held = false
				local grown = {lo = a.lo - Vector3.one * C.CONTACT, hi = a.hi + Vector3.one * C.CONTACT, boxes = {}}
				for _, q in ipairs(a.boxes) do table.insert(grown.boxes, C.grow(q, C.CONTACT)) end
				for _, j in ipairs(G.query(grown.lo, grown.hi)) do
					local o = bodies[j]
					if o ~= a and (SUPPORTS[o.class] or o.class == "hull") and o.class ~= "water" and C.bodyDepth(grown, o) > 0 then held = true; break end
				end
				if not held then
					local gapText = if minGap == math.huge then "nothing below" else string.format("%.2f studs above support", minGap)
					table.insert(out, C.finding("float", math.min(minGap, 50), (a.lo + a.hi) / 2, a.island, a, nil, gapText,
						if minGap == math.huge or minGap >= 1.5 then "high" elseif minGap >= 0.6 then "medium" else "low"))
				end
			end
			-- Sinking: buried under the ground / walkway at the centre.
			local rule = C.BURY[a.class] or C.BURY.prop
			local centre = pts[1]
			local g = supportAt(bodies, G, a, centre.X, centre.Z, bottom + math.max(height * 0.95, 0.5), true)
			if g and g > bottom then
				local bury = g - bottom
				local limit = math.max(rule[1], rule[2] * height)
				if bury > limit and bury < height * 0.98 then
					local under = C.lastSupport
					table.insert(out, C.finding("sink", bury - limit, Vector3.new(centre.X, g, centre.Z), a.island, a, under and pathOf(under) or nil,
						string.format("%.2f of %.2f studs below the surface (limit %.2f)", bury, height, limit)))
				end
			end
		end
	end
	return out
end

-- (d) A standable spot: ground / walkway under (x, z) near `y`, and a 2 x 5 x 2
-- player box above it clear of colliders and solid visible bodies.
local STAND_BLOCK = {collider = true, prop = true, rock = true, tree = true, statue = true, station = true, stall = true,
	lamp = true, ore = true, node = true, plant = true}
function C.standable(bodies, G, x: number, z: number, y: number, reach: number?, ignore)
	local s = supportAt(bodies, G, nil, x, z, y + (reach or 1.6))
	if not s or s < y - (reach or 1.6) then return nil, "no ground" end
	local box = C.box(CFrame.new(x, s + 2.65, z), Vector3.new(1.8, 4.9, 1.8))
	for _, j in ipairs(G.query(box.lo, box.hi)) do
		local o = bodies[j]
		if STAND_BLOCK[o.class] and (o.solid or o.class == "collider") and not (ignore and ignore[o]) then
			for _, q in ipairs(o.boxes) do if C.depth(box, q) > 0.1 then return nil, "inside " .. pathOf(o) end end
		end
	end
	return s
end
-- Any standable spot within `range` of a point (rings of 16 samples).
function C.reachable(bodies, G, p: Vector3, range: number, ignore, base: number?)
	for _, r in ipairs({0, 2.5, 4, 5.5, 7, 8.5}) do
		if r <= range then
			for k = 0, (if r == 0 then 0 else 15) do
				local a = k * math.pi / 8
				local x, z = p.X + math.cos(a) * r, p.Z + math.sin(a) * r
				local s = C.standable(bodies, G, x, z, base or p.Y, 6, ignore)
				if s and (Vector3.new(x, s + 2.5, z) - p).Magnitude <= range then return Vector3.new(x, s, z) end
			end
		end
	end
	return nil
end

-- (d) Stands: NPC bodies, prompts and teleport anchors.
-- item = {kind = "npc" | "prompt" | "anchor", name, island, pos (Vector3: the
-- point to reach), range, boxes (an NPC's body, optional), feet (Vector3,
-- optional), group (an Instance whose bodies never block it)}.
-- (Building meshes are hollow shells: their walls are separate colliders.)
local EMBED_IN = {collider = true, prop = true, rock = true, tree = true, statue = true, station = true, stall = true,
	lamp = true, ore = true, node = true, plant = true, sign = true, terrainTree = true, terrainRock = true}
function C.stands(bodies, G, items)
	local out = {}
	for _, it in ipairs(items) do
		local ignore = {}
		if it.group then
			for _, j in ipairs(G.query(it.pos - Vector3.one * 16, it.pos + Vector3.one * 16)) do
				local o = bodies[j]
				if o.group == it.group or (o.part and it.group:IsA("Instance") and o.part:IsDescendantOf(it.group)) then ignore[o] = true end
			end
		end
		local subject = {name = it.name, island = it.island, class = it.kind, src = it.kind}
		-- Embedded body (NPCs): its parts against colliders and solid geometry.
		if it.boxes then
			local body = finish({boxes = it.boxes})
			local worst, by = 0, nil
			for _, j in ipairs(G.query(body.lo, body.hi)) do
				local o = bodies[j]
				if EMBED_IN[o.class] and (o.solid or o.visible) and not ignore[o] then
					local d = C.bodyDepth(body, o)
					if d > worst then worst, by = d, o end
				end
			end
			if worst > C.NPC_TOL then
				table.insert(out, C.finding("npc-embedded", worst, it.pos, it.island, subject, by, it.name .. " stands inside " .. by.name))
			end
		end
		-- Feet on the ground.
		if it.feet then
			local s = supportAt(bodies, G, nil, it.feet.X, it.feet.Z, it.feet.Y + 1.5)
			local gap = if s then it.feet.Y - s else math.huge
			if gap > C.NPC_FEET or gap < -C.NPC_FEET then
				local side = if gap > 0 then "above" else "below"
				local note = if s then string.format("feet %.2f studs %s the ground", math.abs(gap), side) else "no ground under the feet"
				local sev = if math.abs(gap) >= 1.5 then "high" else "medium"
				table.insert(out, C.finding("npc-feet", math.min(math.abs(gap), 50), it.feet, it.island, subject, nil, note, sev))
			end
		end
		-- An anchor players are teleported to must be standable itself.
		if it.kind == "anchor" then
			local s, why = C.standable(bodies, G, it.pos.X, it.pos.Z, it.pos.Y, 2, ignore)
			if not s then
				table.insert(out, C.finding("anchor-blocked", 1, it.pos, it.island, subject, nil, "no clear 2 x 5 x 2 standing box on ground within 2 studs (" .. tostring(why) .. ")", "medium"))
			end
		elseif it.range then
			local spot = C.reachable(bodies, G, it.pos, it.range, ignore, it.base)
			if not spot then
				table.insert(out, C.finding(it.kind .. "-unreachable", 1, it.pos, it.island, subject, nil,
					string.format("no standable spot within %.0f studs", it.range), "high"))
			end
		end
	end
	return out
end

------------------------------------------------------------------------------
-- Surfaces: exact triangle tests for worn / held meshes (box bands of a curved
-- cloak would swallow the arms in front of it). A body part pokes through a
-- garment when it crosses one of the garment's faces that turns away from the
-- part's centre (the face's outside); the depth is how deep that face reaches
-- into the part (the deepest of its corners, edge midpoints, centroid and its
-- closest point to the part's centre, measured to the part's nearest side).
-- Inner faces (turned toward the body) never count, and a part wholly inside a
-- hood or hat never crosses its outer faces.
------------------------------------------------------------------------------
local surfaceCache = {}
local SURF_CELLS = 6
function C.surface(data, k: Vector3)
	local key = tostring(k)
	local byShape = surfaceCache[data]
	if not byShape then byShape = {}; surfaceCache[data] = byShape end
	if byShape[key] then return byShape[key] end
	local verts = {}
	for i, v in ipairs(data.vertices) do verts[i] = Vector3.new(v[1] * k.X, v[2] * k.Y, v[3] * k.Z) end
	local tris = {}
	local lo, hi = Vector3.new(math.huge, math.huge, math.huge), Vector3.new(-math.huge, -math.huge, -math.huge)
	for _, f in ipairs(data.faces) do
		local a, b, c = verts[f[1]], verts[f[2]], verts[f[3]]
		local n = (b - a):Cross(c - a)
		if n.Magnitude > 1e-9 then
			local t = {a = a, b = b, c = c, n = n.Unit, lo = a:Min(b):Min(c), hi = a:Max(b):Max(c)}
			table.insert(tris, t)
			lo, hi = lo:Min(t.lo), hi:Max(t.hi)
		end
	end
	local size = (hi - lo):Max(Vector3.one * 1e-3)
	local cell = size / SURF_CELLS
	local grid = {}
	local function idx(v: Vector3)
		local r = (v - lo) / cell
		return math.clamp(math.floor(r.X), 0, SURF_CELLS - 1), math.clamp(math.floor(r.Y), 0, SURF_CELLS - 1), math.clamp(math.floor(r.Z), 0, SURF_CELLS - 1)
	end
	for i, t in ipairs(tris) do
		local x0, y0, z0 = idx(t.lo)
		local x1, y1, z1 = idx(t.hi)
		for x = x0, x1 do for y = y0, y1 do for z = z0, z1 do
			local key2 = (x * SURF_CELLS + y) * SURF_CELLS + z
			local list = grid[key2]
			if not list then list = {}; grid[key2] = list end
			table.insert(list, i)
		end end end
	end
	local S = {tris = tris, lo = lo, hi = hi, grid = grid, idx = idx}
	byShape[key] = S
	return S
end
-- Triangle vs OBB (local frame of the surface), 13-axis separating test.
local function triHitsBox(t, B): boolean
	local axes = {B.x, B.y, B.z, t.n}
	local e = {t.b - t.a, t.c - t.b, t.a - t.c}
	for _, ei in ipairs(e) do
		for _, u in ipairs({B.x, B.y, B.z}) do table.insert(axes, ei:Cross(u)) end
	end
	local pa, pb, pc = t.a - B.c, t.b - B.c, t.c - B.c
	for _, L in ipairs(axes) do
		if L.Magnitude > 1e-9 then
			local r = B.h.X * math.abs(B.x:Dot(L)) + B.h.Y * math.abs(B.y:Dot(L)) + B.h.Z * math.abs(B.z:Dot(L))
			local p0, p1, p2 = pa:Dot(L), pb:Dot(L), pc:Dot(L)
			if math.min(p0, p1, p2) > r or math.max(p0, p1, p2) < -r then return false end
		end
	end
	return true
end
C.triHitsBox = triHitsBox
-- Closest point of a triangle to p (Ericson, Real-Time Collision Detection 5.1.5).
local function closestOnTriangle(p: Vector3, a: Vector3, b: Vector3, c: Vector3): Vector3
	local ab, ac, ap = b - a, c - a, p - a
	local d1, d2 = ab:Dot(ap), ac:Dot(ap)
	if d1 <= 0 and d2 <= 0 then return a end
	local bp = p - b
	local d3, d4 = ab:Dot(bp), ac:Dot(bp)
	if d3 >= 0 and d4 <= d3 then return b end
	local vc = d1 * d4 - d3 * d2
	if vc <= 0 and d1 >= 0 and d3 <= 0 then return a + ab * (d1 / (d1 - d3)) end
	local cp = p - c
	local d5, d6 = ab:Dot(cp), ac:Dot(cp)
	if d6 >= 0 and d5 <= d6 then return c end
	local vb = d5 * d2 - d1 * d6
	if vb <= 0 and d2 >= 0 and d6 <= 0 then return a + ac * (d2 / (d2 - d6)) end
	local va = d3 * d6 - d5 * d4
	if va <= 0 and (d4 - d3) >= 0 and (d5 - d6) >= 0 then return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) end
	local denom = 1 / (va + vb + vc)
	return a + ab * (vb * denom) + ac * (vc * denom)
end
C.closestOnTriangle = closestOnTriangle
-- How deep a point sits inside a box (0 outside).
local function insideDepth(B, p: Vector3): number
	local d = p - B.c
	local m = math.min(B.h.X - math.abs(d:Dot(B.x)), B.h.Y - math.abs(d:Dot(B.y)), B.h.Z - math.abs(d:Dot(B.z)))
	return math.max(0, m)
end
-- How far an OBB (world) pokes out through the surface placed at `frame`.
function C.pokeThrough(S, frame: CFrame, box): number
	local rel = frame:ToObjectSpace(CFrame.fromMatrix(box.c, box.x, box.y))
	local B = C.box(rel, box.h * 2)
	if B.hi.X < S.lo.X or B.lo.X > S.hi.X or B.hi.Y < S.lo.Y or B.lo.Y > S.hi.Y or B.hi.Z < S.lo.Z or B.lo.Z > S.hi.Z then return 0 end
	local x0, y0, z0 = S.idx(B.lo)
	local x1, y1, z1 = S.idx(B.hi)
	local seen = {}
	local worst = 0
	for x = x0, x1 do for y = y0, y1 do for z = z0, z1 do
		for _, i in ipairs(S.grid[(x * SURF_CELLS + y) * SURF_CELLS + z] or {}) do
			if not seen[i] then
				seen[i] = true
				local t = S.tris[i]
				-- Outer faces only (turned away from the part's centre).
				if (B.c - t.a):Dot(t.n) < 0 and t.hi.X >= B.lo.X and t.lo.X <= B.hi.X and t.hi.Y >= B.lo.Y and t.lo.Y <= B.hi.Y
					and t.hi.Z >= B.lo.Z and t.lo.Z <= B.hi.Z and triHitsBox(t, B) then
					for _, p in ipairs({t.a, t.b, t.c, (t.a + t.b) / 2, (t.b + t.c) / 2, (t.c + t.a) / 2, (t.a + t.b + t.c) / 3,
						closestOnTriangle(B.c, t.a, t.b, t.c)}) do
						local d = insideDepth(B, p)
						if d > worst then worst = d end
					end
				end
			end
		end
	end end end
	return worst
end

------------------------------------------------------------------------------
-- Report.
------------------------------------------------------------------------------
local ORDER = {high = 1, medium = 2, low = 3}
function C.sort(list)
	table.sort(list, function(p, q)
		if p.kind ~= q.kind then return p.kind < q.kind end
		if ORDER[p.severity] ~= ORDER[q.severity] then return ORDER[p.severity] < ORDER[q.severity] end
		if p.depth ~= q.depth then return p.depth > q.depth end
		if p.a ~= q.a then return tostring(p.a) < tostring(q.a) end
		if tostring(p.b) ~= tostring(q.b) then return tostring(p.b) < tostring(q.b) end
		return p.at[1] + p.at[3] < q.at[1] + q.at[3]
	end)
	return list
end
return C
