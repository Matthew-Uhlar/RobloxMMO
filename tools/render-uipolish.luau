-- §61 UI preview renderer: every atlas page, the §61 HUD slots and every
-- feature popup / HUD panel (tools/uipolish-shots.luau), laid out headlessly at
-- the four review viewports (1920×1080, 1366×768, 844×390 phone landscape,
-- 390×844 portrait) and drawn as layout boxes by tools/draw-layout.py: one PNG
-- per shot plus findings (overflow past the screen, touch targets under 44 px
-- on touch viewports, text under the floor, panels over HUD slots).
--
-- Usage (from the project directory):
--   lune run tools/render-uipolish.luau [outDir] [filter] [--sizes=1366x768,...]
--     outDir   default build/uipolish → <outDir>/<w>x<h>/<shot>.png + issues.txt
--     filter   substring of a shot id ("Menu", "Popup", "HUD") (default all)
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local roblox = require("@lune/roblox")
local R = require("./uipolish-shots")

local outDir, filter = "build/uipolish", nil
local sizes = R.VIEWPORTS
local positional = {}
for _, arg in ipairs(process.args) do
	if arg:sub(1, 8) == "--sizes=" then
		sizes = {}
		for w, h in arg:sub(9):gmatch("(%d+)x(%d+)") do table.insert(sizes, { tonumber(w), tonumber(h), w .. "x" .. h }) end
	else
		table.insert(positional, arg)
	end
end
outDir = positional[1] or outDir
filter = positional[2]
fs.writeDir(outDir)
local trees = {}
for _, spec in ipairs(sizes) do
	local size = roblox.Vector2.new(spec[1], spec[2])
	local doc = { screen = { spec[1], spec[2] }, label = spec[1] .. "x" .. spec[2], name = spec[3], touch = R.isTouch(size), shots = R.shots(size, filter) }
	local path = outDir .. "/layout-" .. doc.label .. ".json"
	fs.writeFile(path, serde.encode("json", doc))
	table.insert(trees, path)
	print("laid out " .. #doc.shots .. " shots at " .. doc.label)
end
local args = { "-I", "tools/draw-layout.py", "--out", outDir }
for _, t in ipairs(trees) do table.insert(args, t) end
local result = process.exec("python3", args)
print(result.stdout)
if not result.ok then
	print(result.stderr)
	error("draw-layout failed")
end
