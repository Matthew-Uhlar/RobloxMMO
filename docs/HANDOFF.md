# Handoff: Aether Isles (for the next lead)

Written 2026-11-21 by the previous lead session. Read this first, then `docs/DEPTH-CONTRACT.md` (the interface contract, §1–30) and `PROJECT-STATUS.md`.

## 1. What the owner wants

An original Roblox MMO, **Aether Isles**: floating sky islands with Hypixel SkyBlock and Old School RuneScape mechanics, and the same skill intricacy and depth of progression. Keep adding content and depth until it is on their level. The owner's standing feedback, most recent first:

- **Art direction:** modern and detailed, closer to Hypixel than OSRS. **Never low-poly or flat-shaded.** Rich colour, glow accents, bold outlined display text.
- **Map:** make the map (Sky Chart warp map and minimap) much more detailed, in that modern style.
- **Fixed by the merge in §4, needs a check in Studio:** grass texture was clipping into the island rock.
- **Gameplay and UI:** weapons, picks and tools must be held in hand with physical swing animations. The inventory must be easy to reach. The UI should work like OSRS or SkyBlock and be fully overhauled. Player islands must be much larger. All signs must be appealing and detailed. Custom meshes everywhere (bridges, islands, signs) must be more detailed. Places need unique Aether Isles names, with quest-giving NPCs and basic MMO mechanics.
- **Earlier feedback:** islands too small, lighting buggy, signs and graphics need custom meshes, menus need an overhaul, every gather or interact needs swing and interact animations.
- **Originality:** all names, art and branding must be original. Use the wikis and videos for mechanics and feel only.
- **Reference material:**
  - `https://hypixelskyblock.minecraft.wiki/`
  - `https://oldschool.runescape.wiki/`
  - the owner's three videos, already studied; notes are in `docs/reference-notes/` (see §6)
  - the owner's screenshots, described in the reference notes

## 2. Repository, branch, PR, publishing

- **Repo:** `Matthew-Uhlar/RobloxMMO`.
- **Working branch:** `claude/pensive-maxwell-145p0c`. Commit and push only here.
- **Open PR:** [Matthew-Uhlar/RobloxMMO#5](https://github.com/Matthew-Uhlar/RobloxMMO/pull/5) (branch → `main`). It holds every wave since the first publish.
- **Do not merge it without the owner's explicit say-so.** Approval for the earlier PR #4 does not carry over.
- **Publishing:** merging to `main` triggers `.github/workflows/publish.yml`, "Publish Roblox place", which uses environment `roblox-production` and secret `ROBLOX_API_KEY` (universe 10777817254, place 73453386951995). The owner has published once (PR #4). After any publish, check the run and ask the owner to play-test.
- **CI:** "Build and verify", `.github/workflows/build.yml`, runs `build.ps1` on Windows.
  - `.gitattributes` forces LF line endings, because suites slice other suites' source by markers containing `"\n"`.
  - Keep that rule. CRLF checkouts broke CI once.
- **Commit trailer** (every commit):
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01FkUNqZEFYap7XtGbpVDhXd
  ```
  (Use your own session's attribution lines if your environment gives different ones.)

## 3. Build and test

```bash
export PATH=$HOME/.cargo/bin:$PATH   # Lune 0.11.1, Rojo 7.7.1 (cargo install ... --locked if missing)
./scripts/build.sh
```

- Runs `node art/import/verify-import.cjs`, then **30 Lune suites** (`verify-*.luau`), then `rojo build` → `Aether-Isles.rbxl` and `verify.luau`, which compiles and checks the scripts.
- Every suite must print `SUITE-END <file>`. Lune exits 0 on a coroutine that yields forever, so the build fails if any suite is missing its sentinel.
- `build.ps1` mirrors the suite list. **Add every new suite to both files.**
- **Generated art:** after editing `art/*-shapes.cjs`, run `node art/generate-props.cjs && node art/generate-import.cjs`. On merge conflicts in `art/import/*.glb` or `manifest.json`, regenerate instead of hand-merging.
- **Static world part budget:** 4000; 3,395 used as of §59 (world harness 3,367 incl. a home and a crew haven, plus 28 for the four Sky Colosseum arenas). §59 folds decorative primitives into client-local dressing (`Dress.mark` / `Dress.fold`, `shared/WorldDress.lua`, `dress.client.lua`); mark new non-colliding decor the same way. Asserted ≤ 3,500 in verify-world / verify-duels. Detailed shapes are forged on the client as EditableMeshes (`forge.client.lua`), so a `meshSlot` proxy costs one server part.

## 4. How the work is organised

- **The lead** owns the contract, `shared/GameData.lua` structure and `shared/Progression.lua`, and makes balance decisions.
- **Teams** are agents run with `isolation: "worktree"`, one feature each, with a precise brief: files, contract section, tests, a SUITE-END suite, docs. Each starts with `git merge --no-edit claude/pensive-maxwell-145p0c`.
- **Merging:**
  - `git merge --no-edit worktree-agent-<id>`.
  - **Conflict rule:** keep both sides.
    - In `GameData.lua`, team sections are appended just before `return Data`. Insert the section; never concatenate mid-function.
    - In the build script lists, take the union.
    - In the contract, keep the newer text and drop stale duplicates.
  - Then run a full build, commit and push.
- **Quality control:** an independent read-only review (`roblox-dev:roblox-reviewer`) runs after every merge, then a fix team handles all findings with a regression test per fix. Lead decisions are written into the fix brief and into the contract.
- **Recurring rules from past reviews** (check every new feature against these):
  - **No coin mints.** Every shop offer must have price per unit ≥ sell value × 1.3, and crafted item value ≤ input value.
  - **Shop purchases** go straight to `p.items`, never through `collect()`.
  - **Server-authoritative** verbs, validated and rate-limited, routed through `IsleAction` and `perform`.
  - **Rejoin-safe** and lease-safe saves. Every server teleport sets `FastTravelAt`.
  - **Day boards roll forward only** (guards against servers whose clocks are behind).
  - **`perkStats` stays within `Data.PerkBudget`** (300 Health / 125 Defense).
  - **Upgraded last copies** can't be sold, dropped or donated.
  - **Rewards go only to members present** who contributed, with idle and AFK removal.
- **Usage limits:** when teams stop with "hit your 5-hour limit", resume each with `SendMessage` after the reset. Don't start duplicate agents.

## 5. State at handoff

**Merged and pushed** (all 32 suites pass at pause). Contract sections:

| § | Systems |
|---|---|
| 11–19 | gear depth, mastery and garden, endgame, workers, pets, dungeon classes, prayer and thieving, treasure trails, slayer tasks |
| 20–25 | commissions, collection log and museum; minigames; crafting; dungeon endgame; exploration and factions; lair bosses |
| 26 | held items, hotbar and swings |
| 27 | big home islands |
| 28 | shared sign system |
| 29 | "Skyforge" UI: `shared/UiTheme.lua`, `hud.client.lua` satchel, gear and Sky Chart, sidebar, action bar, Menu grid |
| 30 | world art and regions: forged hulls and bridges, landmarks, 27 NPCs, 23 regional quests, warp scrolls |

- Since §30 was written, a grass-clipping fix landed in `island()` in `world.server.lua`: the foundation and cliff now sit below the meadow slab, and verify-world asserts this.

**Also merged at pause time** (32 suites pass). All three have since had independent QC reviews and fix rounds (merged and pushed). The live game was published from PR #5 before those fixes; publishing again needs the owner's go-ahead:

| Merged | What it is |
|---|---|
| UI overhaul QC fixes | All 24 findings: satchel drag and click bugs; M opens the Sky Chart; PlayerList core GUI off; the minimap setting hides the whole block; XP-drop lanes; tablet docking; short windows; `Gear.upgraded` guard on sell and drop; 12 lows. |
| §31 MMO features | `features.client.lua`, `verify-features.luau`: Isle Renown account level (perkStats `renown`, accessory slots at renown 10/25/50/100/150), Wayfarer's Path onboarding (11 steps since Polish, journal mode first; claimed via `guideClaim`), announcement toasts, shop quantity `:qty` 1–64, six Skyward Vents, Resonance (Magical Power templates, NPC Oriel Thrumwright). |
| §32 map art | `shared/MapArt.lua`, `verify-map.luau`: 3D ViewportFrame Sky Chart built from the real islands, plus region-tinted minimap plates. |
| §37 Beaconry | New 1-99 skill (23 skills): kindling with held strikers, bounded campfires (`beaconry.server.lua` draws them), nine regional beacon pyres with warmth buffs and a weekly cross-server goal, campfire cooking, Pyre Ash for Alchemy / Farming; `verify-beaconry.luau`. Open decisions in §37. |

**Open decisions from §31:**
- ~~Retire Pell's older 6-step tutorial~~ — done (Polish wave, lead decision): the Wayfarer's Path is the only onboarding; see §31 "Polish".
- ~~Merchant selling is whole-stack only~~ — done: `sell "<id>:<n>"` with the picker in sell mode.
- Resonance gathering templates (about +36 fortune / +108 mining speed at 300 MP) need a play-test.
- ~~Journal mode timing~~ — decided (Polish QC round): "Choose your journal mode" is now the FIRST Path step, offered by Pell at first contact (Standard in one tap, Ironman behind the explanation and the PERMANENT confirmation; refused once started or while in a crew). Saved Path progress is keyed by step id, so nothing is re-indexed; `p.guide.v = 2`. See §31 "Journal mode".

**Follow-ups from §31:**
- per-player shop stock limits
- full tooltip footer
- top objective progress bar
- ~~tier-1 worker recipe unlock message~~ (done: WORKER RECIPE UNLOCKED announcement)
- pickup feed
- OSRS action label and status orbs
- chat filter tabs
- goal board
- price history
- server browser
- ~~account-mode choice at the end of onboarding~~ (done: Path step `mode`, verb `guideMode`)

**From §32, to check in Studio:**
- the first-open hitch when copying about 2.2k parts
- label overlap around Compass Quay
- forge budget contention from the chart's 40 pinned meshes

**Known open items and ideas:**
- ~~**Hollowcrown Edge** niche~~ — done: Hollow Sunder (+25% vs bosses, +50% vs warded bosses), modelled in verify-bosses. See §25. Play-test the feel against Nihlvar and world bosses.
- **StreamingEnabled is off.** Enabling it needs an audit of client scripts that read far-away world children (nav, motes, regions, ui). See §27.
- ~~Stale display names~~ — done: base data says Compass Quay / Sunwheel Downs / Brassfall Cay (ids unchanged).
- **Vent launch feel** (Polish): FOV kick, banking tilt and wind streaks need a Studio check for comfort and with the Lighting team's director. (QC L2 fixed back-to-back vents leaving the FOV kicked.)
- **Polish QC fixes:** sell picker needs a confirming second tap (M1); atlas hides Sell / Sell… for equipped or bagged items (M2); Ironman refused while in a crew (L1); worker recipe toast says "available at <skill> <level>" when gated (L3); stale tutorial-tracker comments updated and the dead `TutorialTracker` lookup removed from the Agility HUD layout (L4). Pell's first-contact journal-mode options need a phone check (two extra dialogue rows).
- **Gaps from the OSRS videos still unbuilt:**
  - a "verb + target" action label;
  - a per-skill unlock guide in the skills panel;
  - a built-in quest helper;
  - a goal board;
  - market price history;
  - "closest teleport" on the map;
  - an optional HD lighting setting (Future lighting by default, with a performance setting);
  - built-in calculators;
  - OSRS-style hitsplats and overhead HP bars if missing;
  - chat filter tabs.
- **Everything visual still needs a Studio play-test:** held-item grips and swings, sign fonts and readability, hull and bridge proportions, the UI with the real Roblox fonts, phone performance.

## 6. Reference notes

`docs/reference-notes/` holds the owner's three videos, studied frame by frame, plus Gemini's narration-aware notes for part of the SkyBlock video:

- `skyblock-beginner-guide.md`: HUD, sidebar, tooltip format, menus, systems and world layout. Prioritised feature list at the end.
- `skyblock-beginner-guide-gemini.md`: Gemini notes on the first 10 minutes, which include narration.
- `osrs-starter-guide.md` and `osrs-complete-guide.md`: interface, systems and progression. Prioritised lists at the end.

Ignore any low-poly or flat-shaded recommendation in these notes (owner direction).

Gemini video access (the `watch` skill) uses a free-tier key with 20 requests a day.
- The previous session scheduled a resume of the segmented YouTube pass at 08:10 UTC on 2026-11-21. Its scratchpad script and notes live in the old session's `/tmp` scratchpad and may not exist in a new environment.
- YouTube blocks direct downloads from the cloud container. The owner shared the downloaded videos through a Google Drive folder instead.

## 7. Talking to the owner

- Reply in plain language: what changed, what's verified, what needs a play-test.
- Ask before merging or publishing the PR.
- Never echo secrets. The owner pasted a Gemini key in chat earlier, and it is stored only in `~/.config/watch/.env` in the old container.

## 8. Update (2026-11-23)

Merged and pushed since the first pause (all 37 suites pass), each with an independent QC review and a fix round: §33 Systems Depth (quest helper, goal board, price history with its own auction history key, per-item daily shop stock, calculator), §34 HUD Depth (action label, status orbs, chat tabs, pickup feed, tooltip footer, hitsplats/bars), §35 Lighting (single client lighting director, region profiles, graphics tiers, saved settings), Polish (renames, Hollow Sunder, sell quantity, worker-unlock toasts, journal mode as the Path's first step, vent FX), §36 Isle Council (elections; MemoryStore ballots; Renown 5 to vote) and §37 Beaconry (firemaking-style skill, beacons, campfire cooking; keeper Old Hesketh Ashby).

Live game: still the publish from PR #5. Everything above is on `claude/pensive-maxwell-145p0c` waiting for the owner's go-ahead to publish (new PR into `main`).

## 9. Animation depth (§47, 2026-11-24)

The owner wants interact and swing animations on every gather and interaction, and animations that keep improving. §47 in the contract has the details; `verify-animations.luau` guards them (every prompt verb in the server sources must map to its own gesture, joint ranges, strike cadence against `Data.Strike`, combos, reduced motion, replication budget). Ideas for the next pass: per-weapon trails on combo finishers, a parry / block pose once shields exist, footstep dust on the landing squash, and sound per interaction (the `IsleImpactLocal` hook fires for every impact).

## 10. Update: §46 Gathering Hearts

Heart of the Deep (Mining, Deepdust), Rootheart (Woodcutting, Rootsap) and Loamheart (Farming, Loamglow): 15-perk tiered lattices, tree XP tiers 1–7, currency per struck-node break, one ability each (Deepcall Surge, Rootquake, Bountiful Reaping; key G or the HUD chip), respec for coins with a 75 % refund. Menu › Hearts (new Menu tile, 15 with §45 Combat Feats); QC round fixed (fortune inside the 99 budget, Bountiful +60 + double Loamglow, shared regrowth cap, Rootquake never evicts), `hearts.client.lua`, `verify-hearts.luau`. Caps, numbers and the XP / hour effect (≤ +10.6 % per node from the regrowth perks) are in contract §46. Needs a Studio check: lattice readability, chip placement, VFX brightness, and the 20–30 h per tree pacing.

## 11. Update: §50 Ambience

A client ambience layer on top of the §35 director (`shared/Ambience.lua`, `ambience.client.lua`, `weather.server.lua`; `verify-ambience.luau`): server-time wind with travelling gusts swaying forged trees, crops, flowers, banners and lanterns (vertex-free CFrame pivots, BulkMoveTo); foam surf on island rims and ponds, waterfall sheets and spray, fishing-spot shimmer and a parallax cloud sea; region motes, fireflies, embers / spores / void sparks on sources, boid flocks at landmarks; a deterministic weather schedule published as one workspace attribute `IsleWeather` (rain with splashes and a wet-sheen lighting delta, snow on Skyreach, fog, storms with server-synced lightning flashes); hit sparks per node material, a level-up burst + sound cue, Data.Rarity-coloured drop pillars and XP orbs. Budgets per tier (High / Balanced / phone Lite / Performance), reduced motion and the Studio-eyeball list are in contract §50. Cosmetic only: weather changes no gameplay.
## 11. Update: §49 Runebinding

A 24th skill modelled on OSRS Runecraft: mine Aether / Lucent Shards in the Shardhollow (a pocket isle behind the Shardgate on Compass Quay, taught by Maelis Quillstone, the Runebinder), carry them (28 in the satchel plus five shard pouches that wear and get repaired) through the Waygate to eleven forged Binding Altars across the regions, bind runes with level multiples and six combination runes. Runes pay for spell glyphs one for one (combination and Astral / Crown wildcard runes too; elemental staves still cover their element). The Glyph Rift is a server-timed team round (fragments, essence, two rotating guardian portals, a Guardian power goal) paying Rift Points for pouches, the Shardweave outfit and the Riftlight Lantern. Two side quests (Whispers in the Shard, Heart of the Rift). `runes.client.lua` draws the pouch chip, Rift HUD, waygate picker and altar VFX; `verify-runebinding.luau` guards it. Numbers (≈ 92 h to 99, XP/h vs Mining, Rift rates, no-mint values) and the Studio checklist are in contract §49.

## 12. Update: §51 Skysailing

A 25th skill on OSRS Sailing concepts, fitted to the sky. Build an airship at the **Shipwright's Slip** on your home island through a Construction-style component tree (hull Skyskiff → Windsloop → Aether Galleon, sails, keel, plating, deck cannons, cargo hold, salvage grapple; materials from the other skills plus salvaged Sky Driftwood; components are never items, so no coin path). Sail out from five **skydocks** (Compass Quay, Brassfall, Windpine, Skyreach, Tidewater) or your home berth: the vessel is a server-checked, captain-owned assembly (`sailing.server.lua` hosts it; the Skysailing block in `server.server.lua` checks every pose for speed, climb, altitude and bounds and tows cheats in). The §50 wind field drives speed through the sail trim; storms batter the hull. Activities: chart 18 reefs / wrecks / landmarks between the regions, timed cargo contracts between the ports (bonded, paid from a capped Harbour Purse under half the Mining coin rate), grapple salvage, reef fishing from the deck, and sky corsairs (sea-creature tickets fought with the existing combat system and the new deck cannons via `ServerStorage.IsleCannon`). Other players board as crew (helm / sails / cannons) and share 50 % of activity XP while active. Every despawn lands everyone on a dock first. `sailing.client.lua` draws the ship HUD (heading, knots, wind arrow, hull, trim), the shipwright and harbour pickers, forged hull meshes and local cloth sails that belly with the wind. `verify-sailing.luau` guards it. Numbers (≈ 69 h to 99, contract XP/h 0.53–1.17× Mining) and the Studio checklist are in contract §51.
## 13. Update: §52 NPC art and item icons

Every one of the 49 townsfolk now wears forged smooth outfit pieces (35 meshes in `art/OutfitCatalog.lua`: hats / hoods / helms, cloaks, aprons, mantles, satchels, tabards, belts, scarves and trade props) chosen by `shared/NpcStyle.lua` (trade, dyes, region palette), plays a trade idle loop (smith hammering, angler casting, scholar reading, Maelis Quillstone tracing glyphs, Old Hesketh Ashby poking embers, Pell waving …) through the NPC motors' C0 in `npc.client.lua`, and has a polished nameplate (region accent, trade medallion, contrast-checked). Item icons everywhere are the procedural vector icons in `shared/UiTheme.lua` (92 data-driven families, rarity halo / gem, Condensed / Radiant blocks, an LRU template cache; live 3D thumbnails only for ≥ 56 px previews). Tests: `verify-npcart.luau`, `verify-icons.luau`. Studio checklist in contract §52.
## 14. Update: §53 The Sundered Sky

An original eight-chapter main story in the OSRS quest style across every region (`Data.Story`, the Story block in `server.server.lua`, `story.server.lua`, `story.client.lua`, Journal › Story, the Story section of `combat.server.lua`). Chapters gate on skills (Runebinding, Skysailing, Beaconry …), Quest Points and quests; steps are talks, strikes / kills / crafts counted since the step, a beacon lighting, a real airship voyage, three server-held puzzles (rune lock, constellation rings, signal mirrors) and three instanced bosses with unique mechanics (Gloamwick's moving lantern light, Vaelith's Stormcross, Caedmon's Unravel beam and Sunder). Rewards: 18 Quest Points (in the Journal total), level-scaled XP lamps, six untradeable uniques and the Loomheart fast-travel node. Eleven skippable cutscenes; nine voiced NPCs, 39 dialogue nodes. `verify-story.luau` guards it; the Studio checklist is in contract §53.

## 15. Update: §54 Island environment art

The islands themselves got an environment pass, all client-side and decorative (no server parts, `world.server.lua` untouched, gather nodes untouched).

- **Forged ground tops:** each meadow becomes a gently undulating mesh, flat around paths, buildings, prompts and nodes. It has per-vertex grass patches, worn dirt fraying from every path, darker turf at the rim, and an edge that rolls over onto the cliff curb.
- **Dressing:** instanced forged grass, flowers, pebbles, stones and outcrops; bushes, ferns and reeds by water; six tree species (broadleaf, blossom, willow, spire pine, mushroom, crystal) with 3+ per biome; a hero silhouette tree per region.
- **Cliffs and undersides:** hanging roots, vine curtains, crystal veins, and 2–6 satellite rocks per island. The hulls are now smooth strata with overhangs.

The meshes are 22 smooth shapes in `art/TerrainCatalog.lua`. The rules live in `shared/TerrainArt.lua`, and the client in `terrain.client.lua`, which uses the forge's new dress and ground pools. Tier budgets: High / Balanced / Lite (phones) / Performance, with far LOD by radius. Grass and trees sway through §50. Tests: `verify-environment.luau`. Previews: `docs/screenshots/environment-*.png`. The Studio checklist is in contract §54.

**§54 QC round.**
- **Per-vertex colour for every catalog.** The forge now diffuses each face's palette colour, with an AO height ramp and soft mottling, over the vertices of its material family. Colours turn into smooth gradients everywhere; material seams such as bark against leaf stay sharp.
- **Stricter smoothness metrics** live in verify-mesh. All 30 terrain shapes and the island hulls pass them. The other teams' organic shapes (131 of them) do not yet, and need re-authoring; until then they are held to a ratchet baseline (`art/organic-baseline.json`).
- **Islands have thick cliff walls,** `clamp(R*0.18, 10, 30)` studs (lead decision). Near islands get a forged wall at absolute size: a turf lip, a soil band, then strata.
- **Near and far tree LODs.**
- **All the client findings are fixed:** backoffs, quiet-model re-planning, 2 ms slices, oriented footprints, skirt and SwayRest. Details are in contract §54, "QC round".

## Pause point (2026-11-25)

Published live (all via PRs into main, each QC-reviewed with a fix round): §45 Combat Feats, §46 Gathering Hearts, §47 animation depth, §48 creature art, §49 Runebinding, §50 ambience/weather, §51 Skysailing, §52 NPC outfits + item icons, §53 The Sundered Sky, §54 island environment + per-vertex colour. The final publish adds §55 (62 organic shapes re-authored to the strict smoothness bar) — this one was NOT independently QC-reviewed (owner asked to publish before their usage ran out).

Open work for the next lead:
- **§55 is NOT published yet (PR #15 open).** Its QC review (2026-11-25) found a phone regression; the fix round is done (contract §55 "QC fix round"):
  - H1 FIXED: creature placed reserve in forge.client.lua (phone 25k, desktop 80k); the verify-mesh phone tour passes "every shape within 40 studs meshed" with it and asserts placed headroom >= the reserve at every stop (phone ~80-83 % placed).
  - H2 FIXED: CliffPiece 2320 (SEG_FAR), TilledSoil 942, FlowerPatch 2880, CropBloom 2898, CropGlowcap 2634, PalmTree 3760, AetherheartTree 3828; every organic world shape <= 4k at the strict bar, each with a `<Name>Far` LOD (<= 1.2k, far bar dev98 <= 22 / sharp <= 4 %) placed beyond 40 studs on phones / 150 on desktop.
  - H3 FIXED: WorldCatalog lazy (tris / verts / box, Catalog.drop); phones always use the far LOD of a near shape over 3k.
  - M1 FIXED (baseline min(old,new), existing names only; ratchet <= 69). M3 FIXED (shared/Device.lua; outfits trimmed to 6k phone / 8k desktop per NPC; outfit pool 90k / 20k). Lows FIXED (fit lo.Y = 0, >= 4096-vertex error, stale comments; the fairing bounds check landed in §56).
  - Next: re-run QC on the fix round, then publish §55.
- ~~Re-author the 64 creature shapes and 5 legacy world shapes~~ - done in §56 (below); the organic baseline is empty.
- ~~Cliff-wall detail (strata bands, ledges, crystal cracks)~~ - done in §56.
- §56 has not been independently QC-reviewed yet: run the review (art + phone budgets), then publish §55 + §56 together.
- CI: Windows build job limit is 35 min and publish 45 min; the suite count keeps growing, watch run times.
- Everything visual still needs a Studio play-test (each §'s "Needs Studio check" list).

## Update: §56 organic re-authoring complete (2026-11-25)

Art team, on top of the §55 QC fix round (not yet published; PR #15 still open). Contract §56 has the details.

- **All 64 creature shapes** (cores, pets, limbs, overlays) are organic and meet the strict bar inside the §48 rig budgets: cores 1.7-2.4k (boss cores >= 1.8k), pets 1.4-1.5k, limbs 0.3-1.6k, overlays 0.7-2.5k; 97k triangles, CreatureCatalog 1.17 MB. Worst bare rig 8.2k (crab); world bodies sovereign / wyrm <= 8.04k so the world trim stays <= 14k. Rig pivots, hitboxes, anchors and glows unchanged. Detail moved into per-vertex colour; thin parts are stadium lofts.
- **GlimmerbarkTree, CropWheat, CropBed, SkyReef, SkyWreck** re-authored with far LODs (near 2.7-3.8k, far 0.7-1.15k, < 4,096 vertices). `art/organic-baseline.json` is `{}` and verify-mesh keeps it empty. WorldCatalog cap 2,750 KB.
- **Fairing bounds check** (generator + verify-mesh via `ShapeCalls.json` `fair`): no organic primitive grows > 2 % beyond its authored bounds.
- **Cliff walls:** noise-warped strata (seamless around the rim), ochre stratum, rounded ledges with lit / mossy tops, 2-8 crystal cracks per island with Neon region crystals (cliff-class dressing). Tests in verify-environment.
- Previews regenerated and viewed (creatures-*.png, organic-legacy-five.png, environment-cliff-cracks.png, environment-cliff-strata.png).
- Needs a Studio pass: creature silhouettes after simplification, Neon crack crystals, strata contrast on dark stone, phone frame rate.
- **§56 QC fix round (2026-12-02):** all findings fixed (M1 crack crystals per-tier wall seat, M2 crystals-only Neon `CrackCrystal`, M3 creature reserve asserted (phone 22.9k / 25k), L1-L6). See contract §56 "QC fix round". Ready to publish §55 + §56 with the owner's go-ahead.

## Update: §57 Direct Trade (2026-12-02)

Trade team. A secure OSRS / SkyBlock-style direct trade between two players (contract §57; not yet QC-reviewed or published).

- **Ask:** `/trade <name>` in chat or right-click (long-press) a player within 20 studs; both players opt in with Menu › Settings › **Trade requests** (`IsleSettingTrades`, default off). Refused for Ironman / unchosen journal modes, in combat, down, inside dungeons / raids / lairs / minigames / story fights / ships / agility courses, or while already trading. Declines cost the requester a 60 s cooldown; requests and edits are rate limited.
- **Window** (`trade.client.lua`, Skyforge frame with §52 icons): 12 stacks + coins per side, a value estimate from cached Bazaar / auction history (else merchant value) with a lopsided-trade warning, Accept (3 s after any change; any change resets both accepts), then a confirmation screen listing exactly what each side gives and receives (Confirm after 3 s). Accepts name the revision they saw.
- **Commit:** a two-phase commit over the session-locked journals: escrow both sides into `p.tradePending` and save both, write the decision record `trade_v1_<id>` (first writer wins; the commit point), then apply and save. Recovery on load / every trade verb / every 30 s resolves a pending record through the same key (default abort), so a crash, disconnect or shutdown at any phase can neither dupe nor lose goods. Bound items (untradeable, carried shards, pouches, future soulbound / quest flags), equipped / bagged gear and upgraded last copies are refused; satchel space and purses are checked at every accept and at the commit.
- **Log:** last 50 trades per journal (`p.tradeLog`), Log button / `/tradelog`.
- Tests: `verify-trade.luau` (478 checks: rules, every refusal, accept resets, the swap, crash at 7 write points, disconnect at 5, shutdown, outages and lost acks, Bazaar listing mid-trade, logs, persistence, client / packaging).
- Needs Studio: phone layout of the window, the right-click button beside the §34 world menu, the 3 s delays' feel, the TextChatService `/trade` command on live chat.

## Update: §58 Sky Colosseum (2026-12-02)

Colosseum team. Opt-in PvP duels with **no stakes**: no items, coins or XP move (contract §58; not yet QC-reviewed or published).

- **Ask:** `/duel <name>` or right-click a player; both opt in via Menu › Settings › **Duel challenges**. The §57 refusal set plus the §51 / §53 travel guards, a decline cooldown and rate limits.
- **Rules screen:** style (any / melee only / magic only), prayer, food, normalized gear (a fixed stat template), ranked or friendly. Both players accept the same revision.
- **Arena:** `colosseum.server.lua` builds 4 parallel slots far off the archipelago (forged ColosseumFloor, ColosseumStands and ColosseumPillar, banners, a keel). Fighters are carried onto their marks and back to where they stood; spectators watch from the promenade.
- **Fights:** the existing combat system via `Logic.pvp` and bridge `duelCheck` / `duelHit`. Separate PvP multipliers act on a server-held duel health pool. Forfeit, timeout draw, disconnect = forfeit, a fall = loss without the purse penalty, a full heal on exit, no XP.
- **Ladder:** seasonal Elo (provisional K, no decay, 56-day seasons with a reset). Pair cap 3 per hour, 20 s minimum, new accounts and low Combat duel friendly only. Throttled OrderedDataStore board; cosmetic titles and banner colours only. Menu › **Colosseum**.
- Tests: `verify-duels.luau`. Needs Studio: the arena look and lighting, the HUD on phones, PvP balance feel, a nameplate title.
- **§58 QC fix round (2026-12-02):** all findings fixed (H1 safe return with home / Hub fallback and a 5 s no-penalty window, M1 quits are the quitter's loss, M2 floor ceiling and airborne limit, M3 no free heal, M4 spawned throttled board writer, M5 Target panel, M6 normalized walk / weapon speeds, M7 season pair cap 6, Combat 40, 5 distinct opponents for a reward, M8 arenas cut to 7 parts per slot, L1-L9). **Static part budget:** world harness 3968 + Colosseum 28 = 3996 / 4000 (asserted in verify-duels); there is almost no headroom left, so the next static feature must free parts first. See contract §58 "QC fix round".

## Update: §59 Part headroom and duel titles (2026-12-02)

Engineering / art team (contract §59; not yet QC-reviewed or published).

- **Static parts 3,996 → 3,395 / 4,000** (601 freed, no gameplay change): decorative, non-colliding primitives (tier cliff rocks, shore ledges, perch keels, lamp feet, tree crowns, outcrop third rocks, grove pine tiers, stall awnings / tops, flowers, pond stones, horizon spires, cave crags, storm clouds, inlays) fold into one `IsleDress` attribute per Model and `dress.client.lua` rebuilds them client-locally. Colliders, walkable surfaces, prompt / node / light / anchor hosts stay; owner hosts keep their mesh box (`ShapeOwnBox`). Tests: `verify-dressing.luau`, verify-mesh (owner meshes and the phone tour on the client view).
- **Duel titles:** worn §58 titles show as a Skyforge chip above the Renown line on player heads (`titles.client.lua`, rules `shared/DuelTitles.lua`) and on Menu › Colosseum ladder rows; Menu › Settings › "Others' duel titles" hides everyone else's. Tests: `verify-titles.luau`.
- Needs Studio: dressing pop-in / hiding, minimap canopy dots, phone readability of the chip and its stand-down near townsfolk and signs.
- **§59 QC fix round (2026-12-02):** all findings fixed (M1 Builder Sans by family path, M2 chip fits the longest title, L1-L10: runtime additions fold, validate-before-destroy, box unions, paired builds, re-watch, incremental appends, terrain waits for dressing, story-ray check, prayer count, strict + length cap). See contract §59 "QC fix round".

## Update: §60 The Hollow Crypts (2026-12-02)

Crypts team. An original endgame barrow minigame on OSRS Barrows concepts (contract §60; not yet QC-reviewed or published).

- **Where:** the Barrowgate on Warden Reach (`cryptTravel`) leads to Hollowmere Barrows, a pocket isle with six burial mounds; the Barrowsmith (repairs) stands beside the gate.
- **Six Wardens** (Combat 60+; Lv 64–70), each with a distinct style / weakness and one signature built on the existing telegraph machinery: Ossric (Ashen Fury), Veyl (Soul Hush heals her), Corvin (Gloam Volley beam), Hollis (lantern shroud), Maul (Bone Brood ward), Ysolde (ordered Grave Seals). Digging a mound (spade gesture) summons its Warden into an instanced chamber (`crypts.server.lua`), solo or with one crewmate; a Warden can be laid to rest once per run (a failed attempt may be dug again).
- **Tunnel:** one random Warden per run hides under its mound: a 5×5 maze generated from the run seed, sealed doors with rune puzzles, the chest at the heart; opening it wakes the hidden Warden first.
- **Rewards (per player, no carry):** rolls from the Wardens you were credited for (duo: ≥ 25% of the health) and your damage; runes, consumables, Gravedust; one unique roll (1/50 with all six) for a piece of a credited Warden's set. No coins.
- **Sets:** six sets (helm, body, legs + weapon; the weapon counts as the fourth piece in `Progression.computeStats`), stats capped at 85% of the Sovereign / Eclipse / Riftweave rivals, bonuses inside `Data.PerkBudget`, 4-piece effects capped at ×1.45. Pieces degrade with use; a worn piece is untradeable (value 1) until the Barrowsmith repairs it for coins + Gravedust (the coin sink; lead decision: tradeable only when pristine).
- **Hooks:** Collection Log tab Hollow Crypts; Combat Feats groups `crypt:<warden>` (186 tasks / 669 points now); busy flag `CryptFight` in the story / trade / duel busy lists; fast travel refused inside.
- **Art:** `CreatureWarden` core + `warden` rig (strict organic bar), `BarrowMound`, `CryptSarcophagus`; crypt walls / candles / torches are client dressing. Static parts 3,396 + 28 = 3,424 / 4,000.
- **UI:** `crypts.client.lua`: crypt HUD (Warden pips, run timer, tunnel map, doors, Leave), seal puzzle panel, chest reward screen, set-bonus chip + tooltip.
- **Tests:** `verify-crypts.luau` (rules, combat, the server end to end, host / world / client / wiring); verify-feats and verify-creatures updated.
- **Needs Studio:** Warden silhouettes at boss scale in the chamber, crypt lighting, the dig gesture, puzzle density (40% seals), HUD placement on phones.
- **§60 QC fix round (2026-12-02):** all findings fixed (H1 the hidden mound always reopens the tunnel to the chest, M1 one shared equip rule, M2 spent meters / per-copy repair pricing, M3 upgrades on the pristine id, M4 Combat Feats high-water tier (no tier lost to the new thresholds), M5 tunnel idle / run expiry, L1-L8). See contract §60 "QC fix round".

## Update: §61 UI polish (2026-12-02)

UI team (contract §61; not yet QC-reviewed or published). A whole-UI consistency pass on the owner's "menus must look well developed, polished and engaging"; no gameplay or remote changes.

- **One kit:** `shared/UiTheme.lua` gained radius / stroke / spacing / motion / layer / min-text tokens, accents for the feature scripts, and components (`Theme.shell`, `card`, `statRow`, `progress`, `confirm`, `toast`, `emptyState`, `loading`, `fit`, `place`, `attachLore`, `skillIcon`, `rarityPips`) plus motion helpers (`tween`, `press`, `open` / `close` / `show`, `reveal`, `countUp`, `shimmer`), all reduced-motion aware and harness-safe.
- **Refactored:** crypts, duel, trade, story, runes, sailing, hearts, raid and features clients (tokens, fitted popups, the HUD slots `L.featureHud` / `L.setChip` / `L.duelHud`, 44 px touch controls, a compact phone crypt card, a responsive trade window, item tooltips with the §34 footer, chest count-ups / pips / shimmer). The atlas: Settings › Interface size (`IsleSettingUiScale`, 85–130 %), skill icons, page reveal, the shared motion tokens. `animate.client.lua` now honours Settings › Reduced motion.
- **Previews:** `lune run tools/render-uipolish.luau build/uipolish` (4 viewports × ~80 shots of layout boxes + `issues.txt`; 0 findings at merge). A curated set is in `docs/screenshots/uipolish/`.
- **Tests:** `verify-uipolish.luau` (both build lists).
- **Orientation:** `StarterGui.ScreenOrientation = LandscapeSensor` is now explicit in `default.project.json` (the platform default); portrait is checked for menus and popups only.
- Needs Studio: see contract §61 "Needs Studio check".
- **§61 QC fix round (2026-12-06):** all findings fixed (H1 gui-space layout + inset strip gui, M1–M4, L1–L7); see contract §61 "QC fix round". verify-uipolish Part I holds one regression per finding.

## Update: §62 Combat VFX (2026-12-06)

VFX team (contract §62). Not yet QC-reviewed or published.

**How it fits in:**
- The layer is client-only: `shared/CombatVfx.lua` holds the rules and `combatvfx.client.lua` is the pooled renderer.
- `combat.client.lua` hands its legacy effects over while the layer runs (the `IsleCombatVfx` attribute) and sends cast and swing cues.

**What it draws:**
- **Spells:** 12 spell schools, each with:
  - a cast: hand glow and glyph circle, timed to the §47 gesture;
  - a bolt;
  - an impact: a ring plus a ground decal that fades (scorch, frost, crack, vine or sigil).
  
  The runes paying for a cast burst out at its release.
- **Weapons:** swing trails per weapon class, with rarity and crit variants. Hit sparks depend on the creature's material.
- **Telegraphs:**
  - an animated decal for every telegraph shape, lattice tiles included, filling to the server window;
  - danger, safe and lethal tones, each with a colour-blind-safe pattern. Safe is now blue;
  - strike flashes honour Flashing effects.
- **Boss signatures:** a short effect for each of the 22 bosses (Wardens, lair, raid, world and story bosses).
- **Feedback:**
  - hit-stop matches §47;
  - screen shake, none under reduced motion;
  - damage-number accents for element and poison;
  - death motes timed to the §48 dissolve.

**Budgets:** per graphics tier. Phone Lite allows 18 effects, 8 bolts, 4 decals, 3 trails, 1 light and 12 warnings. Other players' effects draw at low or minimal fidelity.

**Tests:** `verify-combatvfx.luau`, 2,435 checks, in both build lists.

**§62 QC fix round (2026-12-06):** all findings are fixed (H1–H3, M1–M7, L1–L5). Warnings never vanish: an unclaimed warning falls back to the legacy part, and an error turns the layer off. Lethal is now violet with a white rim, and charged tiles are in the danger hue. See contract §62 "QC fix round".

**Previews:** `docs/screenshots/combatvfx-telegraphs.png` and `combatvfx-palettes.png`.

**Needs Studio:** see the §62 checklist.

## Update: §63 Sky Surges (2026-12-06)

Surges team (contract §63; not yet QC-reviewed or published). Original hourly, server-wide skill events, inspired by mining events.

**Schedule:** a 20-minute surge every hour, 15 minutes past the hour, from 2026-12-07 00:00 UTC. It runs on server time, so every server agrees. The eight events rotate, two per family, each played once per 8-hour cycle and never twice in a row:
- **Mining:** Aether Vein Rush (lit veins), Delver's Raffle (tickets drawn at the bell).
- **Woodcutting:** Gale Harvest (gusts knock bonus logs), Heartwood Bloom (blooming trees).
- **Fishing:** Sky Shoal (shoals with rare catches), Lantern Tide (netted lanterns).
- **Combat:** Sundered Incursion (extra event-only spawns in one region, three waves on a shared bar, then the Sundered Champion), Bounty Hunt (a marked creature).

**How it plays:**
- Toasts warn 2 minutes before the start, then at the start. The HUD panel sits in the §61 feature slot: countdown, shared bar, your points, active minutes, tier and what the next tier needs.
- Only validated breaks and credited kills with a real damage share score. Each minute caps at 40 points. Tiers need points **and** distinct active minutes, so idle or burst play earns nothing.
- **Rewards** come as Surge Tokens and materials, never coins. Participant / Contributor / Champion pay 3 / 6 / 10 tokens; the top 3 on the server at the bell get +5 / +3 / +2, and the shared goal adds +2. At most 77 tokens per surge.
- **Paid exactly once per journal**, from the journal's own entry, whichever server holds it after the bell. A leave, hop or shutdown keeps the contribution.

**Balance:** XP uplift ≤ +25 % with any festival included; at most +1 bonus item per break, and an expected ≤ 0.25 per break.

**Event Exchange:** the Surge Warden, Corvina Galewright, in Compass Quay. She sells titles, three tier-4 tools (95 % of the tier's weakest tool) and existing brews. No-mint rule: tokens × 50 / 1.3 ≥ sell value.

**Code:**
- `shared/GameData.lua` "Sky Surges" section (`Data.Surges`);
- the server.server.lua "Sky Surges" block, with hooks in `Strike.harvest`, the kill bridge and `BindToClose`;
- `combat.server.lua`: incursion respawns, the Champion marker and payload;
- `surges.client.lua`: HUD and VFX on the §62 tier budgets, reduced motion and flashing aware.

**Tests:** `verify-surges.luau`, about 15.6k checks, in both build lists.

**Needs Studio:** see §63.

**§63 QC fix round (2026-12-06):** all findings are fixed (H1, M1–M7, L1–L7), each with a regression test in verify-surges. Lead decisions applied:
- the surge tools are bound;
- brews are capped at 3 per 8-surge cycle;
- the XP cap now covers festival × Council × mastery × pet;
- ranks count points scored on that server, need 4 / 6 / 8 qualifying contributors, and never apply on private servers;
- incursions add event-only spawns instead of speeding normal respawns.

`Data.Surges.enabled = false` keeps the other suites surge-free. See contract §63 "QC fix round".

## Update: §65 Clipping QA and the mechanics smoke suite (2026-12-07)

- **verify-clipping.luau** (library `tools/clipping.luau`) scans the world as a client sees it (server parts, folded dressing, forged mesh boxes from the forge's own `describe`, terrain dressing) for overlaps, mesh fit, blocked walkways / doorways, floating / sinking props, buried / unreachable NPCs, prompts and waypoints, creature rigs vs hitboxes / ground / spawns / arenas, outfit and held-item clipping per pose, and HUD overlaps. It writes `docs/qa/clipping-report.md` + `.json` every build (regenerate on conflicts). Layout findings (world.server.lua) never fail the build; every other owner (art, terrain, npc, hud) is gated at 0. How to read it: contract §65.
- **Fixed:** townsfolk no longer sink 0.5 studs (npc.server.lua anchor feet), terrain canopies clear roofs / statues / townsfolk (TerrainArt `tallClearance`), NPC staff / spear / crook / rod and cloak / tabard frames, `Theme.statRow` column overlap.
- **Fix round (art 56 → 0, HUD 19 → 0):** cloak yoke / apron halter / shorter hood / rod wrist key; creature keel clamp (`rig.keel`, `keelFloor` from generate-props) and per-rig pose scales (`rear`, `wind`, `swing`, `amp`, claw `attack`), orbit flare, serpent tail orientation, wyrm rear wings; HUD contexts (`Theme.hudContext`, `opts.context`, `Theme.HUD_CONTEXTS`), compact phone toast row in the band strip, ship HUD in the phone top lane, coach right of the feature card. Gates are now "must stay 0"; only the 107 layout findings remain (world.server.lua, layout team). A new HUD slot that shows only in one context goes in `C.HUD_CONTEXT`; a new creature rig gets its keel from the generator automatically.
- **QC round 2:** combat's spell bar, prayer bar, target panel, event banner and Attack button and the Wayfinder toast are `Theme.hudLayout` slots (the clients place their widgets on them); the detector compares 240 layouts (5 viewports incl. 1024×768 and a touch tablet × 8 context combinations × 6 bar states). Phones: stacked bars with the chips beside them, one queued notice row (`Theme.notice`) for banner / Wayfinder toast / raid notices / `Theme.toast`, the ship HUD as a one-row strip under the target panel (it yields to a duel HUD). Creature keel lift blends through death / defeat, leg pivots follow the lift. A new HUD widget must be a slot in `hudLayout` and in `tools/uipolish-shots.luau` `R.slots`; creature sheets: `scripts/render-creature-sheets.sh`. Details: contract §65 "QC round 2".
- **verify-smoke.luau:** one boot of the real server on the real built world; a 19-step journey touching every major system (incl. §63 surge scoring). Add a step when a new system lands.

