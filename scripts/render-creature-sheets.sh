#!/bin/bash
# Regenerates the §55 creature preview sheets (docs/screenshots/creatures-*.png)
# with tools/render-creatures.py: rest poses, each rig's own tint, the tier
# named after the second colon. Run from the project directory after
# `node art/generate-props.cjs` whenever a creature shape or rig changes.
#   scripts/render-creature-sheets.sh [outDir]   (default docs/screenshots)
set -e
cd "$(dirname "$0")/.."
OUT="${1:-docs/screenshots}"
python3 tools/render-creatures.py --columns 7 "$OUT/creatures-bestiary.png" \
  boar thornling crawler mite stalker::brute sprite golem::brute \
  harrier::elite spider::elite wisp lurker::brute wraith::elite sentinel::elite serpent \
  crab::brute ray jelly riftmaw::brute seer::elite colossus::elite drake::elite \
  shrieker basilisk::brute gargant::elite dreadmaw::elite blob
python3 tools/render-creatures.py --columns 5 "$OUT/creatures-bosses.png" \
  sovereign::world wyrm::world golem::boss colossus::boss sentinel::boss \
  spider::boss stalker::boss boar::boss harrier::boss seer::boss
python3 tools/render-creatures.py --columns 5 "$OUT/creatures-tiers.png" \
  golem::critter golem::brute golem::elite golem::boss golem::world
python3 tools/render-creatures.py --columns 5 "$OUT/creatures-pets-sea.png" \
  pet_flyer pet_quad pet_shell pet_hopper pet_float serpent lurker crab ray jelly
