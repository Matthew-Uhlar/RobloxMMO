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
  // Spectator ring (148 x 19 x 148, open 100-stud well): three tiered benches
  // stepping up from a tinted front wall, the promenade the spectators walk at
  // y = 15 (DU.GALLERY_Y), a brass-capped parapet and a buttressed outer wall
  // with a tinted frieze. One closed lathe (a solid ring).
  // -------------------------------------------------------------------------
  world('ColosseumStands', { smooth: 30, tint: 'C15557', fit: [[-74, 0, -74], [74, 19, 74]], kind: 'statue', exactTint: true }, kit => {
    const profile = [
      [50, 0], [50, 2.6], [50.4, 3], [54, 3], [54, 6], [58, 6], [58, 9], [62, 9], [62, 12], [62.6, 15], [70.6, 15],
      [70.8, 18.2], [71.4, 19], [73.6, 19], [74, 18.2], [74, 2.4], [73, 0], [50, 0],
    ];
    const shade = [TINT_DARK, C.BRASS, C.MARBLE, C.STONE_LIGHT, C.MARBLE, C.STONE_LIGHT, C.MARBLE, C.STONE_LIGHT, TINT, C.STONE_LIGHT,
      C.STONE, C.BRASS, C.BRASS, C.BRASS, TINT_DARK, C.STONE_DARK, C.INK];
    kit.lathe(profile, { n: 64, color: level => shade[Math.min(level, shade.length - 1)] });
  });

  // -------------------------------------------------------------------------
  // Brazier pillar (3 x 22 x 3): a stepped plinth, a fluted shaft with entasis
  // and brass bands, a tinted capital ring and an iron fire bowl of glowing
  // coals (colosseum.server.lua hangs the light above it).
  // -------------------------------------------------------------------------
  world('ColosseumPillar', { smooth: 30, tint: 'FF8A3D', fit: [[-1.5, 0, -1.5], [1.5, 22, 1.5]], kind: 'statue' }, kit => {
    kit.lathe([[1.5, 0], [1.5, .6], [1.36, .74], [1.36, 1.2], [1.16, 1.36], [1.02, 1.5]], { n: 24, capStart: true, color: l => l === 3 ? C.BRASS : C.STONE });
    kit.lathe([[1.02, 1.5], [1.04, 6], [1.0, 11], [.92, 16.8], [.94, 17.2]], { n: 24, jitter: (l, i) => i % 2 ? .93 : 1, color: (l, i) => i % 2 ? C.MARBLE : C.STONE_LIGHT });
    kit.lathe([[.94, 17.2], [1.1, 17.5], [1.3, 18.1], [1.36, 18.6], [1.2, 18.9], [1.0, 19.2]], { n: 24, color: l => l === 1 || l === 2 ? TINT : C.BRASS });
    for (const y of [6.2, 12.4]) kit.ring(1.04, .16, .22, C.BRASS, 24, PI / 2, 0, PI * 2, y);
    // Fire bowl: a flared iron basin, a brass lip and a mound of tinted coals.
    kit.lathe([[.5, 19.2], [1.3, 20.2], [1.48, 21.2], [1.4, 21.4], [1.2, 20.9], [0, 20.7]], { n: 24, color: l => l === 2 ? C.BRASS : C.IRON });
    kit.lathe([[1.1, 20.9], [.9, 21.4], [.5, 21.75], [0, 21.9]], { n: 16, color: l => l < 1 ? TINT_DARK : TINT_LIGHT });
  });
};
