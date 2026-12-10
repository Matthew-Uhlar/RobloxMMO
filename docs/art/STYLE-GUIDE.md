# Aether Isles art style guide ("Skyforge Detail")

Status: research and direction for the remodel. Written 2026-12-10 by the art-direction research lead. Nothing in this guide has been modelled yet; the modelling teams build against it.

Owner brief: "I hate the graphics. Research Hypixel SkyBlock and the custom texture packs made for it and remodel everything." The standing direction still holds: **modern, detailed, "Hypixel-like", never low-poly or flat-shaded.**

Read §0 (originality) and §1 (what is wrong today) before you model anything. §2 sets the rules, §3 the palettes, §4 the texture decision, §5 the lighting, §6 the per-category specs and work packages, §7 how a reviewer scores your work, and §8 how islands and towns are put together.

---

## 0. Originality guardrails (hard rules)

Aether Isles must stay an original game. The research below looks at Hypixel SkyBlock, Minecraft and the SkyBlock resource packs only to pull out **transferable style**: proportions, silhouette language, colour and value structure, material rendering, detail density, distance reading, lighting and composition.

- **Never copy.** Do not copy, trace, recreate or "do a version of" any asset, texture, model, logo, character, item, mob, building, island layout or name from Hypixel SkyBlock, Minecraft or any texture or shader pack. No "our version of the Hub fountain", "their Dragon armour in our colours" or "the Dwarven palace but floating".
- **References are principles.** Every reference in this guide has already been turned into a rule (a number, a ramp, a ratio). Model against the rule, never against a screenshot of another game.
- **No voxels.** "Hypixel-like" here means dense, hand-crafted, colour-zoned, landmark-rich and readable. It does **not** mean blocky. We take what pixel textures achieve (high-frequency surface variation, a consistent light direction, a strong silhouette) and deliver it with smooth geometry and per-vertex colour.
- **Names stay ours.** Shape names, region names and item names keep the existing Aether Isles vocabulary (`shared/GameData.lua`, the `art/*-shapes.cjs` names).
- **Reviewers reject on resemblance.** If a reviewer can name the external asset a model was based on, the model fails (§7, rubric item 0).

---

## 1. Findings

### 1.1 Why Hypixel SkyBlock looks good to players (style, not content)

Sources: the official SkyBlock wiki ([Hub Island](https://hypixelskyblock.minecraft.wiki/w/Locations/Hub_Island), [The Park](https://hypixelskyblock.minecraft.wiki/w/The_Park), [Dwarven Mines](https://hypixelskyblock.minecraft.wiki/w/Dwarven_Mines), [Crimson Isle](https://hypixelskyblock.minecraft.wiki/w/Crimson_Isle)) and general play knowledge of the hub, private islands, the Park, Gold Mine / Deep Caverns, Spider's Den, The End, Crimson Isle and Dwarven Mines. The wiki lists areas and functions but has little visual description, so the visual notes below are observations, already reduced to principles.

1. **One hub with a centre, and districts by activity.** The wiki describes the Hub's Village as the spawn and centre, from which skill-focused areas "split off": farm, forest, mining district, fishing outpost, combat settlement, library, auction and bank streets, plus outer danger zones (graveyard, ruins, wilderness). *Principle:* a dense civic core with radial districts, each with one job, one look and one landmark. The danger and wilderness zones sit at the edges.
2. **Colour zoning per area.** Each area owns a colour family you can read from a distance:
   - the farm is golden and straw;
   - the forest is mid green;
   - the mines are grey and gold, getting darker and more mineral the deeper you go;
   - the spider zone is dark and desaturated, with cold accents;
   - the void zone is pale yellow-white ground against purple and black;
   - the volcanic isle is red-orange with dark basalt and magenta growth;
   - the dwarven area is cold grey-blue stone with cyan ore and gold civic trim.

   The Park splits one area into five sub-zones, each built around a different tree species. *Principle:* every region owns a hue family plus one accent. Neighbouring regions differ in **hue and value**, not just in props.
3. **Layered depth everywhere.** Builders step every facade with half-height and stair pieces: roof overhangs, protruding beams, window recesses, sills, buttresses. A wall is almost never a single plane. *Principle:* every large surface has relief offsets of 0.25–1 m (in our scale, 0.3–1.2 studs).
4. **Material breakup.** Builders mix 3–6 materials per surface (clean stone, cracked stone, mossy stone, gravel) so a wall reads as weathered. Pixel textures add noise of about 16 samples per metre on top. *Principle:* no surface is one flat colour. Variation runs at a macro scale (patches) and a micro scale (grain).
5. **Strong value structure.** Roofs are dark against light walls. Paths are lighter than grass. Interiors are darker than streets. Lanterns and ores punch out as the brightest spots. *Principle:* three value groups per object and per scene, with lights as the top value.
6. **Landmarks as navigation.** Towers, a colosseum, a large central civic building and portals stand far above the roofline and can be seen from spawn. *Principle:* each island has one tier-1 landmark you can read from far away; each district has a tier-2 landmark.
7. **Hand-shaped terrain.** Hills, cliffs, overhangs, waterfalls, sunken paths and plateaus. The ground changes height every few metres, and grass, flowers and path materials blend at the edges. *Principle:* walkable ground is never a flat disc.
8. **Chunky, toy-like proportions with crisp silhouettes.** Thick trunks, oversized doors and lanterns, steep roofs, short heavy furniture. *Principle:* heroic proportions read well on a phone screen.

### 1.2 What the SkyBlock resource packs change, and why players prefer them

Sources: [FurfSky Reborn (Modrinth)](https://modrinth.com/resourcepack/furfsky-reborn), [FurfSky GitHub](https://github.com/furfsky/reborn), [Hypixel Plus (Modrinth)](https://modrinth.com/resourcepack/hypixel-plus) and [CurseForge](https://www.curseforge.com/minecraft/texture-packs/hypixel-plus), [PacksHQ](https://modrinth.com/mod/packshq), [Dark Mode SkyBlock](https://modrinth.com/resourcepack/dark-mode-skyblock). FurfSky Reborn is described as the most popular SkyBlock pack and textures "almost every item in the game" at 16x. It now needs the Catharsis mod, which lets players choose which textures to use. Hypixel Plus keeps a vanilla-matching style and updates within one to two weeks of game updates. PacksHQ aims to keep a vanilla feel while making items "easier to recognize": custom items, armour, ores, pets and GUIs. Dark Mode SkyBlock darkens zones to reduce eye strain. Players commonly pair these packs with shader packs that add shadows, light shafts, colour grading, waving foliage and water reflections.

The techniques, as transferable rules:

| Pack technique | Why players like it | Our rule |
|---|---|---|
| A unique texture per item, swapped in by item name or data (CIT) | Hundreds of items that share a base item become instantly recognisable | Every item family and every creature has a **unique silhouette**: identifiable as a solid black fill at 64 px (§7 test S1) |
| Higher-contrast, hand-shaded item textures with a consistent top-left light | Items read at hotbar size | Bake a **consistent light direction** into vertex colour: up-facing +8 % luminance, convex edges +6–10 %, crevices −25 to −45 % (§2 P3) |
| Hue-shifted shading ramps (cool shadows, warm highlights), common in pixel art | Rich colour without noise | Every material ramp is 5 steps with a hue shift (§3.1) |
| Rarity- and tier-coded colour frames and glows | You can see value at a glance | Tier escalation is shown by **trim material and glow**, not only size (§6, creatures / gear) |
| Custom armour and tool models (3D held items) | Gear reads as heroic, not flat | Held props and outfits get real thickness, bevels and layered trims (§6 outfits) |
| Emissive textures (eyes, runes, ores glowing at night) | Night scenes stay readable and magical | Emissives are small **Neon inserts**, capped at ≤ 4 % of a model's surface (§2 P4) |
| Animated textures (flowing cloth, pulsing crystals) | A living world | Handled by the existing §50 sway and pulse systems; models expose pivots for them |
| GUI retextures (unified frames, dark mode) | One coherent look | Out of scope here (§61 UI polish owns it). The world palette here follows the same restraint |
| Shader packs (soft shadows, light shafts, grading, haze) | Depth and mood | Future lighting, Atmosphere, ColorCorrection, Bloom and SunRays values in §5 |

### 1.3 How polished stylised Roblox games get their look (and what our pipeline can use)

From current Roblox documentation and DevForum announcements:

- **Lighting:** `Technology = Future` (already shipped in `default.project.json`), soft shadows, Atmosphere haze for depth, ColorCorrection for grade, light Bloom and SunRays. Stylised Roblox games lean on high `EnvironmentDiffuseScale` and `EnvironmentSpecularScale` so smooth surfaces pick up sky colour.
- **SurfaceAppearance / PBR:** needs Color / Normal / Roughness / Metalness maps from **uploaded image assets** and a mesh with UVs and tangents ([PBR textures](https://create.roblox.com/docs/art/modeling/surface-appearance)). Most of its properties cannot be written by scripts at runtime.
- **MaterialVariant:** custom tiling materials under MaterialService, applied by override or through `BasePart.MaterialVariant`. Scale comes from `StudsPerTile` (default 10). It needs uploaded image assets and, on MeshParts, sensible UVs ([MaterialVariant](https://create.roblox.com/docs/reference/engine/classes/MaterialVariant), [materials](https://create.roblox.com/docs/parts/materials)). The DevForum reports tiling-origin issues on resized parts.
- **EditableImage / EditableMesh:** runtime image and mesh creation on the client (`AssetService:CreateEditableImage`, `CreateEditableMesh`, `CreateMeshPartAsync`). Clients have **strict, device-dependent memory budgets**: there is no API to query the remaining budget, and developers report hitting it after around eight meshes ([EditableMesh limits thread](https://devforum.roblox.com/t/where-to-find-editablemesh-data-limits/3313112), [memory budget thread](https://devforum.roblox.com/t/editable-mesh-memory-budget-reached/3469104)). A 1024² EditableImage is roughly a 4 MB uncompressed buffer.
- **Runtime SurfaceAppearance from EditableImage:** `AssetService:CreateSurfaceAppearanceAsync({ColorMap, NormalMap, MetalnessMap, RoughnessMap})` was announced as a Studio beta in August 2025, and a January 2026 update says it is available in published experiences. It has **no mipmaps**, no compression, and uses **up to 12× more GPU memory** than authored surfaces ([announcement](https://devforum.roblox.com/t/in-experience-build-a-texture-editableimage-support-for-surfaceappearance/3866947)).
- **Asset upload from CI:** the Open Cloud Assets API (`POST https://apis.roblox.com/assets/v1/assets`, `x-api-key`) uploads Decals / images (≤ 20 MB) and models (.fbx / .gltf / .glb / .rbxm). It needs an API key with asset **write** permission. A Decal upload creates a separate image asset whose id is what texture properties need ([usage guide](https://create.roblox.com/docs/cloud/guides/usage-assets), [Assets API](https://create.roblox.com/docs/reference/cloud/assets/v1)).

### 1.4 This repository's pipeline (what modelers actually work with)

- **Authoring:** modelers write geometry as code in `art/*-shapes.cjs`.
  - Primitives: `lathe`, `tube`, `loft`, `blob`, and `box` / `prism` / `bevelBox` for hard surfaces.
  - Helpers in `art/organic-kit.cjs`: `rounded`, `roundRect`, `ellipsoid`, `dome`, `bowl`, `capProfile`, `spindleProfile`, `curve`, `cubic`, `fbm`, `section`, `bentSection`.
  - Colour is a palette index per face, chosen by a callback on band, height or face centre.
- **Generation:** `node art/generate-props.cjs` writes one OBJ per shape (`art/<Shape>.obj`), `art/AetherPalette.mtl` and five catalogs.
  - The catalogs are `PropCatalog`, `WorldCatalog`, `CreatureCatalog`, `OutfitCatalog` and `TerrainCatalog` (all `.lua`), plus `art/ShapeCalls.json`.
  - Then `node art/generate-import.cjs` rebuilds the GLB bundle. `art/import/verify-import.cjs` checks it in every build.
- **Generator gates:**
  - **Triangle ranges:**
    - world props 200–1,500;
    - buildings 200–2,400;
    - organic world shapes 200–4,000 near and 200–1,200 far;
    - creatures: cores 400–2,400 (boss cores ≥ 1,800), pets 400–1,600, limbs 100–1,600, overlays 200–2,600;
    - outfits 150–4,000 per piece;
    - terrain: clutter 100–2,000, shrub 150–2,000, rock 300–2,400, foliage 400–7,000, cliff 150–2,900, satellite 300–3,000;
    - icons ≤ 120.
  - **Vertex limit:** < 4,096 vertices per shape (packing).
  - **The "organic mesh bar"** (§54 / §55 / §56), for every tree, rock, ore, crop, plant, node, creature, outfit and terrain shape:
    - dev98 ≤ 15° (98 % of corner normals by area within 15° of their face);
    - ≤ 2 % of shared edges sharper than 35°;
    - ≥ 16 segments per ring and ≤ 2 studs per segment at `maxScale` (far LODs 3.5);
    - blobs subdivided ≥ 2;
    - fairing growth ≤ 2 %;
    - no flat primitives.

    Far LODs use a looser bar: dev98 ≤ 22° and sharp ≤ 4 %.
- **Runtime:** `forge.client.lua` builds an EditableMesh per shape and tint and calls `CreateMeshPartAsync`, which gives **one MeshPart per shape, `Material = SmoothPlastic`, no UVs and no textures**.
  - Colour is **per-vertex only**: `vertexColors()` multiplies each face's palette colour by an AO height ramp (0.86 → 1.0) and ±5 % low-frequency noise, then diffuses the result within a material family until no in-family edge steps more than 0.05 luminance (the verify-mesh A1 check allows ≤ 0.06).
  - Families keep hard seams (bark against leaf, metal against cloth).
- **Pools and budgets** (phone / desktop):

  | Pool | Phone | Desktop |
  |---|---|---|
  | World templates | 24 templates / 50k triangles | 240k template triangles |
  | World placed | 150k triangles | 900k triangles |
  | Creature | 8 templates / 14k triangles | 22 templates / 44k triangles |
  | Outfit | 18 templates / 20k triangles | 52 templates / 52k triangles |
  | Dress | 12 templates / 40k template triangles, 240k placed | 44 templates / 160k template triangles, 1M placed |
  | Ground | 4 meshes / 24k triangles | 8 meshes / 90k triangles |

  - Per NPC outfit: ≤ 6k triangles (phone), 8k (desktop).
  - Per creature rig: ≤ 9k bare, ≤ 14k with overlays.
  - Far LOD swaps at 40 studs (phone) / 150 (desktop). Phones always use the far LOD for near shapes over 3k.
- **Catalog download caps** (verify-mesh):
  - WorldCatalog 2,841,359 B of 2,850 KB (about 77 KB free);
  - CreatureCatalog 1,226,526 B of 1,200 KB (**about 2 KB free: effectively full**).

  At about 12 B per triangle, the remodel **must** raise these caps or improve packing before creatures gain any triangles. That needs a lead decision.
- **Static part budget:** 4,000; about 3,424 used. All new art is client-forged. **No new static parts.** Decorative primitives must be marked client dressing (`Dress.mark` / `Dress.fold`, §59).
- **Previews** are headless Pillow and numpy renders with flat or Gouraud Lambert, no materials, no shadows and no Future lighting. The commands are in §7.4.
- **Textures:**
  - `art/textures/*.png` holds five original 128² tiles (brass, loom, meadow, shale, timber). They are **not uploaded**: the README records a failed upload attempt.
  - `art/MaterialArt.lua` builds one 128² EditableImage for GUI cloth. `PROJECT-STATUS.md` notes that its local allocation failed with an engine budget warning.
  - `.github/workflows/publish.yml` and `scripts/publish.ps1` only publish the **place** (`PATCH assets/v1/assets/{placeId}` with `ROBLOX_API_KEY`). There is **no image or mesh asset upload step**, and the key's asset-write scope is unverified.

### 1.5 What makes the current art look bad (cited)

The renders are flat Lambert without Roblox materials, so they flatter nothing and hide nothing about form, value and composition. These are the concrete failures:

1. **Two rendering languages.** Forged SmoothPlastic vertex-coloured meshes stand beside raw server primitives that use Roblox's realistic built-in materials (37 `Slate`, 13 `Grass`, 12 `Wood`, 10 `WoodPlanks`, 8 `Brick` and others across the scripts).
   - `docs/screenshots/environment-gloomhollow.png`: the island's main mass is the Grotto, 24 flat `Slate` wall slabs, a flat disc roof and 8 box "Roof crag" parts (`world.server.lua` 3181–3199). It reads as a black drum with cubes on top, which is the single worst image in the set.
   - `town-quay-day.png`: grey cube rocks, dark plank boxes, leaning slabs, a flat octagonal plaza, cube-crowned trees and a featureless grey tower block (left of centre).
   - `environment-shattered-crown.png`: floating yellow plank-boxes over the arena, and purple box ledges on the rim.
   - `environment-mosswake-ground.png`: a hard-edged dark slab ring in the middle of a soft meadow.
2. **Walkable ground reads as felt.** Meadow tops are one green with low-frequency mottling (`town-quay-day.png`, `environment-windpine.png`). There are no dirt patches, flower beds, stone borders, height steps or verges. Paths are flat beige strips with hard edges and no kerb, wear or pattern (`town-quay-day.png`).
3. **Island undersides are plastic bowls.**
   - `environment-hulls.png`: the five hulls are smooth lathed bowls.
   - `environment-cliff-strata.png`: a Brassfall wall is a smooth dark grey sheet with one orange stripe.
   - The forged-wall rule "colour steps ≤ 0.08 luminance" (§54 A3) together with the in-family diffusion **erases strata, cracks and grain**. The "no facets" bar was right, but it also removed texture. The keels have no crags, overhangs, hanging soil or dangling roots at a readable scale.
4. **Mid-value mush, no value structure.** Nearly every surface sits between 35 and 65 L*. The AO ramp only goes to 0.86, so there are no true darks under eaves, in doorways, under canopies or at ground contact. Roofs have little value separation from walls in `buildings-kit.png` (StoneCottage: slate roof against grey stone). At distance everything merges (`environment-shattered-crown.png`: lilac ground, lilac trees, lilac cliff).
5. **Big flat planes with stains.**
   - `buildings-kit.png`: roofs are single flat planes with irregular dark blotches. These are diffusion artifacts of per-vertex colour on huge triangles. There are no tile courses, ridge caps, eave thickness or bargeboard depth, and edges are razor-thin, so the buildings read as paper models.
   - Plaster walls are one uniform tone.
6. **Tree language is generic.** MeadowTree and CanopyTree are lollipops: a ball on a stick (`town-quay-day.png`). Terrain trees are better (`environment-kit.png`) but crowns are smooth blobs with no leaf-cluster breakup at the silhouette. Trees are scattered on a jittered grid (§54 plan), so forests are evenly spaced (`environment-windpine.png`, `environment-shattered-crown.png`) instead of clustered with clearings.
7. **Creatures are toys with striped bands.**
   - `creatures-bestiary.png` / `creatures-bosses.png`: golems and colossi are stacked rings that read like beehives; surface detail is replaced by colour bands (§56 says so explicitly).
   - Eyes are dots, heads are small, and every material has the same plastic response.
   - Every boss wears the same gold crown, so tier reads as "same toy with a hat".
8. **Characters are blocky avatars wearing smooth hats** (`npcs-townsfolk.png`). This is acceptable as the player-avatar language, but outfits need more layering and trims to carry "detailed".
9. **Uniform density with no composition.** Props are placed by a clear-ground search (§30), so dressing sits as single objects everywhere instead of clusters. There are no district dressing sets and no sightline planning. Landmarks are either missing (Gloomhollow) or primitive (Shattered Crown).
10. **Preview tooling flatters form badly.** There are no shadows or AO in the renders, so reviewers cannot judge value structure. §7.4 asks for a shadow and AO preview mode before the reviews start.

---

## 2. Style pillars (measurable)

Terms used below:

- **L*** is CIE lightness of the sRGB colour, 0–100.
- **S** is HSV saturation.
- A **feature** is a geometric relief of ≥ 0.08 studs **or** a deliberate colour break of ≥ 8 L*.
- **Near / mid / far** are under 40 studs, 40–150 studs and over 150 studs from the camera.

### P1. Chunky, readable silhouettes

- **S1 (silhouette test).** Every model is recognisable as a solid black fill at 64 px tall, from its main three-quarter view **and** from its side view. Two models in the same category must not share a silhouette (judged at 64 px).
- **S2 (shape hierarchy).** Big / medium / small masses cover about 60 / 30 / 10 % of the silhouette area (±10). There are never more than 7 medium masses.
- **S3 (heroic proportions):**
  - trunks are 1.3–1.6× a realistic thickness for the crown;
  - doors are 1.25–1.4× the avatar height (avatar ≈ 5 studs, so doors are 6.5–7 studs);
  - lanterns, barrels and crates are 1.2× real scale;
  - roof pitch is 45–60°;
  - eaves overhang 0.6–1.2 studs;
  - creature heads are 30–45 % of body length for critters and 20–30 % for brutes and bosses.
- **S4 (edges of the silhouette):** organic silhouettes carry lobes or clusters (crowns ≥ 7 lobes, bushes ≥ 4). Hard-surface silhouettes carry at least 2 breaks per side (chimney, dormer, sign bracket, finial).
- **S5:** no perfect circles in a silhouette larger than 6 studs. Rims, plazas, hulls and canopies get 2–3 low lobes (±4–8 % of the radius) plus fine noise (±1–2 %).

### P2. Layered depth on every surface

- **D1 (max flat run):** no planar region is larger than **4 × 4 studs** near, or 8 × 8 mid, without a relief feature (course line, plank gap, trim, panel, tile row, crack, moss lip). Roof tile courses step every **0.6–0.9 studs**, with 0.05–0.10-stud lips.
- **D2 (bevels):** every hard-surface edge that faces the camera gets a chamfer of **4–6 % of the smaller adjacent dimension**, clamped to **0.04–0.25 studs**. That is 1 segment on props and 2 segments on hero pieces and building corners. Use `bevelBox` or a `rounded` profile; no razor edges remain.
- **D3 (offsets):** facades layer at least 3 depth planes (wall / frame / trim), each 0.15–0.6 studs apart. Window and door recesses are 0.25–0.45 studs deep. Sills and lintels protrude 0.1–0.25 studs.
- **D4 (thickness):** cloth, leaves, fins, sails, signs and roofs have real thickness: ≥ 0.06 studs for props and ≥ 0.15 for roofs and eaves. Single-sided planes are banned.
- **D5 (ground contact):** everything that stands on the ground has a foot: a flare, plinth, root, kerb or soil lip, 0.1–0.4 studs proud.

### P3. Material richness through per-vertex colour ("pixel-pack richness without pixels")

- **M1 (ramps):** colour comes only from the 5-step ramps in §3.1. A model uses ≥ 3 steps of each of its main materials.
- **M2 (baked light, in the generator and the forge):**
  - **Up-facing:** +6–10 % luminance on normals with y > 0.6.
  - **Convex edges:** +6–10 % luminance; this is the edge wear.
  - **Crevices and AO:** concave or occluded vertices are darkened to **0.55–0.75×** (replacing today's 0.86 floor).
  - **Contact band:** 0.3 studs at ground contact, darkened to 0.7×.
- **M3 (mottling):**
  - two noise octaves per material: macro at 3–6-stud wavelength, ±6–10 % luminance; micro at 0.5–1-stud wavelength, ±3–5 %;
  - hue jitter ±4°;
  - micro mottling only where the vertex density supports it (M5).
- **M4 (pattern seams):** brick / mortar, tile / gap, plank / gap, scale / skin and trim / base are **separate colour families**, so they keep sharp seams. Each pattern must also carry ≥ 0.03 studs of real relief, so it survives the smoothing bar.
- **M5 (vertex density):** surfaces within near range that are larger than 4 studs² carry ≥ 1.5 vertices per stud along both axes, so M2 and M3 have vertices to live on. Big flat triangles (> 6 studs²) are banned on near-range surfaces: they cause the roof "stains" in `buildings-kit.png`.
- **M6 (material identity without textures):**
  - **metal:** high-contrast ramp (≥ 50 L* span), cool hue, sharp edge highlight;
  - **wood:** warm, banded along the grain every 0.3–0.6 studs;
  - **stone:** cool and chunky, macro patches with moss on top faces only;
  - **cloth:** soft, low-contrast (≤ 30 L* span) with folds as geometry;
  - **crystal:** saturated core, pale tips, Neon only in inserts (P4 G2).

### P4. Value structure and colour zoning

- **V1:** each model has three value groups (dark / mid / light), and the darkest and lightest 10 % of its surface area are **≥ 45 L*** apart. Hero pieces need ≥ 55.
- **V2:** roof against wall ≥ 20 L* apart; path against grass ≥ 12 L*; foliage top against underside ≥ 25 L*; doorways and windows against wall ≥ 30 L* darker by day.
- **V3 (region key):** each biome declares a value key (§3.2): high-key (mean L* 55–70), mid-key (45–55) or low-key (30–45). A scene's mean L* in the render must fall inside its key.
- **V4 (saturation bands):** each biome has an environment S range and an accent S range (§3.2).
  - Saturated accents (S > 70 %) cover ≤ 10 % of a scene's pixels and ≤ 15 % of a model's surface.
  - Pure white (L* > 97) and pure black (L* < 5) are banned outside Neon.
- **G1:** each island uses one hue family for 70 % of the surface area, one secondary family for 20 % and one accent for 10 %.
- **G2 (emissive):** Neon covers ≤ 4 % of a model's surface and is reserved for: eyes, runes, crystal cores, lantern panes, ore sparkles and the existing crack crystals.

### P5. Detail density by distance and LOD

- **R1 (near, < 40 studs):** ≥ 6 features per 4 × 4-stud patch on hero faces (building ground storeys, props, creature faces); ≥ 3 elsewhere.
- **R2 (mid, 40–150 studs):** detail must collapse into readable value groups. A squint test at 25 % scale still shows windows, roof courses as a texture, and trim lines.
- **R3 (far, > 150 studs):** silhouette plus three value groups only. Far LODs keep the silhouette within **3 %** of the near outline (measured on the 64 px fill) and the same mean colour within 4 L*.
- **R4:** every shape over 1,500 triangles that is drawn beyond 40 studs gets a `<Name>Far` LOD of ≤ 30 % of its triangles. This **includes buildings**, which have no far LOD today.

### P6. Light and atmosphere that sculpt form

Use the §5 values. Models must hold up under them: no surface may depend on lighting to separate parts that are already the same value.

### P7. Composed places

This is §8's rules: a landmark hierarchy, clustered dressing, ground variation and path hierarchy.

### P8. One rendering language

- **L1:** no visible primitive Part with a Roblox material may sit next to forged art within the same view (a 60-stud radius around any player route). Every visible block, slab, disc or ball either becomes a forged shape (meshSlot proxy, 1 part, or client dressing at 0 parts) or is hidden by forged dressing.
- **L2:** where a primitive must stay visible (colliders that double as visuals), it uses `SmoothPlastic` and a §3 palette colour. The Tier B textures (§4) are applied only through the shared MaterialVariant set.
- **L3:** Neon is only for G2 uses. `Glass` is only for windows and lantern panes, and only if it is the forged pane mesh.

---

## 3. Palette system (original)

### 3.1 Material ramps

Each ramp runs from step 1 (deepest shadow) to step 5 (highlight), with hue shifting from cool shadows to warm highlights.

- Adjacent steps differ by 10–16 L*.
- Shadow steps rotate 8–20° toward blue-violet.
- Highlights rotate 5–15° toward yellow.
- Saturation peaks at step 2–3.

| Material | 1 | 2 | 3 (base) | 4 | 5 |
|---|---|---|---|---|---|
| Stone, cool | `2E3140` | `4A4E5E` | `6E7280` | `9A9CA3` | `C9C7C0` |
| Stone, warm (sandstone / limestone) | `4A3A34` | `7A6250` | `A88E6E` | `CDB892` | `EEE0BC` |
| Basalt / dark rock | `1C1A22` | `2E2B36` | `45414C` | `625C66` | `8C8488` |
| Marble | `6A6478` | `9C96A8` | `C8C2CC` | `E2DDDC` | `F6F1E8` |
| Timber (dark) | `2E1E1A` | `4E3226` | `74503A` | `9C7452` | `C7A177` |
| Planks (pale) | `4A3428` | `7A5A40` | `A6825C` | `C9A879` | `E6CFA0` |
| Bark | `251A1A` | `3E2A24` | `5C4232` | `7E6046` | `A4865E` |
| Plaster | `8E8270` | `B2A48C` | `D4C8AE` | `EAE0C8` | `FAF4E4` |
| Roof, terracotta | `3E1E22` | `6E2E2A` | `9E4634` | `C8684A` | `E8986C` |
| Roof, slate blue | `1E2636` | `2E3C54` | `445A78` | `6A84A0` | `9CB4C8` |
| Roof, moss green | `1C2A26` | `2C4A3A` | `3F6B4C` | `5E9062` | `90BA84` |
| Roof, thatch | `4A3820` | `7A5C2C` | `A8843E` | `CFAE5C` | `EDD58A` |
| Foliage, temperate | `1C3328` | `2D5236` | `46763E` | `6F9E48` | `A8CC66` |
| Foliage, deep pine | `14262A` | `1F3B38` | `2F5646` | `4A7856` | `7AA270` |
| Foliage, ember / autumn | `3A1E1C` | `6E2E22` | `A6482A` | `D9773A` | `F2AE5E` |
| Foliage, blossom | `5A2E48` | `8E4A6A` | `C47490` | `E8A2B4` | `FAD2DA` |
| Grass ground | `2A4230` | `3F6338` | `5C8A42` | `84B055` | `B5D47A` |
| Dirt / soil | `3A2A24` | `5E4434` | `86644A` | `A88A64` | `CDB48A` |
| Sand | `7A6A50` | `A8946E` | `CDB98C` | `E4D4A8` | `F4EACA` |
| Snow / ice | `6C7C96` | `98A8C0` | `C4D2E2` | `E4EEF6` | `F6FAFF` |
| Iron / steel | `1E2228` | `363C46` | `58606C` | `8A929C` | `C8CED4` |
| Brass / gold | `4A2E14` | `7E5420` | `B88A32` | `E2B84E` | `FFE69A` |
| Copper | `3A1C14` | `6A3020` | `A0522E` | `CC7A44` | `EEAE78` |
| Cloth, crimson | `3A1420` | `6E2230` | `A33440` | `D2584E` | `F0907A` |
| Cloth, navy | `1A1E3E` | `2A3670` | `3E56A0` | `6080C8` | `9EB8EA` |
| Cloth, forest | `16281E` | `24442C` | `3A6440` | `5C8A58` | `92B884` |
| Leather | `2A1A16` | `4A2E22` | `6E4630` | `946444` | `BC8E62` |
| Water (deep → foam) | `0E2A40` | `1A4A66` | `2A7290` | `4CA0B8` | `9ADCE0` (foam `F2FAF8`) |
| Crystal, aether teal | `0E3A44` | `1E6C78` | `34A8AA` | `72E0D0` | `D2FFF4` (Neon core) |
| Crystal, void violet | `2A1848` | `4E2C86` | `7A4CC2` | `AE84F0` | `E2D0FF` (Neon core) |
| Crystal, ember | `3A1008` | `7A2410` | `C24A1C` | `F08A3A` | `FFD08A` (Neon core) |
| Bone / horn | `4A4034` | `7A6C58` | `A8987C` | `D4C6A6` | `F0E6CE` |
| Skin / creature hide (tint carrier) | tint × 0.45 | tint × 0.7 | tint | tint lightened 25 % | tint lightened 50 % |

Tinted shapes (`TINT`, `TINT_DARK`, `TINT_LIGHT`) keep the existing mechanism. The forge derives steps 1, 2, 4 and 5 from the tint with the hue-shift rule above (a code change in `vertexColors`; see WP0 in §6.3).

### 3.2 Biome palettes

These are the anchors. Each biome uses the §3.1 ramps, re-pointed to these hues. The existing `Data.RegionArt` palettes in `shared/GameData.lua` are kept as the accent / glow anchors.

| Region (id) | Key / mean L* | Env S / accent S | Ground | Dominant (70 %) | Secondary (20 %) | Accent (10 %) | Glow | Path material |
|---|---|---|---|---|---|---|---|---|
| Compass Quay (Hub) + Guild Terrace, Warden Reach | mid / 50–58 | 25–50 / 60–80 | grass `5C8A42`, cobble `8E8576` → `B2A890` | warm limestone `CDB892` / plaster `EAE0C8` | terracotta roofs `9E4634`, slate roofs `445A78` | brass `DBAD65`, crimson cloth `A33440` | aether `9DF3D7` | cobble with dark joints, kerbs `6E7280` |
| Sunwheel Downs, Mosswake, Meadow Reach (Meadow) | high / 58–68 | 45–70 / 70–85 | grass `84B055` / `5C8A42` | meadow green `6F9E48` | wheat `E9C46A`, thatch `CFAE5C` | blossom `E8A2B4`, poppy `D2584E` | `FFE08A` | packed dirt `A88A64` with grass verge |
| Brassfall Cay, Cinder Shelf (Quarry) | mid / 45–55 | 20–40 / 80–95 | ochre scree `A88E6E` / `7A6250` | quarry stone `9C9682` | basalt `45414C`, copper `A0522E` | ember `FF8A3D` | `FFB86B` | gravel and timber-edged ramps |
| Skyreach Heights | high / 62–72 | 10–30 / 50–70 | snow `E4EEF6`, blue shadow `98A8C0` | pale stone `96ACAB` | deep pine `1F3B38` | teal `39898E` | `BFF4FF` | flagstone with snow shoulders |
| Windpine Grove | low / 35–45 | 35–60 / 55–70 | needle litter `5E4434`, moss `46763E` | deep pine `2F5646` | bark `5C4232`, fern `6F9E48` | sunshaft gold `E8D98E` | `9BD18B` | soft earth with root steps |
| Gloomhollow Caverns (+ Shardhollow) | low / 28–40 | 15–35 / 60–90 | slate floor `2E3140` / `3A3F52` | blue-violet stone `4A4E5E` | mushroom caps `7A4CC2` | violet `B59CFF` | teal `7FD3C4` | glowing moss stepping stones |
| Tidewater Shoals | high / 60–70 | 40–65 / 65–85 | sand `CDB98C` / `E4D4A8` | sand and driftwood `A6825C` | shallows `2A7290` / `4CA0B8` | coral `E76F7B` | `5EC8D8` | plank boardwalks over sand |
| Tempest Spire | mid-low / 38–48 | 10–30 / 50–75 | storm grass `56705A` | slate `4A5266` | wet stone `323846` | storm blue `BFD7FF` | `8FB8D6` | wet flagstone (high specular) |
| The Shattered Crown | mid / 48–58 | 15–35 / 60–85 | marble dust `C8C2CC` | marble `E2DDDC` | void stone `6E6A8C` | gold `F2D27A` | violet `B59CFF` | marble slabs with gold inlay lines |
| Wayfarer's Rest (Home) | mid-high / 55–62 | 35–55 / 60–75 | grass `84B055` | meadow green `6F9E48` | warm timber `9C7452` | hearth red `C8684A` | `FFD38A` | stepping flagstones |
| Hollow Observatory (dungeon) | low / 30–40 | 10–25 / 60–80 | worn marble `9C96A8` | cool stone `4A4E5E` | brass `B88A32` | starlight `D2FFF4` | `9FF5FF` | inlaid floor tiles |
| Lairs | low / 22–34 | 15–35 / 80–95 | basalt `2E2B36` | dark rock `45414C` | dried blood-rust `6E2E22` | stance colour | per stance | cracked basalt |
| Hollow Crypts | low / 28–38 | 5–20 / 40–60 | grave earth `3E2A24` | bone stone `7A6C58` | moss `2C4A3A` | candle `F2AE5E` | `9FF5FF` (spirit) | sunken stone slabs |

Each region's tree species and tint pairs (`shared/TerrainArt.lua` `T.Regions`) must be re-pointed to these values (WP2).

---

## 4. Texture strategy (decision)

### 4.1 Options considered

| Option | What it is | Pros | Costs and risks (phones first) |
|---|---|---|---|
| **A. Richer per-vertex colour + geometry detail** (current pipeline, upgraded) | The rules of P2 / P3 / M1–M6; generator-baked AO and curvature; pattern families; vertex density where it matters | No assets to upload or moderate; deterministic and headless-testable (verify-mesh, renders); works on every device; already integrated in the five forge pools; no UVs needed | More vertices on near surfaces (+15–35 % triangles for the categories that need M5); catalog caps must rise; detail finer than about 0.5 studs is impossible |
| **B. Uploaded tiling detail textures as MaterialVariants** (static primitives, and forged meshes only after UVs exist) | 4–6 original grayscale or low-chroma 512² tiles (cobble, plank, plaster, stone, thatch, bark), uploaded once, set in MaterialService | Real micro texture with mipmaps and compression; cheap on GPU; fixes P8 for the primitives that must stay | Needs an authorised upload (API key with asset write, or one Studio import); `MaterialVariant` authoring properties are plugin-security, so they must be baked into the place file; forged meshes have **no UVs**, so the textures would need a generator change (box-projected UVs) plus per-material submeshes (×2–3 instances); tiling-origin quirks |
| **C. Runtime EditableImage textures** (MeshPart texture or `CreateSurfaceAppearanceAsync`) | Generate maps on the client | No upload | Strict client memory budgets shared with our five EditableMesh pools (the one 128² GUI EditableImage already hit a budget warning); no mipmaps (shimmer at distance); runtime SurfaceAppearance uses up to 12× GPU memory; still needs UVs; the rollout status is inconsistent in Roblox's own post; unsafe for phones |
| **D. Full PBR SurfaceAppearance on imported meshes** | An authored UV and texture pipeline (Blender), uploaded | Best close-up fidelity | Abandons the code-authored, testable pipeline; needs an upload pipeline, UV work for 340 shapes and a new verification story; large download; out of scale for this team |

### 4.2 Recommendation

**Adopt A now for everything (Tier A). Add B later only for static primitives and a few hero surfaces (Tier B), once the owner authorises an asset-upload path. Do not use C or D.**

Reasons:

- A is the only option that works on phones today inside the existing pools. It keeps the headless verification that QC relies on, and it fixes the actual root causes in §1.5: flat planes, mid-value mush, missing AO and edge wear, a diffusion rule that erased pattern, and primitives. None of those is a "no textures" problem. The SkyBlock packs work at 16 px per block: their richness comes from contrast, ramps and silhouette, all of which vertex colour can carry at our near range.
- B is worth it only where a primitive must stay visible: paths, plazas, kerbs and the remaining collider-visual parts. It makes those match the forged world instead of Roblox's realistic defaults.
- C breaks the phone budgets.
- D breaks the pipeline.

Tier A costs and budgets (lead decisions needed, tracked in WP0):

- **Generator:** bake AO by hemisphere sampling (16–32 rays per vertex, at generation time, so there is no runtime cost); compute curvature for edge wear; support pattern families (M4); apply a ramp hue shift to tints. The forge's `vertexColors` changes to apply the baked per-vertex AO and wear, carried as a per-vertex luminance array in the catalog (about +1 byte per vertex).
- **Smoothness diffusion:** the "in-family step ≤ 0.05 / 0.06" rule (verify-mesh A1) and the wall "≤ 0.08" rule stay **within** a family. Pattern families are exempt by declaration, and their seams must sit on geometric relief (M4) so no facet artefacts return.
- **Triangles:**

  | Pool | Today | Target |
  |---|---|---|
  | Building near | ≤ 2,400 | ≤ 4,000 (new `Far` ≤ 1,000) |
  | World prop | ≤ 1,500 | ≤ 2,500 |
  | Creature core | ≤ 2,400 | ≤ 3,000 (boss ≤ 3,400) |
  | Desktop placed | 900k | unchanged |
  | Phone placed | 150k | unchanged |

  Phones still use the far LOD beyond 40 studs and for any near shape over 3k, so phone placed triangles rise by less than 10 %. verify-mesh's phone tour must still pass at ≤ 85 % placed.
- **Catalog caps:**
  - WorldCatalog 2,850 → about 3,600 KB;
  - CreatureCatalog 1,200 → about 1,600 KB;
  - OutfitCatalog and TerrainCatalog +25 %.

  All catalogs are lazily decoded, so the cost is download size, not memory. The alternative is a tighter vertex packing (quantised 12-bit positions), which WP0 should evaluate first.

Tier B prerequisites (owner action):

1. Create an Open Cloud API key with Assets **write** for the creator. This is a separate secret from `ROBLOX_API_KEY` unless the owner widens that key.
2. Upload the tiles once, either through a new manual workflow step that POSTs `art/textures/*.png` as Decals and records the **image** asset ids, or through a one-time Studio import.
3. Commit the ids to a Lua table.
4. Bake the MaterialVariants into the place file (they are plugin-security properties).
5. Leave the build's offline verification unchanged: an absent id falls back to SmoothPlastic and the palette colour.

Never print or log the key.

---

## 5. Lighting, atmosphere and post-processing

All values go through `shared/LightingProfiles.lua`. It is the only writer (§35); `lighting.client.lua` stays the director. These are **proposed BASE changes**; region profiles keep their identity but inherit the stronger base. Bloom threshold stays above 1.2, so white sign and nameplate text never blooms (the §35 rule is > 1).

| Field | Today (BASE) | Proposed BASE | Why |
|---|---|---|---|
| Brightness | 2.6 | **3.0** | crisper sun / shade split for P4 |
| ExposureCompensation | 0 | **−0.05** | keeps highlights off white at the higher brightness |
| Ambient | `3A4150` | **`343A4A`** | deeper indoor and occluded darks |
| OutdoorAmbient | `7D8A9C` | **`6E7C94`** | more value contrast between sun and shadow |
| ColorShift_Top | `FFE6C4` | **`FFE2B8`** | warmer key light (warm lights / cool shadows) |
| ColorShift_Bottom | `26303F` | **`2A3550`** | cool bounce |
| EnvironmentDiffuseScale | 0.5 | **0.85** | sky colour wraps smooth forms (stylised PBR look) |
| EnvironmentSpecularScale | 0.3 | **0.55** | SmoothPlastic picks up sky sheen on rounded forms |
| ShadowSoftness | 0.3 | **0.18** | shapes read through crisper cast shadows |
| GeographicLatitude (project) | 38 | **41** | slightly longer shadows across plazas |
| Atmosphere Density | 0.24 | **0.30** | distant isles separate in value |
| Atmosphere Offset | 0.1 | **0.25** | keeps the near 150 studs clear, fades the far ones |
| Atmosphere Color | `C9D8E6` | **`C6DCEE`** | |
| Atmosphere Decay | `7186A6` | **`6C88B4`** | |
| Atmosphere Glare | 0.3 | **0.4** | |
| Atmosphere Haze | 0.7 | **1.2** | aerial perspective: far isles lose about 25 L* of contrast |
| Bloom Intensity / Size / Threshold | 0.3 / 20 / 1.5 | **0.4 / 24 / 1.25** | Neon inserts and lanterns glow; text stays clean |
| SunRays Intensity / Spread | 0.045 / 0.45 | **0.08 / 0.6** | light shafts through canopies (shader-pack feel) |
| ColorCorrection Brightness / Contrast / Saturation | 0 / 0.1 / 0.08 | **0.02 / 0.16 / 0.18** | punchier grade, as the packs do |
| ColorCorrection TintColor | `FFF6EA` | **`FFF2E2`** | |
| Clouds (under `workspace.Terrain`, not Lighting) | none | **Cover 0.5, Density 0.55, Color `F4F7FF`** | moving cloud layer below the isles; cheap. Owned by the director as a new managed object (lead decision: §35 currently creates no Clouds) |
| Sky | default | **StarCount 3000, SunAngularSize 16, MoonAngularSize 9, CelestialBodiesShown true** | no skybox images (Tier B could add an original one) |

Per-region deltas, applied on top of the existing profiles:

- **Meadow:** Saturation +0.04, Haze −0.3.
- **Quarry:** Contrast +0.04, Glare 0.6, Haze 1.6.
- **Skyreach:** ExposureCompensation 0, ColorShift_Bottom `5A6E9A` (blue snow shadows), Saturation −0.06.
- **Windpine:** SunRays 0.14 (canopy shafts), Density 0.36.
- **Gloomhollow:** keep its low key; Bloom 0.6 / 1.2 so violet and teal inserts sing; Saturation −0.04 on the environment.
- **Tidewater:** EnvironmentSpecularScale 0.7 (wet sand, water).
- **Tempest:** Saturation −0.12, Contrast +0.06; Haze 1.8.
- **Crown:** Glare 0.6; TintColor `F6EEFF`.

Night keeps the §35 NIGHT table with Bloom 0.55 / 1.2.

Tiers stay as in §35:

- **High:** everything above.
- **Balanced (phone default):** GlobalShadows on; Bloom ×0.8; SunRays **off** (phones); Saturation and Contrast as High, because grading is cheap.
- **Performance:** no post effects, plus the ambient lift. Clouds are off on Performance.

verify-lighting must be updated for the new BASE (its readable-ambient floor of 0.3 must still hold for the darker OutdoorAmbient). Gloomhollow nights are the binding case.

---

## 6. Model inventory, reference specs and work packages

### 6.1 Inventory

There are **340 authored shapes**, counted from the registration calls in the generators (342 OBJ files in `art/`).

| Source file | Catalog | Shapes | Breakdown |
|---|---|---|---|
| `art/generate-props.cjs` (inline `shape` / `icon`) | PropCatalog | 46 | 18 legacy sculptures / items (AetherCrystal, WindpineCrown, Surveyor, Pickaxe, Blade, Lantern, TimberBundle, Moonbloom, Fish, Tonic, VaultChest, FloatingIslet, AlloyIngot, AetherIngot, Skyplate, ObservatoryArch, EclipseAstrolabe, ObservatorySentinel), 27 item icons (Sword, Helm, Chestplate, Greaves, Boots, ForgedPickaxe, Hatchet, Rod, Hoe, OreChunk, Log, Finfish, CropSheaf, Ingot, Potion, Meal, Feast, Ring, Charm, Amulet, Circlet, Seal, PetEgg, DustPile, EssenceOrb, Feather, HideRoll), OreCluster |
| `art/world-shapes.cjs` | WorldCatalog | 43 | lamps 4, stations 5, bridge parts 2, statues 5, warp 1, stall 1, props 3, signs 5, ship 1, towers 4, pier 1, agility 7, traps 3, water 1 |
| `art/region-shapes.cjs` | WorldCatalog | 19 | hulls 5, bridges 3, landmark towers 5 + WindmillSails, kit props (FenceRun, BannerPole, TwinLantern, CargoStack, HayCart) |
| `art/beacon-shapes.cjs` | WorldCatalog | 6 | TravelBeacon (+Basalt, Crystal, CrystalDormant, Rings), SkywardVentPad |
| `art/rune-shapes.cjs` | WorldCatalog | 3 | BindingAltar, GuardianPortal, RiftMonolith |
| `art/ship-shapes.cjs` | WorldCatalog | 11 | Skiff / Sloop / Galleon hulls, ShipMast, ShipHelm, DeckCannon, SkyDock, HarbourBoard, MooringBollard, ShipwrightSlip, ChartBuoy |
| `art/colosseum-shapes.cjs` | WorldCatalog | 3 | ColosseumFloor, ColosseumStands, ColosseumPillars |
| `art/crypt-shapes.cjs` | WorldCatalog | 2 | BarrowMound, CryptSarcophagus |
| `art/building-shapes.cjs` | WorldCatalog | 12 | TimberHouse, TimberTownhouse, TimberShopfront, StoneCottage, ThatchCottage, LogLodge, ShopHall, TavernHall, BankInterior, ShopInterior, TavernInterior, HallFurnishings |
| `art/world-organic-shapes.cjs` | WorldCatalog | 64 | 32 near + 32 far: trees 9 (Windpine, Emberoak, Starwood, Aetherheart, Meadow, Canopy, Palm, Dead, Glimmerbark), rocks 7 (Boulder, RockCluster, CliffPiece, RockOutcrop, Stalactite, SkyReef, SkyWreck), ores 4 (OreVein1–4), crops 5 (Glowcap, Bloom, Bush, Wheat, Bed), plants 4 (Bush, FlowerPatch, Glowshroom, CoralFan), nodes 3 (TreeStump, DepletedRock, TilledSoil) |
| `art/creature-shapes.cjs` | CreatureCatalog | 65 | 29 cores (incl. Warden, Blob), 5 pets, 26 limbs, 5 overlays; 33 rigs |
| `art/outfit-shapes.cjs` | OutfitCatalog | 35 | 12 hats / hoods, 7 torso layers, 16 hand props |
| `art/terrain-shapes.cjs` | TerrainCatalog | 31 | clutter 6, rocks 2, shrubs 3, tree species 7 + 7 far, cliff dressing 4, satellites 2 |
| **Procedural (code, not shapes)** | `shared/TerrainArt.lua` | — | forged ground tops, forged cliff walls, path ribbons (new), crack crystals placement |

### 6.2 Category reference specs

Rules shared by every category:

- P1–P8 apply.
- "Tris" are near / far.
- "Palette" points to §3.
- Every organic category must also still pass the organic bar.
- Every hard-surface category must pass D2 (bevels).

| Category (shapes) | Target silhouette | Proportions | Required detail features | Palette | Tris near / far | LOD |
|---|---|---|---|---|---|---|
| **Island hulls** (IslandCliff, IslandCliffBare, IslandKeel, IslandKeelCrystal, IslandKeelEmber) + forged walls | Inverted, craggy mountain, **not a bowl**: 3–5 stepped tiers of overhanging rock, a lobed rim (S5), a keel that breaks into 4–9 hanging spurs of varying length (longest 0.6–0.9 of keel depth) | wall: keel depth 0.5–0.9 R; tiers 0.15–0.25 of depth each | strata courses as **real ledges** 0.2–0.6 studs (D1), soil and turf lip with hanging roots, 2–3 colour strata families (M4), crevice AO to 0.55, moss on up-facing ledges, crystal / ember / ore specks as G2 inserts on themed keels | biome stone + dirt ramps | hulls ≤ 3,000 / 1,200; walls per §54 grid at High | catalog hull = far; forged wall near |
| **Terrain clutter** (GrassTuft, MeadowGrass, FlowerSprigs, Pebbles, MushroomCluster, ShardCluster) | clumps, never single stems; a dome outline | 0.6–1.4 studs tall | root-to-tip ramp (step 2 → 5), 3–5 blades per tuft at varied tilt, flower heads in accent colours | biome ground / foliage | 150–900 | radius per §54 tier table |
| **Shrubs and rocks** (LeafyBush, Fern, ReedClump, MossStone, StoneOutcrop) | lobed (≥ 4 lobes), grounded with a foot | bush width 1.2–1.6× height | leaf-cluster lobes, moss caps on top faces only, crevice AO, contact band | foliage / stone ramps | 300–1,600 | — |
| **Tree species** (BroadleafTree, BlossomTree, WillowTree, SpirePine, SnowPine, MushroomTree, CrystalTree; world trees Windpine, Emberoak, Starwood, Aetherheart, Meadow, Canopy, Palm, Dead, Glimmerbark) | **Clustered** crowns: 7–12 lobes with gaps that show the sky; no lollipops; a distinct outline per species (round, conical tiers, drooping, umbrella, spire, fan) | trunk 1.3–1.6× (S3); flared roots 1.5–2× trunk radius; crown 0.55–0.7 of total height (pines 0.8) | 2–4 visible branches entering the crown, a crown underside ≥ 25 L* darker (V2), bark grain bands, root flare, leaf-tip highlight, hero variants at 1.8–2.6× | species foliage ramps per biome | 2,500–4,000 / 600–1,200 | Far at 40 (phone) / 150 (desktop) |
| **Cliff dressing** (HangingRoots, VineCurtain, CrystalVein, CrackCrystal) | hanging curtains with ragged, uneven tips | length 2–6 studs | tapered strands, root knots, crystal facets with Neon core inserts only | bark / foliage / crystal | 300–2,000 | — |
| **Satellites** (SatelliteRock, SatelliteRockBare, FloatingIslet) | mini-hulls with the same tiered language as the main isle | 6–20 studs | grassy cap with a lip, 2–3 hanging spurs, roots | as host biome | 1,200–3,000 | — |
| **Rocks and ores** (Boulder, RockCluster, CliffPiece, RockOutcrop, Stalactite, OreVein1–4, OreCluster, DepletedRock) | chunky planes, broken into 3–6 big facets **smoothed** (bevel the facet edges 0.1–0.3 studs), not potato blobs | width 1–1.6× height | macro patches, moss top, ore crystals as clustered inserts (3–7) with Neon cores ≤ 4 %, depleted state visibly darker and cracked | stone ramps + ore crystal ramps | 1,500–4,000 / 400–1,200 | Far |
| **Reef and wreck** (SkyReef, SkyWreck) | asymmetric, a single dominant mass | per §56 | coral stands, hanging moss, torn sail with thickness | Tidewater / timber / cloth | ≤ 4,000 / ≤ 1,200 | Far |
| **Crops and plants** (CropGlowcap, CropBloom, CropBush, CropWheat, CropBed, Bush, FlowerPatch, Glowshroom, CoralFan, TilledSoil, TreeStump) | a bed reads as a **planted pattern** (rows) at mid range | bed 4 × 4 studs | soil furrows with real relief (≥ 0.08), a kerb, plant heads in accent colours, a growth-stage variance of ±15 % height | Meadow ramps | 1,500–3,800 / 600–1,200 | Far |
| **Buildings, facades** (TimberHouse, TimberTownhouse, TimberShopfront, StoneCottage, ThatchCottage, LogLodge) | steep roofs (45–60°), ≥ 2 roof breaks (dormer, chimney, cross-gable), jettied or stepped storeys | door 6.5–7 studs; storey 7–9 studs; eaves 0.6–1.2 | tile / shingle / thatch courses every 0.6–0.9 studs with lips (D1); ridge caps; bargeboards with thickness; quoins and plinth bevels; recessed windows 0.25–0.45 deep with sills, shutters and boxes; timber frames proud 0.12–0.2; plaster macro mottling; contact AO band; ≥ 3 depth planes (D3) | Hub / biome roof ramps + plaster / timber / stone | **≤ 4,000 / ≤ 1,000 (new Far)** | Far at 120 (phone) / 250 (desktop) |
| **Halls and interiors** (ShopHall, TavernHall, BankInterior, ShopInterior, TavernInterior, HallFurnishings) | the same facade rules outside; inside, a darker key (V2) with warm pools | per §40 frames (fixed: colliders depend on them) | floor boards with gaps, panelling, rugs with border patterns, furniture with bevels, chandeliers with Neon candle tips | interior warm ramps | ≤ 4,000 each | interiors are near-only (14 studs on phone, §40) |
| **Landmark towers** (CompassTower, Windmill + WindmillSails, Caldera, CrystalSpire, Observatory, Lighthouse, Crane, StormPylon, StormSpire) | **tier-1 landmark**: readable at 600 studs; ≥ 3× the tallest nearby roof; a unique crown shape per region | base : shaft : crown ≈ 3 : 5 : 2 | base buttresses, banded courses, a balcony or ring at 2/3 height, a glowing crown element (G2), per-region trim material | region accent | ≤ 4,000 / ≤ 1,200 | Far; range 1,200 (§30) |
| **Monuments** (Statue, Obelisk, Waystone, RuinColumn, Column, ColosseumFloor / Stands / Pillars, BarrowMound, CryptSarcophagus) | stepped plinth + body + cap (three tiers always) | plinth height 0.15–0.25 of total | carved bands, weathering (chipped bevels, moss), inlay lines in accent, the colosseum seating as real steps | marble / stone + accent | 1,500–3,000 (colosseum pieces ≤ 4,000) / 30 % | Far |
| **Travel and rune structures** (TravelBeacon ×5, SkywardVentPad, BindingAltar, GuardianPortal, RiftMonolith) | a radial, symmetric dais; an orbiting or floating centrepiece | dais 1.5–2.5× avatar width | stepped dais with inlaid rings, brass bevels, crystal with a Neon core, rune grooves with real relief | marble / brass / crystal | 1,500–3,000 | — |
| **Bridges** (RopeBridge, StoneArchBridge, CrystalBridge, BridgePost, BridgeRail) | a sagging or arched span with readable rhythm | plank 0.8–1.2 studs wide, gaps 0.08 | individual planks with ±3° jitter, rope with real twist bands, arch voussoirs | timber / stone / crystal | ≤ 2,500 | Far for StoneArch |
| **Town props and stations** (StreetLamp, LampPost, HangingLantern, Torch, TwinLantern, Forge, Anvil, Hearth, Cauldron, Workbench, MarketStall, Crate, Barrel, Spyglass, FenceRun, BannerPole, CargoStack, HayCart, signs ×5, HarbourBoard) | chunky, 1.2× scale, silhouette breaks on top (S4) | — | bevels (D2), banding on barrels (hoops proud 0.04), plank gaps on crates, glowing panes as inserts, cloth with folds and thickness, contact band | timber / iron / brass / cloth | 600–2,500 | — |
| **Agility and traps** (AgilityPerch, ClimbNet, BalanceBeam, RopeSwing, LedgeWalk, ZipLine, SlideChute, SnareTrap, BirdPerch, SwarmBloom) | reads as gameplay: a clear grab surface in an accent colour | collider-matched (do not change frames) | rope twist bands, worn grips lighter (edge wear), anchor bolts | timber / rope / brass | 600–2,000 | — |
| **Harbour and ships** (SkiffHull, SloopHull, GalleonHull, Skyship, ShipMast, ShipHelm, DeckCannon, SkyDock, MooringBollard, ShipwrightSlip, ChartBuoy, FishingPier, FishingBuoy) | a sweeping sheer line, a high stern, visible keel fins (sky-craft) | hull length : beam 3.2–4 : 1 | strake planks every 0.5–0.7 studs with lips, a gunwale cap, brass fittings, sails with thickness and billow, deck planks | timber / cloth / brass | hulls ≤ 4,000 / 1,200; fittings 800–2,000 | Far for hulls |
| **Creature cores** (29 incl. Warden, Blob) | **unique silhouette per kind** (S1); no "stacked rings" bodies; a big-head critter, a heavy-shoulder brute | heads per S3; limbs taper 0.5–0.7 to the tip | real plate and scale relief (≥ 0.06 studs) on ≥ 30 % of the body; brow ridges; deep-set eyes with sockets (V2 dark) and a Neon iris; countershading ramp (dark back → light belly, 25–35 L* span); claws and teeth in the bone ramp | creature tint + bone / horn / socket | 1,800–3,000 (boss 2,400–3,400) | core-only LOD (renderer) |
| **Creature limbs and overlays** (26 limbs, 5 overlays) | limbs read in motion: joints visible | joint collars 1.1–1.2× limb radius | wing membranes with ribs, feather layers ≥ 2, fin rays; **tier overlays differ by material**: brute iron, elite bone and horn, boss gold with gems, world-boss gold + Neon runes + double crown | tint / bone / metal | limbs 300–1,600; overlays 700–2,600 | — |
| **Pets** (PetFlyer, PetQuad, PetShell, PetHopper, PetFloat) | big-head (40–45 % body), round, cute but detailed | — | eye sockets + Neon highlight, patterned markings as M4 families | tint | 1,200–1,600 | — |
| **NPC outfits** (12 hats, 7 torso, 16 props) | layered: ≥ 2 trim layers on every hat and torso piece | per §52 bone frames (fixed) | brim lips, band stitches (relief 0.03), buckles, cloth folds as geometry, props with bevelled metal and leather wraps | cloth / leather / metal ramps, `S.DYES` | 600–3,000 per piece; ≤ 6k / 8k per NPC | — |
| **Legacy sculptures** (ObservatoryArch, EclipseAstrolabe, ObservatorySentinel, VaultChest, Surveyor, WindpineCrown, Lantern, TimberBundle, Moonbloom, AetherCrystal) | as landmark or prop rules by size | — | as above | as above | ≤ 2,500 | Far if > 1,500 and seen beyond 40 |
| **Item icons** (27 icons + Pickaxe, Blade, Fish, Tonic, AlloyIngot, AetherIngot, Skyplate) | **pack lesson: one glance, one item**: a bold, unique silhouette at 32 px | slight 3/4 tilt, chunky | TINT faces for material (UI recolour), a top-left baked highlight, a dark rim on the silhouette | tint + fixed handle / glint | **≤ 120 (hard)** | — |

### 6.3 Work packages (6 parallel modeling teams, plus WP0 for the lead)

Effort points: hero = 4, large = 3, medium = 2, small = 1, far LOD = 0.5, procedural system = 8. Each package is about 85–100 points.

| WP | Team | Scope | Shapes | Effort |
|---|---|---|---|---|
| **WP0** (lead / tech art, before or alongside) | lead | Generator: baked AO and curvature wear, pattern families, the hue-shifted tint ramp, M5 density checks, far LODs for buildings; catalog cap raise or packing; verify-mesh rule updates (§4.2); preview renderer shadow / AO mode (§7.4); the §5 lighting values; the P8 primitive audit list | — | (enabler) |
| **WP1 Ground, Cliffs & Stone** | Environment | `TerrainArt.lua` ground colouring (§8.3), path ribbons (§8.4), forged-wall ledges and strata families; hulls ×5; terrain clutter / rocks / shrubs / cliff dressing / satellites (17); world rocks + far (14 incl. SkyReef / SkyWreck); OreVein1–4 + far (8); DepletedRock + far (2) | 46 + 3 systems | ≈ 98 |
| **WP2 Flora & Harvest** | Foliage | Terrain tree species + far (14); world trees + far (18); crops + far (10); plants + far (8); TreeStump, TilledSoil + far (4); `T.Regions` species tints re-pointed to §3.2 | 54 | ≈ 92 |
| **WP3 Architecture & Landmarks** | Architecture | Buildings 12 (+12 new Far LODs); region landmark towers + sails (6); world towers (4); monuments (5); bridges (5); colosseum (3); crypt (2); beacons (6); rune structures (3) | 46 (+12 far) | ≈ 100 |
| **WP4 Town Kit & Sky Harbour** | Props | Lamps (4), stations (5), stall, crate, barrel, spyglass, signs (5), agility (7), traps (3), WarpBeacon, region kit props (5); ships (11), Skyship, FishingPier, FishingBuoy | 48 | ≈ 88 |
| **WP5 Creatures** | Creatures | 29 cores, 5 pets, 26 limbs, 5 overlays; glow placement review in rigs (no rig pivot or hitbox changes) | 65 | ≈ 100 |
| **WP6 Characters, Items & Legacy** | Characters | 35 outfit pieces; 46 PropCatalog shapes (27 icons at ≤ 120 tris, 18 legacy sculptures, OreCluster); also the **P8 primitive replacements** WP0 lists for Gloomhollow's Grotto and the Shattered Crown arena, as forged meshSlot shapes or dressing (new shapes go into `region-shapes.cjs`) | 81 + replacements | ≈ 95 |

Order and dependencies:

1. WP0 lands its generator changes first (about 1 sprint) or behind a flag. All teams can start silhouettes and geometry immediately; colour polish waits for WP0.
2. WP1 and WP3 coordinate on wall / path seams.
3. WP5 must not exceed the creature pool until WP0 raises the CreatureCatalog cap.
4. WP6's Grotto replacement must keep the cave colliders: replace visuals only, and mark the old primitives `Dress.mark` or hide them locally.

Frozen interfaces, which no team changes: shape names, fit boxes (`meta.fit`), building frames (`BUILDING_KIT`: colliders, doors, windows), rig pivots / hip / hitbox / anchors, outfit bone frames, sway pivots, and the far-LOD naming `<Name>Far`. verify-buildings, verify-creatures, verify-npcart, verify-environment and verify-mesh must stay green.

---

## 7. Verification

### 7.1 Checklist (per shape, before review)

- [ ] `node art/generate-props.cjs && node art/generate-import.cjs && node art/import/verify-import.cjs` pass (triangle range, < 4,096 vertices, organic bar where applicable, fairing ≤ 2 %).
- [ ] `lune run verify-mesh.luau` passes, plus the category suite: `verify-environment`, `verify-creatures`, `verify-npcart`, `verify-buildings` or `verify-icons`. Or run the whole of `scripts/build.sh`.
- [ ] Frame, fit box, pivots and names are unchanged (frozen interfaces, §6.3).
- [ ] S1: the 64 px black-fill silhouette is unique within its category (attach the fill).
- [ ] S3 proportions and P2 D1–D5 are met (state the measurements in the PR).
- [ ] P3: ≥ 3 ramp steps per main material, AO darks present, edge wear present, no flat-colour region > 4 × 4 studs near.
- [ ] P4 V1 / V2 contrasts met, with numbers from the L* histogram of the preview.
- [ ] G2: Neon ≤ 4 % of the surface.
- [ ] A far LOD exists if required (R4) and its silhouette is within 3 %.
- [ ] Budgets: catalog caps and the phone tour (verify-mesh) still pass.
- [ ] Originality statement in the PR: "No external asset was used as a reference target."

### 7.2 Scoring rubric (reviewer, per shape or scene; 1–5 per pillar)

A score of **0 on item 0 fails the review outright.**

| # | Pillar | 1 (reject) | 3 (acceptable) | 5 (target) |
|---|---|---|---|---|
| 0 | Originality | resembles a named external asset | — | clearly our own |
| P1 | Silhouette | blob or lollipop; fails the 64 px test | recognisable, one break per side | unique, rhythmic, hierarchy 60 / 30 / 10, ≥ 2 breaks per side |
| P2 | Depth | flat planes, razor edges | bevels present; some planes > 4 × 4 | every surface layered (D1–D5), 3 depth planes |
| P3 | Material | one colour per material, stains | ramps used, AO present | 5-step ramps, AO, wear, macro + micro mottling, pattern seams |
| P4 | Value / colour | span < 30 L*, off-palette | span ≥ 45, palette matched | span ≥ 55 (hero), clear 3 value groups, accents ≤ 10 % |
| P5 | Distance | noisy at mid, pops at LOD | readable at mid | sharp near, grouped mid, silhouette-true far |
| P6 | Lighting fit | relies on lighting to separate parts | holds under High | holds under High, Balanced and night |
| P7 | Composition (scenes only) | uniform scatter, no landmark | landmarks present | §8 hierarchy, clusters, sightlines met |
| P8 | One language | visible primitives / Roblox materials | primitives restyled | none visible on the route |

Pass: no score below 3, mean ≥ 3.8, item 0 passed. Hero assets (landmarks, bosses, the hub buildings) need a mean ≥ 4.3.

### 7.3 Measuring

- **Silhouette fill:** render with `--angle three` and `--angle side` in the tools below, threshold against the background, and downscale to 64 px.
- **L* histogram:** convert the preview PNG to Lab with Pillow / numpy and report the 10th and 90th percentile L* over the model's mask, plus the share of pixels with S > 70 %. WP0 adds this as `--stats` on the renderers.

### 7.4 Render commands (headless previews)

Run these from the repo root. They need Node, Lune and Python 3 with Pillow and numpy, all available in this environment.

```sh
node art/generate-props.cjs && node art/generate-import.cjs          # regenerate OBJ masters and catalogs
python3 art/render-icons.py out.png TimberHouse StoneCottage:445A78 --cell 420 --columns 4   # any shape sheet (Shape[:TINT])
python3 tools/render-creatures.py out.png golem:D4A84B:boss boar:A0683D:critter --angle three
lune run tools/dump-npcs.luau /tmp/npcs.json 0 && python3 -I tools/render-npcs.py /tmp/npcs.json out.png
lune run tools/dump-environment.luau "Windpine Grove" /tmp/w.json && \
  python3 tools/render-environment.py /tmp/w.json out.png --eye -620,90,-260 --at -500,10,-160 --fov 50
lune run tools/dump-scene.luau "Compass Quay" /tmp/q.json && \
  python3 tools/render-town.py /tmp/q.json out.png --eye 95,70,95 --at 20,0,-5 --fov 50 [--night]
```

- The renders are Lambert or Gouraud without shadows, materials or Future lighting. WP0 adds a `--shade` mode (sun shadow map + hemispheric ambient + baked AO) so P4 / P6 can be judged offline.
- Final sign-off for P6 / P8 still needs a Studio capture at the three tiers (High, Balanced on a phone emulator, night).
- Required review set per package: one kit sheet per category; one in-context island render (day + night); for WP5, the bestiary, bosses and tiers sheets; for WP6, the townsfolk sheet.
- Store the curated renders in `docs/screenshots/` with the prefix `remodel-<wp>-`.

---

## 8. What the islands and towns need (for the layout team)

### 8.1 District composition

- **Compass Quay (hub):** a civic core of plaza + Compass Spire + Bank and Trade halls, and an inn on the main square. Around it sit 4–6 radial districts, each with one function and one dressing set:
  - Market Row: stalls, awnings, crates, cloth;
  - Smiths' Yard: forge, anvils, coal heaps, iron racks;
  - Harbour: docks, cargo, ropes, cranes;
  - Guild Terrace: banners, stations;
  - Gardens: planters, trellises;
  - Lamplighters' Lane: lamps, notice boards.

  Each district gets its **own roof colour** from the hub ramp set (terracotta, slate, moss and thatch rotate by district, not per house) and its own path material accent.
- **Region isles:** a hamlet core (3–7 buildings around a small plaza or well) near 0.6 R; the skill area (nodes, fields, fishing) in its own district; wilderness and danger at the rim; the landmark at the opposite side from the arrival bridge or dock, so the arrival view frames it.
- **Home islands:** keep the §40 spread (terrace, garden, yard, lookout), add one path loop, and keep the build disc flat and clean (player content is the hero there).

### 8.2 Landmark hierarchy

| Tier | What | Rule |
|---|---|---|
| 1 | Island landmark (Compass Spire, Sunwheel Mill, Voidglass Spire, Ember Caldera, Sunken Observatory, Storm Crown, Shoal Light, Broken Crown, Aetherheart) | ≥ 3× the tallest roof; visible and identifiable from **600 studs**; from any spawn or warp point at least **3** tier-1 landmarks of other islands are on screen; a unique crown shape and an accent glow at night |
| 2 | District landmark (inn sign tower, forge chimney, harbour crane, guild banner hall, garden pavilion, shrine) | ≥ 1.5× the surrounding roofs; one per district; visible from the district entrance |
| 3 | Focal prop (well, statue, fountain, notice board, market cart) | at every path junction and plaza; 3–5 per district |
| 4 | Dressing | clusters, §8.5 |

Gloomhollow currently has no readable tier-1 landmark: the Grotto drum hides it (§1.5). The Voidglass Spire must rise clear of the cave roof, or the roof must become an organic forged dome with crystal breaks (WP6 + WP3).

### 8.3 Ground variation

- ≥ 4 ground tones per island (grass light / dark, dirt, a biome patch such as moss, sand, snow or scree), in irregular patches **6–20 studs** across. No patch boundary is a circle.
- ≥ 1 non-grass patch (dirt, gravel, stone or flowers) per **400 studs²** of open meadow.
- Worn ground fans out 2–4 studs in front of every door, stall, station and node (the existing worn-dirt logic, widened).
- Height: the walkable range stays as §54 (feet sink ≤ 0.22). Add **terrace steps** of 1.5–4 studs (with forged retaining walls or slopes and ramps) on islands with R > 80, at least 2 levels per hub district edge. Plazas sit 0.3–0.6 studs above the street, with a kerb.
- Flower beds and verges: path edges carry a 0.6–1.2-stud verge of longer grass and flowers on Meadow, Hub and Home.

### 8.4 Path materials and hierarchy

- **Main roads:** 8–10 studs wide, with kerbs 0.3–0.5 studs, a lighter worn centre stripe (+8 L*) and a biome material (§3.2 path column).
- **Lanes:** 4–6 studs. **Trails:** 2–3 studs, with soft frayed edges and no kerb.
- **Path ribbons (new, WP1):** forged strips that replace the flat path parts visually. Path colliders stay.
  - Cobble and flagstone patterns are pattern families (M4) with 0.04–0.08-stud joints.
  - Near range is 1.5 vertices per stud; far range is a flat ramp colour.
  - Budget: ≤ 6k triangles per island at High, and 0 on Lite (the ground colouring carries the path there).
- **Junctions:** every junction gets a tier-3 focal prop or a widened circle 1.5× the road width.

### 8.5 Dressing density

- **Clusters, not scatter.** Each cluster has 1 large + 2–3 medium + 3–6 small pieces (crate stack, barrel, sack, broom), rotated within ±25°. 70 % of town props are in clusters.
- **Streets:** one cluster or lamp every 6–10 studs per side, alternating sides. Lamps every 14–18 studs on main roads.
- **Open town ground:** 2–4 props per 100 studs², excluding paths.
- **Forest:** trees in groves of 3–9 with clearings of 10–25 studs. Each region's tree share (§54) applies to groves, not cells. Every grove has an edge of shrubs and ferns.
- **Rims:** 1 cliff-dressing piece every 8–11 studs (as §54), with 2–3 hanging spurs per 40 studs of rim from WP1's hull rules. Waterfalls where a pond meets the rim.
- **Sky around isles:** 2–6 satellites per island (§54), plus 1 drifting flock or particle set per landmark (§50).
- The dressing must leave the §42 node clearances, prompts, paths, colliders and the part budget (4,000) untouched. All new dressing is client-local (`IsleDressing`) or `Dress.mark`-ed.

---

## 9. Sources

- Hypixel SkyBlock wiki: [Hub Island](https://hypixelskyblock.minecraft.wiki/w/Locations/Hub_Island), [The Park](https://hypixelskyblock.minecraft.wiki/w/The_Park), [Dwarven Mines](https://hypixelskyblock.minecraft.wiki/w/Dwarven_Mines), [Crimson Isle](https://hypixelskyblock.minecraft.wiki/w/Crimson_Isle).
- Resource packs: [FurfSky Reborn (Modrinth)](https://modrinth.com/resourcepack/furfsky-reborn), [FurfSky GitHub](https://github.com/furfsky/reborn), [Hypixel Plus (Modrinth)](https://modrinth.com/resourcepack/hypixel-plus), [Hypixel Plus (CurseForge)](https://www.curseforge.com/minecraft/texture-packs/hypixel-plus), [PacksHQ](https://modrinth.com/mod/packshq), [Dark Mode SkyBlock](https://modrinth.com/resourcepack/dark-mode-skyblock).
- Roblox: [EditableImage](https://create.roblox.com/docs/reference/engine/classes/EditableImage), [EditableImage support for SurfaceAppearance](https://devforum.roblox.com/t/in-experience-build-a-texture-editableimage-support-for-surfaceappearance/3866947), [PBR textures / SurfaceAppearance](https://create.roblox.com/docs/art/modeling/surface-appearance), [MaterialVariant](https://create.roblox.com/docs/reference/engine/classes/MaterialVariant), [Materials](https://create.roblox.com/docs/parts/materials), [EditableMesh data limits](https://devforum.roblox.com/t/where-to-find-editablemesh-data-limits/3313112), [EditableMesh memory budget](https://devforum.roblox.com/t/editable-mesh-memory-budget-reached/3469104), [Open Cloud assets usage](https://create.roblox.com/docs/cloud/guides/usage-assets), [Assets API](https://create.roblox.com/docs/reference/cloud/assets/v1).
- Repo: `docs/DEPTH-CONTRACT.md` §30, §35, §40, §48, §52, §54–§56, §59; `docs/HANDOFF.md`; `art/generate-props.cjs`; `forge.client.lua`; `shared/LightingProfiles.lua`; `art/textures/README.md`; `art/import/README.md`; `.github/workflows/publish.yml`; `docs/screenshots/*.png`.
