// The Hollow Crypts (docs/DEPTH-CONTRACT.md §60): the burial mounds of
// Hollowmere Barrows and the sarcophagus at the back of every Warden's
// chamber. Loaded by art/generate-props.cjs after the Colosseum kit; authored
// at real stud scale (the hosts are sized to these fit boxes). Every round
// surface is a smooth-shaded lathe of >= 32 segments; TINT faces take the
// Warden's own colour (exactTint: the rune slab, the effigy's sash).
'use strict';
module.exports = ({ world, C, PI }) => {
  const { TINT, TINT_DARK, TINT_LIGHT } = C;

  // -------------------------------------------------------------------------
  // Barrow mound (14 x 6 x 14): a turfed dome on a ring of kerb stones, with a
  // stone doorway (two jambs, a lintel and a sealed slab carrying the Warden's
  // tinted rune) set into its front (-Z), a worn path of soil to the door.
  // -------------------------------------------------------------------------
  world('BarrowMound', { smooth: 34, tint: 'C2733B', fit: [[-7, 0, -7], [7, 6, 7]], kind: 'statue', exactTint: true }, kit => {
    const dome = [[6.6, 0], [6.55, .4], [6.3, 1.2], [5.8, 2.2], [5.0, 3.2], [3.9, 4.2], [2.6, 5.0], [1.3, 5.6], [0, 5.8]];
    const turf = [C.SOIL, C.MOSS, C.MOSS, C.LEAF, C.LEAF, C.LEAF, C.LEAF_DARK, C.LEAF_DARK];
    kit.lathe(dome, { n: 40, capEnd: true, capColor: C.LEAF_DARK, color: level => turf[Math.min(level, turf.length - 1)] });
    // Kerb stones: a low stone ring hugging the foot.
    kit.lathe([[7, 0], [7, .45], [6.75, .62], [6.5, .45], [6.5, 0]], { n: 40, color: level => [C.STONE_DARK, C.STONE_LIGHT, C.STONE, C.STONE_DARK][level] ?? C.STONE });
    // Doorway on the front.
    kit.group({ pos: [0, 0, -5.9], rot: [0, 0, 0] }, () => {
      kit.box(-1.45, 1.5, 0, .7, 3.0, 1.2, C.STONE);
      kit.box(1.45, 1.5, 0, .7, 3.0, 1.2, C.STONE);
      kit.box(0, 3.2, 0, 3.8, .55, 1.3, C.STONE_LIGHT);
      kit.box(0, 1.45, .15, 2.2, 2.9, .3, C.STONE_DARK);
      kit.box(0, 1.9, -.03, 1.0, 1.0, .08, TINT_DARK);
      kit.box(0, 1.9, -.07, .14, .8, .06, TINT_LIGHT);
      kit.group({ pos: [0, 1.9, -.08], rot: [0, 0, .6] }, () => kit.box(.18, .12, 0, .42, .1, .05, TINT));
      kit.group({ pos: [0, 1.9, -.08], rot: [0, 0, -.6] }, () => kit.box(-.18, -.14, 0, .42, .1, .05, TINT));
      kit.box(0, .04, -1.1, 2.4, .08, 2.0, C.SOIL);
    });
  });

  // -------------------------------------------------------------------------
  // Sarcophagus (4.4 x 3.2 x 8.4): a stepped plinth, a coffin with carved side
  // panels, a heavy lid and a recumbent effigy (helm, crossed hands on a
  // blade, a tinted sash), brass corner caps.
  // -------------------------------------------------------------------------
  world('CryptSarcophagus', { smooth: 34, tint: 'C2733B', fit: [[-2.2, 0, -4.2], [2.2, 3.2, 4.2]], kind: 'statue', exactTint: true }, kit => {
    kit.slab(0, .2, 0, 4.4, 8.4, 4.2, 8.2, .4, C.STONE_DARK, C.STONE);
    kit.slab(0, 1.3, 0, 3.6, 7.6, 3.4, 7.4, 1.8, C.STONE, C.STONE_LIGHT);
    for (const s of [-1, 1]) {
      for (let i = 0; i < 3; i++) kit.box(s * 1.72, 1.3, -2.4 + i * 2.4, .06, 1.2, 1.8, i === 1 ? TINT_DARK : C.STONE_DARK);
    }
    kit.slab(0, 2.45, 0, 3.9, 7.9, 3.6, 7.6, .5, C.STONE_LIGHT, C.MARBLE);
    for (const sx of [-1, 1]) for (const sz of [-1, 1]) kit.box(sx * 1.85, 2.45, sz * 3.85, .3, .56, .3, C.BRASS);
    // Effigy: a lathed helm, the body, hands on a blade, the sash.
    kit.group({ pos: [0, 2.95, -2.8], rot: [PI / 2, 0, 0] }, () => kit.lathe([[0, -.5], [.38, -.42], [.5, -.1], [.48, .25], [.34, .45], [0, .55]], { n: 32, capStart: true, capEnd: true, color: level => level < 2 ? C.IRON : C.MARBLE }));
    kit.slab(0, 2.98, .3, 1.5, 4.4, 1.2, 4.0, .36, C.MARBLE);
    kit.box(0, 3.1, -.6, .16, .1, 3.2, C.IRON);
    kit.box(0, 3.12, -1.9, .7, .12, .16, C.BRASS);
    kit.box(0, 3.15, -1.3, .9, .2, .5, C.MARBLE);
    kit.box(0, 3.06, .9, 1.52, .08, .5, TINT);
    kit.box(0, 3.06, 1.2, 1.52, .06, .14, TINT_LIGHT);
  });
};
