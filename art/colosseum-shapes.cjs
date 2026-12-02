// Sky Colosseum (docs/DEPTH-CONTRACT.md §58): the duelling floor, the tiered
// spectator ring and the brazier pillars of each arena slot that
// colosseum.server.lua builds. Loaded by art/generate-props.cjs after the ship
// kit; authored at real stud scale (the hosts are sized to these fit boxes, so
// the forge maps them 1:1). Every round surface is a smooth-shaded lathe of
// 48-64 segments (chord error <= 0.11 studs on the 74-stud ring); the floor and
// the ring carry exact slot tints (TINT faces: the slot's banner colour).
'use strict';
module.exports = ({ world, C, PI }) => {
  const { TINT, TINT_DARK, TINT_LIGHT } = C;

  // -------------------------------------------------------------------------
  // Duelling floor (80 x 4 x 80): a marble disc with a tinted sigil medallion,
  // brass and tinted inlay bands, eight brass spokes, the two fighters' marks
  // (+-16 Z) and a chamfered curb rolling down to a dark underside.
  // -------------------------------------------------------------------------
  world('ColosseumFloor', { smooth: 30, tint: 'C15557', fit: [[-40, -2, -40], [40, 2, 40]], kind: 'statue', exactTint: true }, kit => {
    const band = [C.TINT_LIGHT, TINT, C.BRASS, C.MARBLE, C.MARBLE, C.BRASS, TINT_DARK, C.STONE_LIGHT, C.STONE_LIGHT, C.BRASS, C.STONE, C.STONE, C.STONE_DARK, C.STONE_DARK, C.INK];
    kit.lathe([[0, 2], [3.2, 2], [4.4, 2], [5, 2], [17.6, 2], [18.2, 2], [19.4, 2], [20.2, 2], [36.2, 2], [37.2, 1.96], [38.7, 1.62], [39.7, .96], [40, .1], [40, -1.2], [39, -1.85], [36, -2], [0, -2]], {
      n: 56, color: level => band[Math.min(level, band.length - 1)],
    });
    // Spokes between the medallion and the field band, and the fighters' marks.
    for (let i = 0; i < 8; i++) {
      const a = i * PI / 4 + PI / 8;
      kit.group({ pos: [Math.cos(a) * 11.4, 2.01, Math.sin(a) * 11.4], rot: [0, -a, 0] }, () => kit.jewel(0, 0, 0, 6.2, .05, .32, C.BRASS));
    }
    for (const z of [-16, 16]) {
      kit.jewel(0, 2.02, z, 2.4, .06, 2.4, TINT_LIGHT);
      kit.jewel(0, 2.04, z, 1.2, .06, 1.2, C.BRASS);
    }
  });

  // -------------------------------------------------------------------------
  // Spectator ring and keel (148 x 56 x 148): one closed lathe. From the pole
  // under the floor it runs out beneath the duelling floor, up the tinted front
  // wall, over three benches to the promenade the spectators walk at y = 15
  // (DU.GALLERY_Y), the brass-capped parapet, down the outer wall and round a
  // tapering rock keel to the bottom pole, so the whole arena floats.
  // -------------------------------------------------------------------------
  world('ColosseumStands', { smooth: 30, tint: 'C15557', fit: [[-74, -37, -74], [74, 19, 74]], kind: 'statue', exactTint: true }, kit => {
    const profile = [
      [0, -5], [40, -4.4], [50, -3.4], [50, 3], [54, 3], [54, 6], [58, 6], [58, 9], [62, 9], [62.6, 15], [70.6, 15],
      [70.8, 18.2], [72.2, 19], [74, 18.2], [74, 2.4], [70, -4], [60, -12], [44, -23], [24, -32], [8, -36.2], [0, -37],
    ];
    const shade = [C.INK, C.STONE_DARK, TINT_DARK, C.MARBLE, C.STONE_LIGHT, C.MARBLE, C.STONE_LIGHT, C.MARBLE, TINT, C.STONE_LIGHT,
      C.BRASS, C.BRASS, C.BRASS, TINT_DARK, C.STONE_DARK, C.STONE, C.STONE_DARK, C.STONE, C.STONE_DARK, C.INK];
    kit.lathe(profile, { n: 48, color: level => shade[Math.min(level, shade.length - 1)] });
  });

  // -------------------------------------------------------------------------
  // Brazier colonnade (108 x 22 x 108, slot-centred; the pillars stand on the
  // first bench at r 52, y 3): eight fluted pillars, each one lathe (stepped
  // plinth, shaft with entasis and brass bands, tinted capital, iron fire bowl,
  // glowing coals), and a tinted swallowtail banner hung on every other pillar
  // facing the floor. colosseum.server.lua hangs a light above each bowl.
  // -------------------------------------------------------------------------
  world('ColosseumPillars', { smooth: 30, tint: 'C15557', fit: [[-54, 3, -54], [54, 25, 54]], kind: 'statue', exactTint: true }, kit => {
    const profile = [[1.5, 3], [1.5, 3.6], [1.0, 4.4], [1.04, 9], [.92, 19.8], [1.1, 20.4], [1.3, 21.2], [.6, 22.2], [1.3, 23.2], [1.48, 24.2], [.8, 24.6], [0, 25]];
    const shade = [C.STONE, C.BRASS, C.MARBLE, C.MARBLE, TINT, TINT, C.BRASS, C.IRON, C.IRON, C.BRASS, TINT_LIGHT];
    for (let k = 0; k < 8; k++) {
      const a = k * PI / 4 + PI / 8;
      const x = Math.cos(a) * 52, z = Math.sin(a) * 52;
      kit.group({ pos: [x, 0, z] }, () => kit.lathe(profile, { n: 12, capStart: true, color: level => shade[Math.max(0, Math.min(level, shade.length - 1))] }));
      if (k % 2 === 0) {
        // Banner on the pillar's inner face (towards the floor), with a brass rod.
        kit.group({ pos: [Math.cos(a) * 50.6, 0, Math.sin(a) * 50.6], rot: [0, PI / 2 - a, 0] }, () => {
          kit.box(0, 16.4, 0, 2.8, .14, .14, C.BRASS);
          kit.prism([[-1.2, 16.3], [1.2, 16.3], [1.2, 10.6], [0, 11.6], [-1.2, 10.6]], .08, TINT);
          kit.jewel(0, 14.2, .07, .5, .62, .04, C.BRASS);
        });
      }
    }
  });
};
