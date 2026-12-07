// Creatures (docs/DEPTH-CONTRACT.md §48, §56): every monster, slayer / lair /
// raid / world boss, dungeon guardian, Siege creature and pet companion is
// drawn by creatures.client.lua from forged meshes authored here, never from
// blocks. Loaded by art/generate-props.cjs; output goes to
// art/CreatureCatalog.lua (ReplicatedStorage.AetherCreatureArt, its own
// download) plus one OBJ each.
//
// Frame ("rig space"): studs at creature scale 1, +Y up, the face looks down
// -Z, the origin is the combat Root's centre and the ground is y = -hip (the
// blueprint hip in combat.server.lua). Bosses scale the whole rig uniformly by
// CreatureScale (2.2 slayer / lair / raid, 3.2 world).
//
// A rig is one core mesh (body + head, tinted with the creature's colour) plus
// limb segments that the client poses every frame: legs swing about their hip
// pivot, wings flap about their root, tails sway, shards orbit. Limb shapes are
// shared between kinds and sized per rig by `k` (a number or [x,y,z]). Mirrored
// limbs reuse one mesh: mirror 'roll' turns it 180 degrees about Z (flat wings
// and fins, symmetric about their own plane), 'yaw' 180 degrees about Y (arms
// and claws that are symmetric front to back).
//
// §56 organic re-authoring: creatures are organic shapes (the §55 kit: faired
// profiles, rounded rims, >= 16 segments, blobs subdivided twice) held to the
// strict bar (98 % of the area's corner normals within 15 degrees, <= 2 % of
// shared edges over 35 degrees) inside the §48 rig budgets. The budget is
// spent per shape: the big forms (bodies, heads, shells) are faired at 16-26
// degrees a level on 16-28 segments, small details (eyes, claws, rivets, gems,
// fins) are explicit pointed / domed profiles at <= 30 degrees a level with no
// extra fairing (they are a small share of the area), horn and claw tips stay
// open at a few millimetres (no cap fan), and surface detail (bands, spots,
// seams, scales) is colour, not geometry. Dark sockets mark the eyes; the
// client seats small Neon glow balls in them (glow list), so eyes, cores and
// rune seams bloom. Region palettes come from the tint (the creature's
// AetherData colour): backs take the dark tint, bellies the light one, horns /
// claws / bone and glass stay fixed.
'use strict';
const OK = require('./organic-kit.cjs');
module.exports = ({ creature: creatureRaw, C, PI, hash }) => {
  const { TINT: T, TINT_DARK: TD, TINT_LIGHT: TL } = C;
  const rigs = {};
  // Smoothing creases (every ring, tube and loft has >= 16 segments).
  const ORG = 50, HARD = 42, GLASS = 44;
  const DEG = PI / 180;
  // §56 lean organic defaults: cores and pets (big, mostly gentle forms) fair
  // at <= 22 degrees a level, limbs and overlays (tight bends at unit size)
  // at 16; rounded rims take three levels (30 degrees each).
  const FINE = 30 * DEG;
  const lean = (kit, turn) => ({ ...kit,
    lathe: (p, o = {}) => kit.lathe(p, { turn, capSteps: 3, ...o }),
    tube: (pts, r, o = {}) => kit.tube(pts, r, { turn, capSteps: 3, ...o }),
    loft: (s, o = {}) => kit.loft(s, { turn, capSteps: 3, ...o }) });
  const creature = (name, meta, build) => creatureRaw(name, meta, kit => build(lean(kit, (meta.kind === 'limb' || meta.kind === 'overlay' ? 16 : 22) * DEG)));

  // -------------------------------------------------------------------------
  // Helpers. Only smooth primitives are used here: lathes, tubes, lofts and
  // subdivided ellipsoids (no boxes, prisms, jewels or square-section rings).
  // Colour is chosen only by ring band (level / section index along a form) or
  // by height (the face centre), never by the facet index around a form.
  // -------------------------------------------------------------------------
  // Lathe laid along -Z (profile t grows toward the nose). sx widens, sz raises.
  const along = (kit, pos, profile, opts, pitch = 0, yaw = 0) =>
    kit.group({ pos, rot: [-PI / 2 + pitch, yaw, 0] }, () => kit.lathe(profile, opts));
  // Height gradient for a lathe laid along Z (its local +Z is world up): the
  // back takes `top`, the flanks `side`, the belly `belly`; bands add a ring
  // band override (e.g. a collar) by level.
  const dorsal = (top = TD, side = T, belly = TL, bands = {}) => (level, i, p) => {
    if (bands[level] !== undefined) return bands[level];
    const r = Math.hypot(p[0], p[2]) || 1, s = p[2] / r;
    return s > .42 ? top : s < -.5 ? belly : side;
  };
  // Ring bands for upright lathes and tubes: colour by level / ring index.
  const bands = (...cols) => level => cols[Math.max(0, Math.min(cols.length - 1, level))];
  // Countershaded ellipsoid by face-centre height. Big masses are subdivided
  // icospheres (sub >= 2); small ones (under half a stud) are lathe
  // ellipsoids, 20 around and 18 degrees a level (`lo`: tiny details, 16
  // around and 22.5 degrees).
  const ell = (kit, x, y, z, rx, ry, rz, col = [TD, T, TL], sub = 2, extra = {}) => {
    const pick = Array.isArray(col) ? h => h > .42 ? col[0] : h < -.38 ? col[2] : col[1] : () => col;
    if (Math.max(rx, ry, rz) >= .5 && sub >= 2) return kit.blob(x, y, z, rx, ry, rz, { sub, ...extra, color: (nrm, ctr, f) => pick(ctr[1] / ry) });
    const lo = extra.lo;
    kit.group({ pos: [x, y, z] }, () => kit.lathe(OK.ellipsoid(rx, 0, ry, ry, lo ? 4 : 5), { n: lo ? 16 : 20, sz: rz / rx, turn: PI, color: (l, i, c) => pick(c[1] / ry) }));
  };
  // Tapered horn / claw / tooth along a polyline (16 around). The root sits
  // inside its host (open); the tip closes at a few millimetres (open, no fan).
  const horn = (kit, pts, r, color = C.HORN, n = 16, turn) => {
    const m = pts.length;
    kit.tube(pts, i => Math.max(.012, r * (1 - i / (m - 1)) ** .85), { n, color, capStart: false, capEnd: false, turn: turn ?? (r >= .12 ? 18 * DEG : r >= .08 ? 22 * DEG : FINE) });
  };
  // Tooth / spine / thorn: a straight cone (one band), open millimetre tip.
  const tooth = (kit, a, b, r, color = C.BONE) => kit.tube([a, b], [r, .012], { n: 16, color, capStart: false, capEnd: false, turn: PI });
  // Smooth spindle gem / stud (pointed both ends, 22.5 degrees a level).
  const gem = (kit, x, y, z, r, h, color, rot = [0, 0, 0]) =>
    kit.group({ pos: [x, y, z], rot }, () => kit.lathe(OK.spindleProfile(r, -h, 0, h, 4), { n: 16, color, turn: PI }));
  // Domed stud / set gem along local +Y of `rot` (its foot sits in the surface;
  // rot [0, -a, -PI / 2] faces it outward at angle a around Y).
  const stud = (kit, x, y, z, r, h, color, rot = [0, 0, 0], steps = 5) =>
    kit.group({ pos: [x, y, z], rot }, () => kit.lathe([[r, -h * .3], ...OK.dome(r, 0, h, steps)], { n: 20, color, turn: PI }));
  // Domed rivet facing local -Z of `rot` (its open foot sits in the plate).
  const rivet = (kit, x, y, z, r, color, yaw = 0, pitch = 0) =>
    kit.group({ pos: [x, y, z], rot: [-PI / 2 + pitch, yaw, 0] }, () => kit.lathe([[r, -r * .2], [r * .96, r * .14], [r * .8, r * .38], [r * .5, r * .55], [0, r * .62]], { n: 16, color, turn: PI }));
  // Eye: a domed lens set into the head (its foot sits inside), dark socket
  // rim, glassy iris in front; the client adds the Neon glow.
  const eye = (kit, x, y, z, r, iris = C.GLINT) =>
    along(kit, [x, y, z - r * .25], [[r * 1.15, -r * .45], ...OK.dome(r, 0, r * .62, 3)], { n: 16, sx: 1.1, turn: PI, color: l => l >= 2 ? iris : C.SOCKET });
  const eyes = (kit, x, y, z, r, iris) => { eye(kit, -x, y, z, r, iris); eye(kit, x, y, z, r, iris) };
  const glowEyes = (x, y, z, r, color) => [{ kind: 'eye', at: [-x, y, z - r * .55], r: r * .62, color }, { kind: 'eye', at: [x, y, z - r * .55], r: r * .62, color }];
  // Thin sections (§56): a stadium (rounded-end) section, half-length h and
  // half-thickness t, 20 points with the normal turning 22.5 degrees a point
  // (kArc 6: 28 points, 15 degrees, for blades that are a big share of a shape)
  // around the rounded ends (a lens sampled by normal angle would crowd its
  // points into the millimetre-packed edge).
  const stadium = (h, t, cx = 0, cy = 0, kArc = 4) => { t = Math.max(.012, t); return OK.roundRect(Math.max(h, t * 1.6), t, t, { kArc, kW: 2, cx, cy }); };
  // Cambered blade with real thickness (fins, petals, feathers, crown spikes,
  // plates): a loft of stadium sections, the span along local +Y from `pos`,
  // the chord along X and the thickness (th each side) along Z; sweep bends
  // the span toward +X, camber toward +Z. The root sits in its host and the
  // narrow tip stays open (no cap fan). `cols` colours by section from the root.
  const blade = (kit, { pos = [0, 0, 0], rot = [0, 0, 0], len = 1, w = .4, th = .06, tip = .04, belly = .3, sweep = 0, camber = 0, cols = [T], capStart = false, k = 4, turn = 40 * DEG }) => {
    const prof = t => t < belly ? .8 + .2 * Math.sin(t / belly * PI / 2) : 1 - (1 - tip) * ((t - belly) / (1 - belly)) ** 1.25;
    const ts = len * w < .04 ? [0, belly, belly + (1 - belly) * .55, 1] : [0, belly, belly + (1 - belly) * .4, belly + (1 - belly) * .72, 1];
    kit.group({ pos, rot }, () => kit.group({ rot: [-PI / 2, 0, 0] }, () => kit.loft(ts.map(t => {
      const p = prof(t), tt = Math.max(.012, th * Math.sqrt(p));
      return { z: t * len, points: stadium(Math.max(w / 2 * p, tt * 1.6), tt, sweep * t * t, camber * Math.sin(PI * t), k) };
    }), { capStart, capEnd: false, turn, color: k => cols[Math.max(0, Math.min(cols.length - 1, Math.floor(k * cols.length / ts.length)))] })));
  };
  // A ridge of cambered plates / spines along the back (x = 0), leaning back.
  const spines = (kit, list, color = TL, th = .07) => {
    for (const [y, z, h, l, lean] of list)
      blade(kit, { pos: [0, y, z], rot: [lean ?? -.45, 0, 0], len: h, w: l, th, tip: .05, belly: .35, cols: [color] });
  };
  // Flat wing / membrane lofted along +X (span 0..1): chord from lead(t) to
  // trail(t) along Z, lens thickness th(t) symmetric about y = 0 (so a roll
  // mirror reuses it), stadium sections; the root sits in the body and the
  // tip stays open. `cols` colours by span section.
  const membrane = (kit, { lead, trail, th = () => .03, steps = 10, cols = [T], x0 = 0, x1 = 1, capStart = false, turn = FINE }) =>
    kit.group({ rot: [0, PI / 2, 0] }, () => kit.loft(
      Array.from({ length: steps + 1 }, (_, s) => {
        const t = s / steps, z0 = lead(t), z1 = trail(t), c = (z0 + z1) / 2, tt = Math.max(th(t), .012), h = Math.max((z1 - z0) / 2, tt * 1.6);
        return { z: x0 + (x1 - x0) * t, points: stadium(h, tt).map(([u, v]) => [-(c + u), v]) };
      }), { capStart, capEnd: false, turn, color: s => cols[Math.max(0, Math.min(cols.length - 1, Math.floor(s * cols.length / (steps + 1))))] }));
  // Torus (halos, rings): a lathe of an elliptic section sampled by normal
  // angle (m points around the tube), n around the ring.
  const torus = (kit, { pos = [0, 0, 0], rot = [0, 0, 0], R = 1, r = .05, n = 24, m = 16, flat = 1, color = T }) => {
    const sec = OK.section(r, r * flat, m);
    kit.group({ pos, rot }, () => kit.lathe([...sec, sec[0]].map(([x, y]) => [R + x, y]), { n, color, turn: PI }));
  };
  // Lofted rounded box (helms, sabatons, plates): sections along local +Z,
  // superellipse cross-sections w x h sampled by normal angle (16 points);
  // `shape(t)` scales [w, h, yOffset].
  const roundBox = (kit, { pos = [0, 0, 0], rot = [0, 0, 0], len = 1, w = 1, h = 1, steps = 6, ex = 2.6, shape = () => [1, 1, 0], cols = [T], capStart = true, capEnd = true }) =>
    kit.group({ pos, rot }, () => kit.loft(
      Array.from({ length: steps + 1 }, (_, s) => {
        const t = s / steps, [sw, sh, oy] = shape(t);
        return { z: t * len - len / 2, points: OK.section(w * sw / 2, h * sh / 2, 16, ex, 0, 0, oy) };
      }), { capStart, capEnd, color: s => cols[Math.max(0, Math.min(cols.length - 1, Math.floor(s * cols.length / (steps + 1))))] }));
  const rig = (kind, spec) => { rigs[kind] = spec; };

  // Hoofed leg: muscled thigh banded at the knee, slim cannon, fetlock tuft, hoof.
  creature('HoofLeg', { smooth: ORG, tint: 'A0683D', kind: 'limb' }, kit => {
    kit.tube([[0, .05, 0], [0, -.12, .03], [0, -.28, .04], [0, -.42, .02], [0, -.55, -.01], [0, -.68, -.03], [0, -.84, 0]], [.26, .25, .2, .15, .12, .105, .1],
      { n: 20, capStart: false, capEnd: false, color: bands(TD, TD, T, TL, T, T) });
    kit.lathe([[0, -1], [.075, -.998], [.115, -.99], [.136, -.973], [.143, -.948], [.139, -.905], [.127, -.862], [.11, -.82]], { n: 18, turn: 20 * DEG, color: bands(C.CLAW, C.CLAW, C.HORN, C.HORN, C.HORN, C.HORN, C.HORN) });
  });
  // Paw leg (digitigrade): thigh, hock bend, padded paw with three claws.
  creature('PawLeg', { smooth: ORG, tint: '8A6A4A', kind: 'limb' }, kit => {
    kit.tube([[0, .05, 0], [0, -.12, -.05], [0, -.28, -.07], [0, -.45, .03], [0, -.62, .08], [0, -.78, .08], [0, -.9, .02]], [.23, .22, .18, .13, .1, .092, .088],
      { n: 20, capStart: false, capEnd: false, color: bands(TD, TD, T, T, T, T) });
    ell(kit, 0, -.925, -.08, .15, .08, .2, [T, T, TL], 1);
    for (const x of [-.07, 0, .07]) tooth(kit, [x, -.965, -.24], [x, -.99, -.33], .035, C.CLAW);
  });
  // Clawed leg (reptile / hound): scaled thigh with banded shin plates, splayed claws, a spur.
  creature('ClawLeg', { smooth: ORG, tint: '5E7C68', kind: 'limb' }, kit => {
    kit.tube([[0, .06, 0], [0, -.1, -.08], [0, -.25, -.12], [0, -.42, -.06], [0, -.6, .03], [0, -.76, .05], [0, -.9, 0]], [.27, .25, .21, .15, .125, .11, .1],
      { n: 20, capStart: false, capEnd: false, color: bands(TD, TD, T, TL, T, TL) });
    ell(kit, 0, -.93, -.07, .16, .08, .2, [TD, T, T], 1);
    for (const a of [-.5, 0, .5]) tooth(kit, [Math.sin(a) * .07, -.96, -.18], [Math.sin(a) * .16, -1.0, -.32], .045, C.CLAW);
    tooth(kit, [0, -.5, .08], [0, -.4, .25], .05, C.HORN);
  });
  // Arthropod leg: one jointed tube (coxa out along +X, femur up and out, a
  // rounded knee, tibia down to a claw), banded at every joint.
  creature('ChitinLeg', { smooth: ORG, tint: '6B5240', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.16, .07, 0], [.34, .18, 0], [.5, .28, 0], [.63, .3, 0], [.72, .22, 0], [.8, .06, 0], [.86, -.14, 0], [.91, -.36, 0], [.945, -.58, 0], [.955, -.74, 0], [.945, -.86, 0]],
      [.12, .108, .098, .09, .085, .078, .07, .06, .05, .04, .03, .014], { n: 16, capStart: false, capEnd: false, color: bands(TD, T, T, TD, T, T, TL, TL, TD, C.CLAW, C.CLAW) });
    horn(kit, [[.78, .1, 0], [.84, .14, 0], [.9, .17, 0]], .024, C.HORN);
  });
  // Spider leg: tall knee arch, banded segments, hooked tip (one jointed tube).
  creature('SpiderLeg', { smooth: ORG, tint: '3F3550', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.12, .12, 0], [.25, .26, 0], [.4, .41, 0], [.52, .48, 0], [.6, .46, 0], [.68, .33, 0], [.76, .14, 0], [.84, -.07, 0], [.91, -.28, 0], [.96, -.46, 0], [.98, -.62, 0], [.975, -.76, 0], [.95, -.86, 0]],
      [.1, .095, .085, .078, .074, .07, .064, .058, .05, .042, .034, .028, .02, .012], { n: 16, capStart: false, capEnd: false, color: bands(T, T, TL, T, TD, TD, TD, TL, TD, TD, TL, C.CLAW, C.CLAW) });
  });
  // Root leg (plants): a twisting, knotted root that splits into rootlets, a leaf.
  creature('RootLeg', { smooth: ORG, tint: '5B4636', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.09, -.1, .03], [.18, -.2, .05], [.3, -.34, .0], [.4, -.48, -.04], [.48, -.64, -.01], [.55, -.8, .02], [.6, -.97, 0]], [.16, .15, .135, .12, .1, .085, .07, .04],
      { n: 18, capStart: false, capEnd: false, color: bands(C.BARK_DARK, C.BARK, C.BARK, C.BARK_DARK, C.BARK, C.BARK, C.BARK_DARK) });
    for (const a of [-.6, .6]) kit.group({ pos: [.5, -.72, 0], rot: [0, a, -.4] }, () => horn(kit, [[0, 0, 0], [.05, -.08, 0], [.09, -.18, 0], [.12, -.27, 0]], .05, C.BARK_DARK));
    blade(kit, { pos: [.15, -.17, .1], rot: [0, .7, -.9], len: .24, w: .12, th: .025, cols: [C.LEAF_DARK, C.LEAF] });
  });
  // Vine arm (thornling): a coiling vine with thorns and a cambered leaf tip.
  creature('VineArm', { smooth: ORG, tint: '6BAF5A', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.04, -.12, -.03], [.05, -.25, -.07], [.03, -.4, -.11], [.05, -.55, -.1], [.08, -.7, -.07], [.05, -.82, -.03], [.02, -.92, 0]], [.1, .095, .088, .078, .068, .056, .045, .035],
      { n: 18, capStart: false, capEnd: false, color: bands(TD, TD, T) });
    for (const t of [.25, .5, .75]) tooth(kit, [.05, -t * 1.05, -.06], [.17, -t * 1.05 + .05, -.13], .032, C.BONE);
    blade(kit, { pos: [.02, -.88, 0], rot: [0, 0, PI], len: .4, w: .26, th: .03, camber: .012, k: 6, turn: FINE, cols: [T, TL] });
  });
  // Bushy tail (fur): fluffy tapered lathe, tufted bands and a pale tip.
  creature('FurTail', { smooth: ORG, tint: 'C98D4F', kind: 'limb' }, kit => {
    kit.group({ rot: [PI / 2 - .35, 0, 0] }, () => kit.lathe([[0, -.04], [.08, .01], [.14, .08], [.19, .18], [.215, .3], [.22, .42], [.215, .55], [.2, .68], [.165, .79], [.12, .88], [.065, .955], [0, 1]], {
      n: 16, color: bands(TD, TD, T, T, T, T, T, T, C.FUR, C.FUR, C.FUR) }));
  });
  // Scaled tail: tapering, a cambered spine row and a barb.
  creature('ScaleTail', { smooth: ORG, tint: '5E7C68', kind: 'limb' }, kit => {
    kit.group({ rot: [PI / 2, 0, 0] }, () => kit.lathe([[.2, 0], [.205, .08], [.195, .16], [.18, .26], [.165, .36], [.145, .46], [.125, .56], [.1, .67], [.075, .78], [.055, .87], [.058, .93], [.072, .99], [.075, 1.05], [.06, 1.12], [.035, 1.18], [0, 1.23]], {
      n: 18, sz: .9, color: (l, i, p) => { if (l >= 10) return C.HORN; const s = p[2] / (Math.hypot(p[0], p[2]) || 1); return s < -.45 ? TD : s > .5 ? TL : T } }));
    for (let s = 0; s < 4; s++) { const z = .1 + s * .2, y = (.19 - s * .035) * .82; tooth(kit, [0, y - .03, z], [0, y + .09 - s * .012, z + .08], .045, C.HORN) }
  });
  // Fish tail: tapering body section and a forked, cambered fluke.
  creature('FishTail', { smooth: ORG, tint: '4F8FBF', kind: 'limb' }, kit => {
    kit.group({ rot: [PI / 2, 0, 0] }, () => kit.lathe([[.42, 0], [.41, .1], [.38, .2], [.33, .32], [.26, .45], [.19, .57], [.13, .67], [.1, .74], [.06, .79], [0, .82]], {
      n: 18, sz: 1.15, color: (l, i, p) => { const s = p[2] / (Math.hypot(p[0], p[2]) || 1); return s < -.4 ? TD : s > .5 ? TL : T } }));
    for (const s of [-1, 1]) blade(kit, { pos: [0, s * .04, .7], rot: [s > 0 ? -.85 : -(PI - .85), PI / 2, 0], len: .62, w: .34, th: .04, belly: .45, sweep: .12, cols: [T, TL, TL] });
    blade(kit, { pos: [0, .3, .2], rot: [-.7, PI / 2, 0], len: .32, w: .28, th: .035, cols: [TL] });
  });
  // Feather wing: arm bone and a lofted feather membrane, broad at the
  // secondaries and scalloped along the trailing edge out to the primaries' tip.
  creature('FeatherWing', { smooth: ORG, tint: '7B8CDE', kind: 'limb' }, kit => {
    kit.tube([[0, 0, -.12], [.15, 0, -.18], [.32, 0, -.2], [.5, 0, -.17], [.7, 0, -.1], [.9, 0, .0]], [.07, .066, .058, .048, .036, .024], { n: 16, capStart: false, capEnd: false, color: TD });
    membrane(kit, { lead: t => -.2 + t * .14 + .1 * t * t, trail: t => .26 + .34 * Math.sin(t * PI * .85) * (1 - .55 * t) + .03 * (1 - Math.cos(t * PI * 6)) * t,
      th: t => .028 * (1 - t * .55), steps: 12, x1: 1.12, cols: [TD, T, T, T, TL, TL] });
  });
  // Glass wing (sprites): two crystal lobes on a root knuckle.
  creature('GlassWing', { smooth: GLASS, tint: 'A8DADC', kind: 'limb' }, kit => {
    ell(kit, .04, 0, 0, .08, .08, .08, TL, 1);
    membrane(kit, { lead: t => -.05 - Math.sin(t * PI) * .38, trail: t => .0 + Math.sin(t * PI * .9) * .05, th: t => .016 * (1 - t * .4), steps: 12, cols: [TL, C.ICE, C.ICE] });
    membrane(kit, { lead: t => .02, trail: t => .06 + Math.sin(t * PI) * .36, th: t => .015, x1: .6, steps: 9, cols: [TL, C.ICE] });
  });
  // Drake wing: arm and three finger bones, a scalloped membrane between them
  // (lofted, thin at the trailing edge), a thumb claw.
  creature('DrakeWing', { smooth: ORG, tint: '8E7CF0', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.12, .03, -.04], [.25, .05, -.07], [.38, .06, -.09], [.5, .06, -.1]], [.1, .092, .082, .074, .066], { n: 16, capStart: false, capEnd: false, color: TD });
    horn(kit, [[.47, .08, -.12], [.5, .14, -.17], [.52, .19, -.21], [.52, .22, -.24]], .045, C.CLAW);
    for (const tip of [[1, .02, .05], [.84, .02, .42], [.6, .02, .7]])
      kit.tube([[.44, .055, -.1], [(.46 + tip[0]) / 2, .045, (tip[2] - .1) / 2], tip], [.06, .04, .02], { n: 16, capStart: false, capEnd: false, color: TD });
    membrane(kit, { lead: t => t < .46 ? -.04 - t * .12 : -.1 + (t - .46) / .54 * .15, trail: t => .3 + .4 * Math.sin(t * PI * .75) * (1 - t * .7) - .025 * (1 - Math.cos(t * PI * 6)),
      th: t => .024 * (1 - t * .5), steps: 10, turn: PI, x1: .98, cols: [TD, T, T, T, TL] });
  });
  // Ray fin: broad cambered pectoral wing (span along +X), pale underside rim.
  creature('RayFin', { smooth: ORG, tint: '8FB8D6', kind: 'limb' }, kit => {
    membrane(kit, { lead: t => -.62 + t * .55 + t * t * .1, trail: t => .62 - t * .2 - t * t * .3, th: t => .12 * (1 - t) ** .7 + .012, steps: 10, cols: [TD, T, T, T, TL] });
  });
  // Jelly tendril: a frilled ribbon hanging down -Y, ringed bands.
  creature('JellyTendril', { smooth: ORG, tint: 'B39DDB', kind: 'limb' }, kit => {
    const pts = [], radii = [];
    for (let s = 0; s <= 10; s++) { pts.push([Math.sin(s * .7) * .06, -s / 10, Math.cos(s * .7) * .05 - .05]); radii.push(.078 - s * .0058) }
    kit.tube(pts, radii, { n: 16, capStart: false, capEnd: false, color: bands(TL, TL, T, T, T, T, C.GLINT, C.GLINT, TL, TL) });
  });
  // Wisp shard: a smooth bipyramid crystal (orbiting) with a ringed collar.
  creature('WispShard', { smooth: GLASS, tint: '9583B9', kind: 'limb' }, kit => {
    kit.lathe([[0, -.5], [.07, -.42], [.13, -.3], [.175, -.16], [.2, -.07], [.215, 0], [.2, .07], [.175, .17], [.135, .3], [.08, .43], [0, .55]], { n: 16, color: bands(TD, TD, T, T, C.GOLD, C.GOLD, TL, TL, TL, TL) });
  });
  // Crystal shard (sentinel / seer / sovereign orbit): long bipyramid in a brass collar.
  creature('CrystalShard', { smooth: GLASS, tint: 'BFE4FF', kind: 'limb' }, kit => {
    kit.lathe([[0, -.5], [.065, -.42], [.12, -.3], [.16, -.16], [.18, -.07], [.195, 0], [.18, .07], [.16, .16], [.12, .3], [.065, .42], [0, .5]], { n: 16, color: bands(TD, TD, T, T, C.BRASS, C.BRASS, TL, TL, TL, TL) });
  });
  // Wraith arm: a flared sleeve with a scalloped hem and torn strips, a void hand, icy claws.
  creature('WraithArm', { smooth: ORG, tint: '7FD6C8', kind: 'limb' }, kit => {
    kit.lathe([[0, .06], [.1, .03], [.15, -.03], [.17, -.12], [.2, -.24], [.23, -.37], [.26, -.5], [.29, -.61], [.3, -.67], [.285, -.715], [.25, -.73], [.2, -.715]], { n: 20, turn: 24 * DEG, color: bands(TD, TD, TD, TD, T, T, T, TL, TL, C.VOID, C.VOID) });
    for (const [a, l] of [[.6, .34], [3.6, .3]]) blade(kit, { pos: [Math.cos(a) * .26, -.68, Math.sin(a) * .26], rot: [PI, a, 0], len: l, w: .1, th: .02, tip: .3, cols: [TL] });
    ell(kit, 0, -.64, -.04, .12, .12, .12, C.VOID, 1);
    for (const a of [-.35, .35]) kit.group({ pos: [Math.sin(a) * .07, -.72, -.08], rot: [.2, a, 0] }, () => horn(kit, [[0, 0, 0], [0, -.08, -.02], [0, -.15, -.06], [0, -.22, -.12]], .036, C.ICE));
  });
  // Golem arm (metal): riveted, trim-banded pauldron dome, upper arm, piston,
  // elbow, a gauntlet with a trim band rounding into a heavy clenched fist.
  creature('GolemArm', { smooth: HARD, tint: 'D4A84B', kind: 'limb' }, kit => {
    kit.lathe([[.2, -.12], [.3, -.07], [.36, -.02], [.375, .05], [.365, .12], [.32, .2], [.24, .27], [.13, .315], [0, .33]], { n: 20, turn: 22 * DEG, color: bands(C.BRASS, C.BRASS, C.BRASS, TD, T, T, T, TL) });
    kit.lathe([[0, -.7], [.09, -.685], [.15, -.645], [.18, -.59], [.19, -.54], [.215, -.5], [.23, -.36], [.225, -.2], [.2, -.08]], { n: 18, turn: 22 * DEG, color: bands(C.IRON, C.IRON, C.IRON, C.IRON, T, TD, T, T) });
    kit.tube([[.12, -.12, .16], [.12, -.48, .15]], [.045, .045], { n: 16, color: C.IRON, capStart: false, capEnd: false, turn: PI });
    kit.lathe([[0, -1.1], [.1, -1.085], [.17, -1.05], [.215, -.99], [.235, -.92], [.235, -.86], [.25, -.81], [.27, -.75], [.275, -.68], [.265, -.62], [.24, -.58], [.18, -.55]], { n: 20, turn: 24 * DEG,
      color: bands(TD, TD, TD, T, T, C.BRASS, C.BRASS, T, T, T, TD) });
  });
  // Golem leg (metal): thigh rounding into a brass knee, twin pistons, shin, a broad sabaton.
  creature('GolemLeg', { smooth: HARD, tint: 'D4A84B', kind: 'limb' }, kit => {
    kit.lathe([...OK.bowl(.21, -.52, .11, 4), [.25, -.44], [.29, -.36], [.3, -.2], [.29, -.06], [.25, .03]], { n: 20, turn: 18 * DEG, color: bands(C.BRASS, C.BRASS, C.BRASS, C.IRON, TD, T, T, TD, T) });
    for (const x of [-.17, .17]) kit.tube([[x, -.08, .2], [x, -.52, .2]], [.045, .045], { n: 16, color: C.IRON, capStart: false, capEnd: false, turn: PI });
    kit.lathe([[.18, -.88], [.23, -.8], [.24, -.66], [.22, -.56], [.2, -.5]], { n: 18, color: bands(TD, TD, T, T) });
    kit.group({ pos: [0, -.95, -.12] }, () => kit.lathe(OK.ellipsoid(.25, 0, .09, .09, 5), { n: 24, sz: 1.44, turn: PI, color: bands(T, T, T, T, T, C.BRASS, C.BRASS, TD, TD, TD) }));
  });
  // Stone arm (marble / crag): carved deltoid, biceps with an inset rune band,
  // bronze bracer, a forearm rounding into a sculpted fist.
  creature('StoneArm', { smooth: ORG, tint: '5FA8D3', kind: 'limb' }, kit => {
    ell(kit, 0, .02, 0, .34, .3, .32, [TL, T, TD], 2, { seed: 7, amount: .04 });
    // Biceps, bronze bracer and forearm rounding into a heavy fist (one lathe).
    kit.lathe([...OK.bowl(.24, -.92, .2, 4), [.235, -.8], [.225, -.72], [.235, -.66], [.255, -.6], [.25, -.54], [.235, -.46], [.24, -.3], [.225, -.12], [.2, 0]], { n: 18, turn: 22 * DEG,
      color: bands(TD, TD, TD, T, TL, TL, C.BRASS, C.GOLD, C.BRASS, T, C.RUNE, T) });
  });
  // Stone leg: tapered column with a rune band, a knee swell, shin, round plinth foot.
  creature('StoneLeg', { smooth: ORG, tint: '5FA8D3', kind: 'limb' }, kit => {
    // Column with a rune band, swelling at the knee and tapering into the shin (one lathe).
    kit.lathe([[.26, -.9], [.25, -.72], [.25, -.58], [.285, -.44], [.3, -.2], [.29, -.06], [.24, .03], [.12, .07], [0, .08]], { n: 16, turn: 20 * DEG, color: bands(TD, TD, TL, T, C.RUNE, T, TL, TL) });
    kit.lathe([[0, -1], [.25, -.998], [.33, -.99], [.362, -.968], [.37, -.94], [.355, -.912], [.31, -.893], [.25, -.88]], { n: 18, sz: 1.15, turn: 20 * DEG, color: bands(C.STONE_DARK, C.STONE_DARK, C.STONE_DARK, TL, TL, T, T) });
  });
  // Sovereign sword arm: a stone arm (the fist rounds off its forearm) gripping a fullered glass-and-gold blade
  // held upright, resting back.
  creature('SovereignArm', { smooth: ORG, tint: 'F0D9A0', kind: 'limb' }, kit => {
    kit.blob(0, .02, 0, .34, .3, .32, { sub: 2, seed: 11, amount: .04, color: (nrm, ctr, f) => ctr[1] > .12 ? TL : ctr[1] < -.11 ? TD : T });
    kit.lathe([...OK.bowl(.23, -.86, .2, 4), [.235, -.76], [.25, -.7], [.262, -.63], [.25, -.56], [.236, -.48], [.24, -.3], [.21, 0]], { n: 20, turn: 20 * DEG, color: bands(TD, TD, TD, T, T, C.BRASS, C.GOLD, C.BRASS, T, T) });
    kit.group({ pos: [0, -.9, -.12], rot: [.3, 0, 0] }, () => {
      kit.lathe([[0, -.56], [.045, -.548], [.07, -.52], [.08, -.48], [.076, -.44], [.064, -.4], [.06, -.36], [.06, -.04], [.045, 0]], { n: 20, turn: PI, color: bands(C.GOLD, C.GOLD, C.GOLD, C.GOLD, C.GOLD, C.GOLD, C.HORN, C.HORN) });
      kit.group({ pos: [0, .03, 0], rot: [0, 0, PI / 2] }, () => kit.lathe(OK.spindleProfile(.065, -.42, 0, .42, 4), { n: 16, sz: .7, turn: PI, color: bands(C.BRASS, C.GOLD, C.GOLD, C.GOLD, C.GOLD, C.BRASS) }));
      blade(kit, { pos: [0, -.02, 0], len: 2.15, w: .26, th: .05, tip: .02, belly: .08, cols: [C.GOLD, C.GLASS, C.GLASS, C.ICE] });
    });
  });
  // Serpent coil: barrel-shaped scaled section with a cambered glass fin.
  creature('SerpentCoil', { smooth: ORG, tint: '3FB8AF', kind: 'limb' }, kit => {
    along(kit, [0, 0, .5], [[.6, -.5], [.66, -.38], [.71, -.22], [.74, -.06], [.735, .1], [.71, .26], [.66, .4], [.6, .5]], { n: 20, sz: 1.05, color: dorsal(TD, T, TL) });
    blade(kit, { pos: [0, .7, .5], rot: [-.5, 0, 0], len: .42, w: .7, th: .04, belly: .5, sweep: .2, cols: [TL, C.GLASS] });
  });
  // Serpent tail: tapering last coils and a broad cambered fluke.
  creature('SerpentTail', { smooth: ORG, tint: '3FB8AF', kind: 'limb' }, kit => {
    along(kit, [0, 0, 0], [[0, -1.55], [.06, -1.5], [.14, -1.38], [.22, -1.2], [.3, -.98], [.38, -.7], [.45, -.38], [.5, 0]], { n: 20, color: dorsal(TD, T, TL) });
    for (const s of [-1, 1]) blade(kit, { pos: [0, 0, 1.42], rot: [s > 0 ? -1.0 : -(PI - 1.0), 0, 0], len: .62, w: .4, th: .04, sweep: .15, cols: [T, TL] });
    blade(kit, { pos: [0, .38, .55], rot: [-.6, 0, 0], len: .34, w: .55, th: .03, sweep: .2, cols: [C.GLASS] });
  });
  // Crab claw: armoured arm, swollen palm, toothed upper and lower jaws.
  creature('CrabClaw', { smooth: ORG, tint: 'D9774B', kind: 'limb' }, kit => {
    kit.tube([[0, 0, 0], [.13, 0, -.05], [.26, 0, -.13], [.37, 0, -.24], [.45, 0, -.34]], [.135, .13, .125, .118, .11], { n: 18, capStart: false, capEnd: false, color: bands(T, TD, TL, T) });
    ell(kit, .5, 0, -.52, .27, .21, .31, [TD, T, TL], 2);
    for (const s of [-1, 1]) {
      kit.tube([[.52, s * .07, -.74], [.54, s * .1, -.88], [.55, s * .1, -1.0], [.53, s * .07, -1.1], [.5, s * .03, -1.17]], [.11, .095, .075, .05, .025], { n: 16, capStart: false, capEnd: false, color: s > 0 ? TD : T });
      for (const t of [.88, 1.02]) tooth(kit, [.54, s * .07, -t], [.54, -s * .03, -t - .02], .03, C.BONE);
    }
  });
  // Tier overlays -------------------------------------------------------------
  // Boss crown: a moulded brass circlet (an open band with rolled rims; the
  // head fills it), eight spikes and two stance-tinted set gems (front and back).
  creature('OverlayCrown', { smooth: HARD, tint: 'FF3B3B', kind: 'overlay' }, kit => {
    kit.lathe([[.47, -.01], [.5, 0], [.53, .015], [.548, .05], [.552, .11], [.548, .17], [.53, .205], [.5, .22], [.47, .225]], { n: 22, turn: 20 * DEG, color: bands(C.BRASS, C.BRASS, C.GOLD, C.GOLD, C.BRASS, C.GOLD, C.GOLD, C.BRASS) });
    for (let i = 0; i < 8; i++) {
      const a = i * PI / 4, big = i % 2 === 0, r = .52;
      tooth(kit, [Math.cos(a) * r, .14, Math.sin(a) * r], [Math.cos(a) * (r - .02), .14 + (big ? .5 : .3), Math.sin(a) * (r - .02)], big ? .085 : .065, C.GOLD);
      if (i % 4 === 2) stud(kit, Math.cos(a) * (r + .02), .11, Math.sin(a) * (r + .02), .05, .04, T, [0, -a, -PI / 2]);
    }
  });
  // World boss crown: a tall crown of twelve spikes with four set gems under a floating halo torus.
  creature('OverlayWorldCrown', { smooth: HARD, tint: 'FFD166', kind: 'overlay' }, kit => {
    kit.lathe([[.47, -.01], [.5, 0], [.54, .02], [.562, .07], [.566, .16], [.562, .24], [.54, .29], [.5, .31], [.47, .315]], { n: 26, turn: 20 * DEG, color: bands(C.BRASS, C.BRASS, C.GOLD, C.GOLD, C.BRASS, C.GOLD, C.GOLD, C.BRASS) });
    for (let i = 0; i < 12; i++) {
      const a = i * PI / 6, h = [.85, .5, .62][i % 3], r = .54;
      tooth(kit, [Math.cos(a) * r, .2, Math.sin(a) * r], [Math.cos(a) * (r - .03), .2 + h, Math.sin(a) * (r - .03)], h > .8 ? .09 : .07, C.GOLD);
      if (h > .8) stud(kit, Math.cos(a) * (r + .025), .16, Math.sin(a) * (r + .025), .055, .045, T, [0, -a, -PI / 2]);
          }
    torus(kit, { pos: [0, 1.15, 0], R: .66, r: .05, n: 22, m: 16, color: C.GOLD });
  });
  // Armour pauldron (brute and up): two layered domed plates with rolled
  // rims (open undersides on the shoulder) and a horn spike.
  creature('OverlayPauldron', { smooth: HARD, tint: 'B0B8C4', kind: 'overlay' }, kit => {
    for (let k = 0; k < 2; k++) {
      const r = .43 - k * .08;
      kit.group({ pos: [k * .1, -k * .15, 0], rot: [0, 0, -.35 - k * .2] }, () =>
        kit.lathe([[r - .03, -.07], [r, -.05], [r + .015, -.02], [r + .005, .02], ...OK.dome(r - .01, .03, .22, 5)], {
          n: 18, sz: .9, turn: 20 * DEG, color: bands(C.BRASS, C.BRASS, C.BRASS, k === 0 ? T : TD, k === 0 ? T : TD, k === 0 ? TL : T, TL, TL) }));
    }
    horn(kit, [[.05, .18, 0], [.09, .33, .0], [.13, .46, .01], [.16, .6, .03]], .075, C.BONE);
  });
  // Elite horns: a swept pair joined by a rounded bone brow bar.
  creature('OverlayHorns', { smooth: ORG, tint: 'EDE2C4', kind: 'overlay' }, kit => {
    for (const s of [-1, 1]) horn(kit, [[s * .16, 0, 0], [s * .3, .06, .03], [s * .42, .16, .08], [s * .5, .3, .14], [s * .54, .46, .24], [s * .52, .62, .36], [s * .45, .75, .47]], .13, C.BONE);
    kit.tube([[-.3, -.01, 0], [0, .02, 0], [.3, -.01, 0]], [.07, .075, .07], { n: 16, color: C.HORN, capStart: false, capEnd: false });
  });
  // Rune ring: the ground circle under a boss (stance-tinted): a flattened
  // torus and three rune gems.
  creature('OverlayRuneRing', { smooth: 62, tint: 'FF3B3B', kind: 'overlay' }, kit => {
    torus(kit, { pos: [0, .02, 0], R: .95, r: .06, n: 28, m: 16, color: T });
    for (let i = 0; i < 3; i++) { const a = i * 2 * PI / 3 + PI / 2; stud(kit, Math.cos(a) * .95, .05, Math.sin(a) * .95, .085, .07, TL) }
  });

  // Brambleback Boar (hip 1.9): a barrel-bodied boar with a bramble mane.
  creature('CreatureBoar', { smooth: ORG, tint: 'A0683D', kind: 'creature', boss: true }, kit => {
    along(kit, [0, .1, 0], [[0, -2.55], [.32, -2.5], [.62, -2.35], [.9, -2.1], [1.12, -1.75], [1.26, -1.3], [1.33, -.8], [1.35, -.3], [1.34, .2], [1.3, .6], [1.22, 1.0], [1.1, 1.35], [.95, 1.62], [.85, 1.78]],
      { n: 20, sx: .92, sz: 1.02, turn: 20 * DEG, color: dorsal(TD, T, TL) });
    // Head running into the snout disc (one lathe).
    along(kit, [0, .3, -1.75], [[.75, 0], [.86, .2], [.9, .42], [.86, .65], [.76, .88], [.62, 1.1], [.52, 1.32], [.46, 1.52], [.44, 1.7], [.445, 1.8], [.43, 1.86], [.36, 1.91], [.22, 1.945], [0, 1.955]],
      { n: 18, sx: .95, turn: 26 * DEG, color: dorsal(TD, T, TL, { 10: TL, 11: TL, 12: TL, 13: TL }) }, .1);
    for (const s of [-1, 1]) {
      horn(kit, [[s * .32, -.25, -3.2], [s * .52, -.2, -3.36], [s * .62, .05, -3.42], [s * .53, .32, -3.3]], .1, C.BONE, 16, FINE);
      kit.group({ pos: [s * .62, 1.15, -2.2], rot: [-.2, 0, s * .55] }, () => kit.lathe([[.11, -.02], [.14, .1], [.13, .25], [.08, .4], [0, .48]], { n: 16, sz: .45, turn: FINE, color: bands(TD, TD, T, TL) }));
    }
    eyes(kit, .55, .62, -2.9, .15, C.AMBER);
    // Bramble mane: cambered leaf blades along the spine.
    for (let i = 0; i < 3; i++) {
      const z = -1.6 + i * 1.0, y = 1.32 - Math.abs(z + .2) * .1;
      blade(kit, { pos: [0, y - .1, z], rot: [-.5, 0, 0], len: .62 - i * .06, w: .42, th: .07, belly: .35, camber: .05, cols: [C.LEAF_DARK, C.MOSS, C.LEAF] });
    }
    tooth(kit, [0, .6, 2.3], [0, .9, 2.62], .1, TD);
  });
  rig('boar', { hip: 1.9, hitbox: [3, 3.4, 6.4], gait: 'quad', core: 'CreatureBoar', stride: 2.2, breath: .06,
    segs: [
      { shape: 'HoofLeg', at: [-.78, -.5, -1.3], role: 'legA', k: 1.42 }, { shape: 'HoofLeg', at: [.78, -.5, -1.3], role: 'legB', k: 1.42 },
      { shape: 'HoofLeg', at: [-.78, -.5, 1.3], role: 'legB', k: 1.42 }, { shape: 'HoofLeg', at: [.78, -.5, 1.3], role: 'legA', k: 1.42 }],
    glow: glowEyes(.55, .62, -2.9, .15, 'FFE680'), anchors: { crown: [0, 1.35, -2.15], shoulder: [1.05, .9, -1.35], chest: [0, .2, -2.3], ring: 2.4 } });

  // Thornling (hip 1.8): a walking flower bulb on roots, vine arms.
  creature('CreatureThornling', { smooth: ORG, tint: '8BC34A', kind: 'creature' }, kit => {
    kit.lathe([[.55, -.9], [.61, -.6], [.56, -.25], [.5, 0], [.53, .3], [.64, .65], [.8, .92], [.9, 1.0]], { n: 20, turn: 22 * DEG, color: bands(TD, TD, T, T, T, TL, C.LEAF_DARK) });
    ell(kit, 0, 1.9, 0, 1.15, 1.08, 1.12, [T, T, TL], 2, { seed: 3, amount: .02 });
    for (let i = 0; i < 3; i++) {
      const a = i * 2 * PI / 3 + PI / 2;
      blade(kit, { pos: [Math.cos(a) * .45, 2.6, Math.sin(a) * .45], rot: [-.5, PI / 2 - a + PI / 2, 0], len: 1.15, w: .9, th: .06, belly: .45, camber: -.1, k: 6, cols: [C.CRIMSON, C.ROSE, C.ROSE] });
    }
    ell(kit, 0, 3.0, 0, .38, .3, .38, C.AMBER, 1);
    eyes(kit, .42, 2.05, -1.0, .17, C.GLINT);
    for (const x of [-.25, 0, .25]) tooth(kit, [x, 1.74, -1.0], [x, 1.55, -1.1], .045, C.BONE);
    for (let i = 0; i < 4; i++) { const a = i * 1.7; tooth(kit, [Math.cos(a) * .5, -.4 + i * .33, Math.sin(a) * .5], [Math.cos(a) * .8, -.3 + i * .25, Math.sin(a) * .8], .065, C.BONE) }
  });
  rig('thornling', { hip: 1.8, hitbox: [3, 5, 3], gait: 'roots', core: 'CreatureThornling', stride: 1.6, breath: .08,
    segs: [0, 1, 2, 3].map(i => ({ shape: 'RootLeg', at: [Math.cos(i * PI / 2 + PI / 4) * .45, -.7, Math.sin(i * PI / 2 + PI / 4) * .45], rot: [0, -(i * PI / 2 + PI / 4), 0], role: i % 2 ? 'legA' : 'legB', k: [1.25, 1.15, 1.25] }))
      .concat([{ shape: 'VineArm', at: [-.72, .7, -.1], rot: [0, 0, -.5], role: 'arm', mirror: 'yaw', k: 1.6 }, { shape: 'VineArm', at: [.72, .7, -.1], rot: [0, 0, .5], role: 'arm', k: 1.6 }]),
    glow: glowEyes(.42, 2.05, -1.0, .17, 'F6FF8F').concat([{ kind: 'core', at: [0, 3.05, 0], r: .3, color: 'FFD166' }]),
    anchors: { crown: [0, 3.3, 0], shoulder: [.75, 1.1, 0], chest: [0, 1.9, -1.1], ring: 2 } });

  // Shale Crawler (hip 1.1): armoured segmented crawler with mandibles.
  creature('CreatureCrawler', { smooth: ORG, tint: '8D8A82', kind: 'creature' }, kit => {
    const segs = [[-1.55, .95, .88], [0, 1.05, .95], [1.55, .85, .78]];
    // Each plate: a rounded armour segment, slate-backed and pale-bellied.
    segs.forEach(([z, r, h], i) => {
      along(kit, [0, 0, z], [[0, -.78], [r * .6, -.74], [r * .92, -.56], [r * 1.05, -.31], [r * 1.06, .22], [r * .95, .52], [r * .62, .73], [0, .8]],
        { n: 16, sz: h / r, turn: 19 * DEG, color: dorsal(C.SLATE, T, TL) });
    });
    for (const s of [-1, 1]) horn(kit, [[s * .35, -.25, -2.3], [s * .44, -.28, -2.6], [s * .38, -.31, -2.9], [s * .16, -.31, -3.1]], .12, C.BONE, 16, FINE);
    for (const s of [-1, 1]) tooth(kit, [s * .3, .5, -2.3], [s * .85, 1.3, -2.5], .05, TD);
    eyes(kit, .42, .35, -2.42, .13, C.EMBER);
  });
  rig('crawler', { hip: 1.1, hitbox: [3.4, 2.4, 6.4], gait: 'hex', core: 'CreatureCrawler', stride: 1.4, breath: .04,
    segs: [-1.4, -.2, 1.0].flatMap((z, i) => [
      { shape: 'ChitinLeg', at: [.78, -.25, z], rot: [0, .15 - i * .15, 0], role: i % 2 ? 'legB' : 'legA', k: [1.35, 1.0, 1.35] },
      { shape: 'ChitinLeg', at: [-.78, -.25, z], rot: [0, -.15 + i * .15, 0], role: i % 2 ? 'legA' : 'legB', mirror: 'yaw', k: [1.35, 1.0, 1.35] }]),
    glow: glowEyes(.42, .35, -2.42, .13, 'FF9F43'), anchors: { crown: [0, 1.0, -1.7], shoulder: [.9, .7, -.5], chest: [0, .2, -2.2], ring: 2.6 } });

  // Cinder Mite (hip 1.3): a round ember tick, glowing cracks on its abdomen.
  creature('CreatureMite', { smooth: ORG, tint: 'B5543A', kind: 'creature' }, kit => {
    ell(kit, 0, .1, .35, 1.25, 1.1, 1.3, [TD, T, TL], 2, { seed: 13, amount: .02 });
    ell(kit, 0, .35, 1.75, 1.0, .95, 1.0, [C.INK, TD, T], 2, { seed: 17, amount: .03 });
    // Inset ember cracks: glowing tubes hugging the abdomen.
    for (let i = 0; i < 3; i++) {
      const a = -.6 + i * .6, pts = [];
      for (let s = 0; s <= 4; s++) { const b = -.75 + s * .375; pts.push([Math.sin(a) * Math.cos(b) * 1.0, .35 + Math.cos(a) * Math.cos(b) * .96, 1.75 + Math.sin(b) * 1.0]) }
      kit.tube(pts, .05, { n: 16, color: C.FLAME, capStart: false, capEnd: false, turn: FINE });
    }
    ell(kit, 0, -.08, -1.12, .66, .6, .58, [TD, TD, T], 2);
    for (const s of [-1, 1]) horn(kit, OK.curve([s * .25, -.45, -1.5], [s * .3, -.7, -1.62], [s * .15, -.82, -1.52], 5), .09, C.BONE);
    for (let i = 0; i < 5; i++) { const a = i * .5 - 1; tooth(kit, [Math.sin(a) * .88, 1.0, .1 + i * .2], [Math.sin(a) * 1.05, 1.35, .2 + i * .2], .08, C.HORN) }
    eyes(kit, .3, .1, -1.6, .12, C.FLAME);
  });
  rig('mite', { hip: 1.3, hitbox: [3.6, 2.6, 4.4], gait: 'hex', core: 'CreatureMite', stride: 1.3, breath: .05,
    segs: [-.6, 0, .6, 1.2].flatMap((z, i) => [
      { shape: 'ChitinLeg', at: [.95, -.35, z], rot: [0, .4 - i * .27, 0], role: i % 2 ? 'legB' : 'legA', k: 1.25 },
      { shape: 'ChitinLeg', at: [-.95, -.35, z], rot: [0, -.4 + i * .27, 0], role: i % 2 ? 'legA' : 'legB', mirror: 'yaw', k: 1.25 }]),
    glow: glowEyes(.3, .1, -1.6, .12, 'FFD23F').concat([{ kind: 'rune', at: [0, 1.32, 1.75], r: .22, color: 'FF8A3D' }]),
    anchors: { crown: [0, 1.15, .2], shoulder: [1.0, .8, .1], chest: [0, .1, -1.2], ring: 2 } });

  // Bark Stalker (hip 2.7): a lean wooden wolf-stag with branch antlers.
  creature('CreatureStalker', { smooth: ORG, tint: '6E5A3E', kind: 'creature', boss: true }, kit => {
    along(kit, [0, .35, 0], [[0, -2.3], [.3, -2.25], [.55, -2.1], [.78, -1.85], [.92, -1.5], [.98, -1.0], [1.0, -.4], [1.05, .1], [1.1, .6], [1.1, 1.0], [1.05, 1.4], [.92, 1.75], [.75, 2.0], [.4, 2.15], [0, 2.18]],
      { n: 20, sx: .9, turn: 26 * DEG, color: dorsal(C.MOSS, T, TL) });
    kit.tube([[0, .9, -1.8], [0, 1.15, -2.1], [0, 1.4, -2.45], [0, 1.6, -2.85]], [.6, .55, .5, .45], { n: 18, capStart: false, capEnd: false, color: bands(T, T, TD) });
    along(kit, [0, 1.55, -2.65], [[.5, 0], [.53, .18], [.51, .38], [.44, .62], [.36, .88], [.27, 1.1], [.18, 1.3], [.08, 1.38], [0, 1.4]], { n: 18, sz: .82, color: dorsal(TD, T, TL) }, .08);
    along(kit, [0, 1.1, -2.85], [[.32, 0], [.32, .25], [.29, .5], [.22, .75], [.12, .95], [0, 1.05]], { n: 16, sz: .4, color: TD }, -.1);
    for (const x of [-.14, .14]) tooth(kit, [x, 1.32, -3.5], [x, 1.14, -3.6], .04, C.BONE);
    eyes(kit, .32, 1.72, -3.2, .12, C.MINT);
    for (const s of [-1, 1]) {
      horn(kit, [[s * .25, 2.0, -2.5], [s * .38, 2.3, -2.42], [s * .5, 2.6, -2.3], [s * .58, 2.9, -2.15], [s * .62, 3.2, -2.0], [s * .55, 3.6, -1.7]], .11, C.BARK);
      horn(kit, [[s * .5, 2.6, -2.3], [s * .75, 2.75, -2.42], [s * 1.1, 3.05, -2.4]], .06, C.BARK);
      blade(kit, { pos: [s * 1.05, 3.0, -2.4], rot: [0, 0, s * -.4], len: .36, w: .22, th: .03, camber: .03, cols: [C.LEAF_DARK, C.LEAF] });
    }
  });
  rig('stalker', { hip: 2.7, hitbox: [3, 4.6, 6.4], gait: 'quad', core: 'CreatureStalker', stride: 3.2, breath: .07, amp: .42,
    segs: [
      { shape: 'PawLeg', at: [-.7, -.35, -1.35], role: 'legA', k: [2.0, 2.35, 2.0] }, { shape: 'PawLeg', at: [.7, -.35, -1.35], role: 'legB', k: [2.0, 2.35, 2.0] },
      { shape: 'PawLeg', at: [-.7, -.35, 1.35], role: 'legB', k: [2.0, 2.35, 2.0] }, { shape: 'PawLeg', at: [.7, -.35, 1.35], role: 'legA', k: [2.0, 2.35, 2.0] },
      { shape: 'FurTail', at: [0, .8, 2.2], role: 'tail', k: 2.0 }],
    glow: glowEyes(.32, 1.72, -3.2, .12, 'C7FF6B'), anchors: { crown: [0, 2.05, -2.55], shoulder: [.85, 1.1, -1.3], chest: [0, .4, -2.0], ring: 2.6 } });

  // Gale Sprite (hip 4, flying): a swirling wind spirit with a gust tail.
  creature('CreatureSprite', { smooth: ORG, tint: 'A8DADC', kind: 'creature' }, kit => {
    ell(kit, 0, 0, 0, .95, 1.0, .95, [TL, T, T], 2);
    kit.group({ rot: [-PI / 2 - .4, 0, 0] }, () => kit.lathe([[.85, 0], [.75, -.3], [.62, -.6], [.5, -.9], [.4, -1.2], [.3, -1.5], [.22, -1.8], [.14, -2.05], [.07, -2.32], [0, -2.6]], {
      n: 24, turn: 12 * DEG, color: bands(T, T, TL, T, TL, T, TL, TL, TL), wobble: l => [Math.sin(l * .9) * .1, 0] }));
    torus(kit, { rot: [.35, 0, 0], pos: [0, .1, 0], R: 1.2, r: .045, n: 24, m: 16, color: TL });
    eyes(kit, .36, .2, -.82, .14, C.NAVY);
    for (const a of [PI * .25, PI * .75]) gem(kit, Math.cos(a) * .5, .95, Math.sin(a) * .5, .08, .26, C.ICE);
  });
  rig('sprite', { hip: 4, hitbox: [3.2, 3.2, 3.2], gait: 'fly', core: 'CreatureSprite', flap: 9, breath: .1,
    segs: [{ shape: 'GlassWing', at: [.7, .4, .25], rot: [0, -.35, .35], role: 'wing', k: 1.6 }, { shape: 'GlassWing', at: [-.7, .4, .25], rot: [0, .35, -.35], role: 'wing', mirror: 'roll', k: 1.6 }],
    glow: glowEyes(.36, .2, -.82, .14, 'E9F5FF').concat([{ kind: 'core', at: [0, 0, 0], r: .5, color: 'F1FAEE', orbit: 0 },
      { kind: 'mote', at: [1.8, .3, 0], r: .18, color: 'F1FAEE', orbit: 1.6 }, { kind: 'mote', at: [-1.8, -.2, 0], r: .18, color: 'F1FAEE', orbit: 1.6 }]),
    anchors: { crown: [0, 1.0, 0], chest: [0, -.1, -.9], ring: 1.8 } });

  // Brass Golem (hip 3.4): lofted boiler torso (n = 28) with raised trim bands
  // and inset panel seams, domed rivets, a helm with brow, visor slot and jaw
  // guard, chest furnace socket and n = 12 flue pistons.
  creature('CreatureGolem', { smooth: HARD, tint: 'D4A84B', kind: 'creature', boss: true }, kit => {
    // Boiler torso with iron trim bands and a brass collar.
    kit.lathe([[1.0, -.75], [1.2, -.68], [1.35, -.55], [1.5, -.25], [1.6, .2], [1.65, .55], [1.68, .9], [1.7, 1.3], [1.68, 1.52], [1.62, 1.7], [1.5, 1.86], [1.3, 2.02], [1.05, 2.15], [.6, 2.24], [0, 2.27]],
      { n: 22, sz: .75, turn: 22 * DEG, color: bands(TD, TD, T, T, C.IRON, T, T, C.IRON, TL, C.BRASS, C.BRASS, TL, TL, TL) });
    kit.group({ pos: [0, .9, -1.18], rot: [-PI / 2, 0, 0] }, () => kit.lathe([[.62, -.05], [.67, .04], [.68, .09], [.62, .14], [.52, .18], [.3, .2], [0, .205]], { n: 20, turn: FINE, color: bands(C.IRON, C.BRASS, C.BRASS, C.IRON, C.SOCKET, C.SOCKET) }));
    kit.lathe([[0, -1.37], [.6, -1.35], [.95, -1.3], [1.08, -1.2], [1.1, -1.05], [1.04, -.85], [1.0, -.74]], { n: 20, sz: .75, turn: 28 * DEG, color: C.IRON });
    // Helm: a dome with a brass brow band and a dark visor band.
    kit.group({ pos: [0, 2.35, -.1] }, () => {
      kit.lathe([[.62, -.04], [.7, .12], [.76, .3], [.78, .45], [.79, .55], [.77, .62], [.72, .75], [.62, .92], [.44, 1.06], [.22, 1.14], [0, 1.17]], { n: 20, sz: .9, color: bands(TD, TD, T, C.SOCKET, C.SOCKET, T, C.BRASS, TL, TL, TL) });
    });
    for (const s of [-1, 1]) kit.group({ pos: [s * .8, 0, 1.05] }, () => kit.lathe([[.24, 1.8], [.26, 2.65], [.33, 2.82], [.3, 3.02], [.18, 3.08], [0, 3.1]], { n: 16, turn: 22 * DEG, color: bands(TD, C.IRON, C.IRON, C.IRON, C.SOCKET) }));
  });
  rig('golem', { hip: 3.4, hitbox: [5.2, 7, 3], gait: 'biped', core: 'CreatureGolem', stride: 2.6, breath: .05,
    segs: [
      { shape: 'GolemLeg', at: [-.75, -1.25, 0], role: 'legA', k: [1.7, 2.15, 1.7] }, { shape: 'GolemLeg', at: [.75, -1.25, 0], role: 'legB', k: [1.7, 2.15, 1.7] },
      { shape: 'GolemArm', at: [-2.05, 1.85, 0], role: 'armB', mirror: 'yaw', k: 2.3 }, { shape: 'GolemArm', at: [2.05, 1.85, 0], role: 'armA', k: 2.3 }],
    glow: [{ kind: 'eye', at: [0, 2.9, -.98], r: .2, color: '5CE1E6', bar: [1.0, .14] }, { kind: 'core', at: [0, .9, -1.32], r: .38, color: '5CE1E6' }],
    anchors: { crown: [0, 3.95, -.1], shoulder: [2.05, 2.25, 0], chest: [0, .9, -1.4], ring: 3.2 } });

  // Storm Harrier (hip 5, flying): sleek raptor, hooked gold beak, layered crest and tail fan.
  creature('CreatureHarrier', { smooth: ORG, tint: '7B8CDE', kind: 'creature', boss: true }, kit => {
    along(kit, [0, 0, 0], [[0, -1.6], [.2, -1.56], [.38, -1.42], [.55, -1.2], [.7, -.9], [.76, -.5], [.78, -.1], [.74, .3], [.68, .6], [.6, .85], [.5, 1.1], [.46, 1.3], [.35, 1.45], [0, 1.5]], { n: 20, sz: .95, turn: 23 * DEG, color: dorsal(TD, T, TL) });
    ell(kit, 0, .38, -1.65, .55, .52, .6, [TD, T, TL], 2);
    kit.group({ pos: [0, .22, -2.12], rot: [-PI / 2 + .55, 0, 0] }, () => kit.lathe([[.2, -.04], [.19, .1], [.16, .22], [.12, .34], [.07, .46], [0, .55]], { n: 16, sx: .8, turn: FINE, color: C.GOLD }));
    horn(kit, [[0, .12, -2.42], [0, .04, -2.52], [0, -.1, -2.5], [0, -.2, -2.42]], .07, C.GOLD);
    eyes(kit, .35, .55, -1.95, .11, C.GLINT);
    for (let i = 0; i < 1; i++) blade(kit, { pos: [0, .78 - i * .05, -1.5 + i * .35], rot: [-1.0 - i * .2, 0, 0], len: .7 - i * .15, w: .24, th: .03, tip: .08, belly: .3, cols: [T, C.ICE] });
    for (const i of [-1, 1]) blade(kit, { pos: [i * .1, .05, 1.3], rot: [PI / 2 - .1, i * .2, 0], len: 1.05, w: .38, th: .03, tip: .3, belly: .2, cols: [TD, T, TL] });
    for (const s of [-1, 1]) {
      kit.tube([[s * .3, -.5, .2], [s * .3, -1.05, .12]], [.1, .07], { n: 16, capStart: false, turn: FINE, color: C.GOLD });
      for (const a of [-.35, .35]) tooth(kit, [s * .3 + Math.sin(a) * .04, -1.08, .06], [s * .3 + Math.sin(a) * .14, -1.15, -.08], .04, C.CLAW);
    }
  });
  rig('harrier', { hip: 5, hitbox: [6, 2.4, 4.4], gait: 'fly', core: 'CreatureHarrier', flap: 5, breath: .06,
    segs: [{ shape: 'FeatherWing', at: [.6, .25, -.2], role: 'wing', k: [3.6, 2.2, 2.8] }, { shape: 'FeatherWing', at: [-.6, .25, -.2], role: 'wing', mirror: 'roll', k: [3.6, 2.2, 2.8] }],
    glow: glowEyes(.35, .55, -1.95, .11, 'E9F5FF').concat([{ kind: 'rune', at: [0, .95, -1.35], r: .16, color: 'CFE8FF' }]),
    anchors: { crown: [0, .9, -1.6], shoulder: [.6, .5, -.3], chest: [0, -.2, -1.3], ring: 3 } });

  // Gloomfang Spider (hip 1.6): a banded abdomen with a sigil, thorax, eye
  // cluster, chelicerae and fangs.
  creature('CreatureSpider', { smooth: ORG, tint: '4B3F72', kind: 'creature', boss: true }, kit => {
    kit.group({ pos: [0, .5, 1.35], rot: [-PI / 2 - .2, 0, 0] }, () => kit.lathe([[0, -1.55], [.5, -1.45], [.88, -1.2], [1.15, -.85], [1.3, -.45], [1.38, 0], [1.36, .4], [1.24, .8], [1.0, 1.15], [.66, 1.4], [.3, 1.53], [0, 1.56]],
      { n: 22, sz: .92, turn: 20 * DEG, color: bands(TL, TD, T, TD, T, TD, T, TD, T, TL, TL) }));
    ell(kit, 0, .05, -.55, .9, .7, .95, [TD, TD, T], 2);
    ell(kit, 0, .05, -1.35, .55, .5, .5, [TD, TD, T], 2);
    for (const [x, y, z, r] of [[-.3, .35, -1.72, .11], [.3, .35, -1.72, .11], [-.52, .18, -1.58, .08], [.52, .18, -1.58, .08]]) eye(kit, x, y, z, r, C.ROSE);
    for (const s of [-1, 1]) {
      kit.tube([[s * .22, -.2, -1.6], [s * .25, -.35, -1.7], [s * .26, -.5, -1.74]], [.15, .13, .11], { n: 16, capStart: false, capEnd: false, color: T });
      horn(kit, [[s * .26, -.48, -1.74], [s * .24, -.66, -1.72], [s * .17, -.8, -1.62], [s * .1, -.86, -1.52]], .1, C.BONE);
    }
    for (let i = 1; i < 5; i++) tooth(kit, [(i - 2.5) * .35, 1.55, .9 + (i % 2) * .5], [(i - 2.5) * .4, 1.88, 1.0 + (i % 2) * .5], .07, C.HORN);
  });
  rig('spider', { hip: 1.6, hitbox: [6, 3, 5.6], gait: 'octo', core: 'CreatureSpider', stride: 1.6, breath: .04, amp: .16,
    segs: [-1.0, -.6, -.2, .2].flatMap((z, i) => [
      { shape: 'SpiderLeg', at: [.62, .05, z], rot: [0, .55 - i * .37, 0], role: i % 2 ? 'legB' : 'legA', k: [2.4, 1.95, 2.4] },
      { shape: 'SpiderLeg', at: [-.62, .05, z], rot: [0, -.55 + i * .37, 0], role: i % 2 ? 'legA' : 'legB', mirror: 'yaw', k: [2.4, 1.95, 2.4] }]),
    glow: [[-.3, .35, -1.72, .11], [.3, .35, -1.72, .11], [-.52, .18, -1.58, .08], [.52, .18, -1.58, .08]].map(([x, y, z, r]) => ({ kind: 'eye', at: [x, y, z - r * .55], r: r * .62, color: 'D65DB1' }))
      .concat([{ kind: 'rune', at: [0, 1.78, 1.25], r: .24, color: 'B388EB' }]),
    anchors: { crown: [0, .75, -.6], shoulder: [.9, .55, -.5], chest: [0, 0, -1.4], ring: 3.2 } });

  // Void Wisp (hip 4, floating): a flame-crowned orb in a torus cage.
  creature('CreatureWisp', { smooth: ORG, tint: '6A4C93', kind: 'creature' }, kit => {
    kit.lathe([[0, -.95], [.35, -.88], [.62, -.7], [.82, -.4], [.9, -.05], [.86, .25], [.7, .55], [.5, .85], [.36, 1.15], [.25, 1.45], [.15, 1.68], [.07, 1.82], [0, 1.9]],
      { n: 20, turn: 22 * DEG, color: bands(TD, TD, T, T, T, T, TL, TL, TL, TL, TL), wobble: l => [0, l >= 7 ? (l - 6) * .08 : 0] });
    torus(kit, { pos: [0, 0, 0], rot: [.45, 0, 0], R: 1.25, r: .05, n: 22, m: 16, color: C.INK });
    ell(kit, 0, -.95, .4, .32, .32, .32, T, 1);
    eyes(kit, .28, .15, -.78, .12, C.GLINT);
  });
  rig('wisp', { hip: 4, hitbox: [3.4, 3.4, 3.4], gait: 'float', core: 'CreatureWisp', breath: .12,
    segs: [0, 1, 2, 3].map(i => ({ shape: 'WispShard', at: [Math.cos(i * PI / 2) * 1.9, (i % 2 ? .3 : -.2), Math.sin(i * PI / 2) * 1.9], role: 'orbit', k: 1.3, phase: i * PI / 2 })),
    glow: glowEyes(.28, .15, -.78, .12, 'FFFFFF').concat([{ kind: 'core', at: [0, 0, 0], r: .55, color: 'C9B6FF' }]),
    anchors: { crown: [0, 1.95, 0], chest: [0, 0, -.9], ring: 2 } });

  // Reef Lurker (hip 1.6): a toothy angler-lizard with a glowing lure and fins.
  creature('CreatureLurker', { smooth: ORG, tint: '4F8FBF', kind: 'creature', boss: true }, kit => {
    along(kit, [0, 0, .3], [[.45, -2.5], [.68, -2.4], [.88, -2.2], [1.02, -1.85], [1.1, -1.4], [1.14, -.9], [1.15, -.4], [1.16, .1], [1.15, .5], [1.11, .95], [1.05, 1.4], [.98, 1.75], [.85, 1.92], [.5, 2.0], [0, 2.02]], { n: 20, sz: 1.05, turn: 22 * DEG, color: dorsal(TD, T, TL) });
    along(kit, [0, .15, -1.7], [[1.0, 0], [1.1, .2], [1.15, .42], [1.13, .66], [1.06, .92], [.92, 1.18], [.72, 1.4], [.45, 1.56], [.2, 1.65], [0, 1.68]], { n: 20, sz: .85, turn: 28 * DEG, color: dorsal(TD, T, TL) }, .05);
    along(kit, [0, -.45, -1.6], [[.9, 0], [.95, .3], [.92, .6], [.78, .95], [.55, 1.3], [.28, 1.55], [0, 1.65]], { n: 20, sz: .35, turn: 28 * DEG, color: TD }, -.12);
    for (let i = 0; i < 4; i++) { const a = -1.0 + i * .66; tooth(kit, [Math.sin(a) * .8, -.15, -2.55 - Math.cos(a) * .55], [Math.sin(a) * .8, -.46 - (i % 3) * .04, -2.58 - Math.cos(a) * .55], .055, C.BONE) }
    eyes(kit, .62, .65, -2.85, .16, C.AMBER);
    kit.tube([[0, 1.2, -1.9], [0, 1.55, -1.98], [0, 1.85, -2.25], [0, 1.98, -2.6], [0, 1.95, -2.85]], [.085, .075, .065, .055, .045], { n: 16, capStart: false, turn: 40 * DEG, color: TD });
    blade(kit, { pos: [0, 1.15, -.3], rot: [-.45, 0, 0], len: .85, w: 1.1, th: .05, cols: [TL] });
    for (const s of [-1, 1]) blade(kit, { pos: [s * 1.0, -.6, -.5], rot: [PI / 2, 0, s * -1.1], len: .9, w: .6, th: .04, belly: .4, sweep: .25, cols: [T, TL] });
  });
  rig('lurker', { hip: 1.6, hitbox: [3, 3.6, 7.6], gait: 'slither', core: 'CreatureLurker', stride: 2.4, breath: .06,
    segs: [{ shape: 'FishTail', at: [0, .05, 2.2], role: 'tail', k: [2.6, 2.6, 2.6] }],
    glow: glowEyes(.62, .65, -2.85, .16, 'FFE66D').concat([{ kind: 'core', at: [0, 2.05, -2.95], r: .26, color: 'B8FFF4' }]),
    anchors: { crown: [0, 1.25, -1.6], shoulder: [.95, .6, -1.0], chest: [0, -.2, -2.4], ring: 3.4 } });

  // Tempest Wraith (hip 3.6, floating): hooded storm-cloak with folds, torn
  // cloth strips and a void face.
  creature('CreatureWraith', { smooth: ORG, tint: '4A5A7A', kind: 'creature', boss: true }, kit => {
    // Cloak with soft vertical folds (a slow wave in the ring) and a flared hem.
    kit.lathe([[1.4, -2.95], [1.55, -2.85], [1.5, -2.6], [1.38, -2.25], [1.24, -1.75], [1.1, -1.2], [1.0, -.7], [.96, -.2], [1.02, .25], [1.1, .6], [1.02, .9], [.9, 1.12], [.6, 1.4]], {
      n: 24, sz: .78, turn: 24 * DEG, color: bands(TD, TL, TL, T, T, T, T, TD, TD, TD, TD, TD), jitter: (l, i) => 1 + Math.sin(i * PI * 4 / 24) * .035 * (l < 8 ? 1 : .3) });
    for (let i = 0; i < 2; i++) { const a = PI * .35 + i * PI * .75; blade(kit, { pos: [Math.cos(a) * 1.3, -2.55, Math.sin(a) * 1.0], rot: [PI, PI / 2 - a, 0], len: .5 + i * .12, w: .34, th: .025, tip: .2, belly: .15, cols: [TL] }) }
    // Hood with a brass rim band, the void face.
    kit.lathe([[.6, 1.15], [.85, 1.3], [.97, 1.6], [1.0, 1.85], [.95, 2.1], [.8, 2.4], [.55, 2.62], [.25, 2.75], [0, 2.78]], { n: 22, turn: 26 * DEG, color: bands(C.BRASS, T, T, T, T, TD, TD, TD) });
    ell(kit, 0, 1.6, -.48, .66, .72, .5, C.VOID, 2);
    eye(kit, -.27, 1.7, -.86, .1, C.ICE); eye(kit, .27, 1.7, -.86, .1, C.ICE);
    for (let i = 0; i < 1; i++) { const a = 0; stud(kit, Math.sin(a) * .98, .55 + Math.abs(a) * .2, -Math.cos(a) * .77, .07, .06, C.ICE, [0, -a + PI / 2, -PI / 2]) }
  });
  rig('wraith', { hip: 3.6, hitbox: [4, 5.6, 3], gait: 'float', core: 'CreatureWraith', breath: .12,
    segs: [{ shape: 'WraithArm', at: [1.0, .9, -.3], rot: [-.3, 0, .35], role: 'armA', k: 2.4 }, { shape: 'WraithArm', at: [-1.0, .9, -.3], rot: [-.3, 0, -.35], role: 'armB', mirror: 'yaw', k: 2.4 }],
    glow: glowEyes(.27, 1.7, -.86, .1, '7FDBFF').concat([0, 1, 2].map(i => ({ kind: 'mote', at: [Math.cos(i * 2.1) * 1.7, 2.6, Math.sin(i * 2.1) * 1.7], r: .14, color: 'CFE8FF', orbit: 1.4 }))),
    anchors: { crown: [0, 2.7, .05], shoulder: [1.0, 1.1, 0], chest: [0, .6, -.9], ring: 2.4 } });

  // Hollow Crypts Warden (hip 3.0, §60): an entombed barrow knight. A shroud
  // falls from a plated cuirass (brass gorget band), a lathed great-helm with a
  // void visor band and ice-lit eyes, domed pauldrons; the client seats a rune
  // glow on the breast. Six Wardens share it, tinted (strict organic bar).
  creature('CreatureWarden', { smooth: ORG, tint: 'C2733B', kind: 'creature', boss: true }, kit => {
    kit.lathe([[1.4, -2.95], [1.5, -2.6], [1.3, -1.7], [1.1, -.8], [1.15, .1], [1.38, .85], [1.28, 1.6], [.8, 2.08], [.46, 2.22]], {
      n: 24, sz: .8, turn: 18 * DEG, color: bands(TD, TL, T, TD, C.BRASS, C.IRON, C.IRON, C.IRON, C.BRASS),
    });
    kit.group({ pos: [0, 2.85, -.05] }, () => kit.lathe([[.5, -.72], [.76, -.58], [.86, -.24], [.88, .16], [.82, .48], [.64, .76], [.36, .94], [0, 1.0]], {
      n: 20, turn: 20 * DEG, color: bands(C.IRON, C.IRON, C.VOID, T, C.IRON, C.IRON, C.BRASS) }));
    eyes(kit, .26, 2.88, -.84, .09, C.ICE);
    for (const s of [-1, 1]) ell(kit, s * 1.42, 1.78, 0, .49, .4, .49, [C.IRON, T, TD], 2);
  });
  rig('warden', { hip: 3.0, hitbox: [4.2, 6.6, 3], gait: 'biped', core: 'CreatureWarden', stride: 2.0, breath: .06,
    segs: [
      { shape: 'StoneLeg', at: [-.62, -1.6, 0], role: 'legA', k: [1.25, 1.45, 1.25] }, { shape: 'StoneLeg', at: [.62, -1.6, 0], role: 'legB', k: [1.25, 1.45, 1.25] },
      { shape: 'StoneArm', at: [-1.72, 1.55, 0], role: 'armB', mirror: 'yaw', k: [1.45, 2.0, 1.45] }, { shape: 'StoneArm', at: [1.72, 1.55, 0], role: 'armA', k: [1.45, 2.0, 1.45] }],
    glow: glowEyes(.26, 2.88, -.84, .09, '9FE6FF').concat([{ kind: 'rune', at: [0, 1.0, -1.16], r: .26, color: 'B48CFF' }]),
    anchors: { crown: [0, 3.9, 0], shoulder: [1.6, 2.1, 0], chest: [0, 1.0, -1.1], ring: 2.6 } });

  // Starborn Sentinel (hip 4.2): marble titan, carved pectorals, a filigree
  // gold girdle, inset rune grooves, a star core, a crystal head and a halo.
  creature('CreatureSentinel', { smooth: ORG, tint: '5FA8D3', kind: 'creature', boss: true }, kit => {
    // Marble torso running down into the gold girdle and iron hips (one lathe).
    kit.lathe([[0, -1.92], [.7, -1.86], [1.1, -1.7], [1.24, -1.5], [1.15, -1.25], [1.22, -.8], [1.45, 0], [1.62, .8], [1.58, 1.4], [1.4, 1.95], [1.0, 2.38], [.5, 2.55], [0, 2.58]],
      { n: 20, sz: .7, turn: 24 * DEG, color: bands(C.IRON, C.IRON, C.BRASS, C.GOLD, C.GOLD, T, C.RUNE, TL, TL, T, TD, TD) });
    // Carved pectorals: two domed marble plates.
    for (const s of [-1, 1]) stud(kit, s * .62, 1.55, -1.02, .55, .2, TL, [-PI / 2, 0, 0]);
    kit.group({ pos: [0, 1.0, -1.08], rot: [-PI / 2, 0, 0] }, () => kit.lathe([[.6, -.05], [.68, .06], [.6, .11], [.35, .13], [0, .135]], { n: 16, turn: FINE, color: bands(C.GOLD, C.GOLD, C.SOCKET, C.SOCKET) }));
    kit.group({ pos: [0, 3.15, 0] }, () => kit.lathe([[0, -.75], [.28, -.5], [.48, -.2], [.55, .05], [.48, .3], [.3, .62], [0, .95]], { n: 16, turn: 20 * DEG, color: bands(TD, TL, C.ICE, C.ICE, C.ICE, C.GLINT) }));
    torus(kit, { pos: [0, 3.3, .1], rot: [PI / 2, 0, 0], R: 1.45, r: .07, n: 22, m: 16, color: C.GOLD });
  });
  rig('sentinel', { hip: 4.2, hitbox: [5.4, 8.4, 3], gait: 'biped', core: 'CreatureSentinel', stride: 2.4, breath: .05, rear: .6, wind: .6,
    segs: [
      { shape: 'StoneLeg', at: [-.8, -1.5, 0], role: 'legA', k: [1.8, 2.75, 1.8] }, { shape: 'StoneLeg', at: [.8, -1.5, 0], role: 'legB', k: [1.8, 2.75, 1.8] },
      { shape: 'StoneArm', at: [-2.05, 1.8, 0], role: 'armB', mirror: 'yaw', k: [2.2, 3.0, 2.2] }, { shape: 'StoneArm', at: [2.05, 1.8, 0], role: 'armA', k: [2.2, 3.0, 2.2] },
      ...[0, 1, 2, 3].map(i => ({ shape: 'CrystalShard', at: [Math.cos(i * PI / 2 + PI / 4) * 3.0, 1.2, Math.sin(i * PI / 2 + PI / 4) * 3.0], role: 'orbit', k: 1.6, phase: i * PI / 2 }))],
    glow: [{ kind: 'core', at: [0, 1.0, -1.2], r: .45, color: 'FFD166' }, { kind: 'eye', at: [0, 3.2, -.55], r: .18, color: 'FFF4C2' }],
    anchors: { crown: [0, 4.15, 0], shoulder: [2.05, 2.25, 0], chest: [0, 1.0, -1.25], ring: 3.4 } });

  // Serpent (hip 2.2): horned sea-serpent head and neck (coils follow).
  creature('CreatureSerpent', { smooth: ORG, tint: '3FB8AF', kind: 'creature', boss: true }, kit => {
    kit.tube([[0, -.9, -.2], [0, -.5, -.75], [0, -.1, -1.3], [0, .25, -1.85], [0, .6, -2.4], [0, .8, -2.8], [0, .95, -3.15]], [.85, .82, .78, .74, .7, .66, .62], { n: 22, capStart: false, capEnd: false, color: (i, k, p) => p[1] > -.2 + i * .2 + .4 ? TD : T });
    along(kit, [0, 1.15, -3.2], [[.75, 0], [.83, .2], [.86, .42], [.8, .7], [.68, .98], [.5, 1.25], [.3, 1.5], [.12, 1.6], [0, 1.62]], { n: 20, sz: .85, color: dorsal(TD, T, TL) }, .05);
    along(kit, [0, .62, -3.3], [[.6, 0], [.62, .3], [.56, .6], [.42, .9], [.22, 1.15], [0, 1.25]], { n: 20, sz: .35, color: TD }, -.15);
    for (let i = 0; i < 4; i++) { const a = -.9 + i * .6; tooth(kit, [Math.sin(a) * .45, .74, -4.1 - Math.cos(a) * .3], [Math.sin(a) * .44, .52, -4.12 - Math.cos(a) * .3], .045, C.BONE) }
    eyes(kit, .55, 1.45, -4.1, .15, C.GOLD);
    for (const s of [-1, 1]) {
      horn(kit, [[s * .45, 1.75, -3.4], [s * .62, 2.15, -3.1], [s * .72, 2.5, -2.65], [s * .6, 2.75, -2.0]], .14, C.BONE);
      kit.tube([[s * .62, .95, -4.3], [s * 1.0, .75, -4.4], [s * 1.38, .45, -4.15], [s * 1.55, .2, -3.9]], [.05, .04, .028, .018], { n: 16, capStart: false, capEnd: false, turn: FINE, color: TL });
    }
    for (let i = 0; i < 2; i++) blade(kit, { pos: [0, .7 + i * .45, -.9 - i * 1.2], rot: [-.55, 0, 0], len: .6, w: .7, th: .035, belly: .45, sweep: .2, cols: [TL, C.GLASS] });
  });
  rig('serpent', { hip: 2.2, hitbox: [3, 4.4, 9.4], gait: 'slither', core: 'CreatureSerpent', stride: 3, breath: .05, rear: .8,
    segs: [
      { shape: 'SerpentCoil', at: [0, -.85, -.2], role: 'coil', k: 1.05, phase: 0 }, { shape: 'SerpentCoil', at: [0, -1.15, .9], role: 'coil', k: .95, phase: 1 },
      { shape: 'SerpentCoil', at: [0, -1.35, 1.9], role: 'coil', k: .82, phase: 2 }, { shape: 'SerpentTail', at: [0, -1.5, 2.72], role: 'coil', k: 1.2, phase: 3 }],
    glow: glowEyes(.55, 1.45, -4.1, .15, 'F6FF8F'), anchors: { crown: [0, 2.0, -3.4], shoulder: [.75, .9, -1.4], chest: [0, .2, -2.6], ring: 3.6 } });

  // Crab (hip 1.4): ridged, spiked shell with coral growths and stalked eyes.
  creature('CreatureCrab', { smooth: ORG, tint: 'D9774B', kind: 'creature', boss: true }, kit => {
    kit.lathe([[0, -.72], [1.0, -.7], [1.55, -.66], [1.73, -.58], [1.85, -.42], [1.98, -.28], [2.04, -.1], [2.05, .1], [1.98, .28], [1.8, .48], [1.48, .66], [1.1, .82], [.7, .92], [.32, .97], [0, .98]],
      { n: 24, sz: .78, turn: 24 * DEG, color: bands(TL, TL, TL, TL, TL, TD, T, T, TD, T, T, T, TL, TL) });
    for (let i = 0; i < 7; i++) { const a = PI + .4 + i * (PI - .8) / 6; tooth(kit, [Math.cos(a) * 1.95, .05, Math.sin(a) * 1.52], [Math.cos(a) * 2.28, .14, Math.sin(a) * 1.76], .1, C.BONE) }
    ell(kit, .55, .86, .35, .26, .14, .24, C.CORAL, 1);
    for (const s of [-1, 1]) {
      kit.tube([[s * .42, .55, -1.3], [s * .44, .85, -1.38], [s * .45, 1.15, -1.46], [s * .45, 1.38, -1.5]], [.1, .09, .08, .075], { n: 16, capStart: false, turn: FINE, color: TD });
      eye(kit, s * .45, 1.48, -1.56, .12, C.AMBER);
    }
    for (const x of [-.25, 0, .25]) tooth(kit, [x, -.02, -1.5], [x, -.28, -1.6], .06, C.BONE);
  });
  rig('crab', { hip: 1.4, hitbox: [6.2, 2.8, 4.4], gait: 'hex', core: 'CreatureCrab', stride: 1.4, breath: .04,
    segs: [-.5, .4, 1.3].flatMap((z, i) => [
      { shape: 'ChitinLeg', at: [1.5, -.35, z], rot: [0, .2 - i * .25, 0], role: i % 2 ? 'legB' : 'legA', k: [1.6, 1.2, 1.6] },
      { shape: 'ChitinLeg', at: [-1.5, -.35, z], rot: [0, -.2 + i * .25, 0], role: i % 2 ? 'legA' : 'legB', mirror: 'yaw', k: [1.6, 1.2, 1.6] }])
      .concat([{ shape: 'CrabClaw', at: [1.45, -.05, -1.36], rot: [0, -.25, 0], role: 'claw', k: 1.6, attack: [.5, -.22] }, { shape: 'CrabClaw', at: [-1.45, -.05, -1.36], rot: [0, .25, 0], role: 'claw', mirror: 'roll', k: 1.6, attack: [.5, -.22] }]),
    glow: [{ kind: 'eye', at: [-.45, 1.5, -1.75], r: .1, color: 'FFE680' }, { kind: 'eye', at: [.45, 1.5, -1.75], r: .1, color: 'FFE680' }],
    anchors: { crown: [0, .95, 0], shoulder: [1.4, .5, -.6], chest: [0, .2, -1.5], ring: 3.2 } });

  // Ray (hip 2.8, flying): a manta disc with cephalic horns and a whip tail.
  creature('CreatureRay', { smooth: ORG, tint: '8FB8D6', kind: 'creature' }, kit => {
    along(kit, [0, 0, .2], [[0, -2.0], [.3, -1.95], [.6, -1.75], [.9, -1.4], [1.1, -.9], [1.2, -.3], [1.18, .2], [1.1, .65], [.92, 1.1], [.7, 1.45], [.45, 1.75], [.2, 1.88], [0, 1.9]], { n: 20, sz: .42, turn: 18 * DEG, color: dorsal(TD, T, C.FUR) });
    kit.tube([[0, 0, 1.9], [0, .03, 2.5], [0, .08, 3.25], [0, .14, 3.95], [0, .2, 4.6]], [.16, .12, .08, .045, .02], { n: 16, capStart: false, capEnd: false, color: TD });
    blade(kit, { pos: [0, .2, 4.45], rot: [-PI / 2 + .3, 0, 0], len: .4, w: .22, th: .025, cols: [TL] });
    for (const s of [-1, 1]) kit.tube([[s * .55, 0, -1.6], [s * .68, -.03, -1.95], [s * .68, -.18, -2.28], [s * .62, -.3, -2.45]], [.16, .13, .09, .05], { n: 16, capStart: false, color: TD });
    eyes(kit, .82, .25, -1.45, .12, C.ICE);
  });
  rig('ray', { hip: 2.8, hitbox: [7.4, 1.8, 5.4], gait: 'glide', core: 'CreatureRay', flap: 2.2, breath: .08,
    segs: [{ shape: 'RayFin', at: [.95, 0, .2], role: 'wing', k: [2.6, 1.0, 2.9] }, { shape: 'RayFin', at: [-.95, 0, .2], role: 'wing', mirror: 'roll', k: [2.6, 1.0, 2.9] }],
    glow: glowEyes(.82, .25, -1.45, .12, 'BFF7E6').concat([{ kind: 'rune', at: [0, .4, .5], r: .2, color: 'BFF7E6' }]),
    anchors: { crown: [0, .45, -.8], chest: [0, -.3, -1.2], ring: 3.4 } });

  // Driftbell Jelly (hip 3.4, floating): a bell (n = 28) with frill lobes, an
  // inner glow chamber and four oral arms.
  creature('CreatureJelly', { smooth: ORG, tint: 'B39DDB', kind: 'creature' }, kit => {
    // Bell running into its rolled frill lip (one lathe), the dark glow chamber inside.
    kit.lathe([[1.2, .1], [1.5, -.1], [1.7, -.3], [1.8, -.25], [1.8, -.1], [1.72, .05], [1.7, .15], [1.66, .45], [1.58, .8], [1.45, 1.15], [1.28, 1.5], [1.05, 1.85], [.78, 2.15], [.5, 2.4], [.25, 2.56], [0, 2.62]],
      { n: 24, turn: 24 * DEG, color: bands(C.VOID, TL, TL, TL, TL, TD, T, T, T, TL, C.GLINT, T, TL, TL, TL) });
    kit.lathe([[1.2, .1], [1.05, .2], [.8, .3], [.4, .36], [0, .38]], { n: 24, color: C.VOID });
    for (let i = 0; i < 4; i++) { const a = i * PI / 2 + PI / 4; kit.tube([[Math.cos(a) * .35, 0, Math.sin(a) * .35], [Math.cos(a) * .48, -.5, Math.sin(a) * .48], [Math.cos(a) * .4, -.95, Math.sin(a) * .4], [Math.cos(a) * .25, -1.4, Math.sin(a) * .25]], [.16, .12, .08, .03], { n: 16, capStart: false, capEnd: false, color: bands(TL, T, TL) }) }
    eyes(kit, .45, 1.35, -1.38, .13, C.GLINT);
  });
  rig('jelly', { hip: 3.4, hitbox: [3.8, 5.6, 3.8], gait: 'float', core: 'CreatureJelly', breath: .18, pulse: true,
    segs: [0, 1, 2, 3, 4, 5].map(i => ({ shape: 'JellyTendril', at: [Math.cos(i * PI / 3) * 1.25, -.15, Math.sin(i * PI / 3) * 1.25], role: 'tendril', k: [1.6, 2.6 + (i % 2) * .6, 1.6], phase: i })),
    glow: glowEyes(.45, 1.35, -1.38, .13, 'FFFFFF').concat([{ kind: 'core', at: [0, 1.1, 0], r: .6, color: 'E8DBFF' }]),
    anchors: { crown: [0, 2.6, 0], chest: [0, 1.0, -1.5], ring: 2.2 } });

  // Riftmaw Stalker (hip 2.2): a hulking rift hound with crystal spines.
  creature('CreatureRiftmaw', { smooth: ORG, tint: '5B3F8C', kind: 'creature' }, kit => {
    along(kit, [0, .25, .3], [[.4, -2.3], [.7, -2.2], [.95, -2.0], [1.12, -1.6], [1.2, -1.2], [1.3, -.7], [1.35, -.2], [1.45, .3], [1.5, .8], [1.45, 1.2], [1.4, 1.6], [1.25, 1.9], [1.0, 2.15], [.5, 2.3], [0, 2.33]], { n: 20, sx: .9, turn: 20 * DEG, color: dorsal(TD, T, TL) });
    along(kit, [0, .95, -2.6], [[.75, 0], [.82, .2], [.85, .4], [.8, .62], [.72, .85], [.6, 1.05], [.48, 1.25], [.3, 1.4], [0, 1.47]], { n: 18, sz: .85, color: dorsal(TD, T, TL) }, .12);
    along(kit, [0, .35, -2.7], [[.65, 0], [.66, .25], [.62, .5], [.5, .78], [.3, 1.0], [0, 1.15]], { n: 16, sz: .4, color: TD }, -.25);
    for (let i = 0; i < 5; i++) { const a = -1.0 + i * .5; tooth(kit, [Math.sin(a) * .55, .62, -3.55 - Math.cos(a) * .2], [Math.sin(a) * .53, .38 - (i % 2) * .08, -3.56 - Math.cos(a) * .2], .05, C.BONE) }
    eyes(kit, .45, 1.25, -3.6, .13, C.LAVENDER);
    for (let i = 0; i < 4; i++) {
      const z = -1.6 + i * 1.0, h = 1.3 - i * .18;
      kit.group({ pos: [0, 1.32 - i * .05, z], rot: [-.35, 0, 0] }, () => kit.lathe([[.1, -.2], [.18, 0], [.21, .25], [.19, h * .45], [.12, h * .75], [.05, h * .92], [0, h]], { n: 16, turn: FINE, color: bands(TL, TL, C.GLASS, C.GLASS, C.ICE, C.ICE) }));
    }
  });
  rig('riftmaw', { hip: 2.2, hitbox: [3.6, 4.2, 7.2], gait: 'quad', core: 'CreatureRiftmaw', stride: 2.6, breath: .07,
    segs: [
      { shape: 'ClawLeg', at: [-.95, -.4, -1.6], role: 'legA', k: [1.7, 1.85, 1.7] }, { shape: 'ClawLeg', at: [.95, -.4, -1.6], role: 'legB', k: [1.7, 1.85, 1.7] },
      { shape: 'ClawLeg', at: [-.9, -.4, 1.6], role: 'legB', k: [1.6, 1.85, 1.6] }, { shape: 'ClawLeg', at: [.9, -.4, 1.6], role: 'legA', k: [1.6, 1.85, 1.6] },
      { shape: 'ScaleTail', at: [0, .6, 2.35], rot: [-.3, 0, 0], role: 'tail', k: 2.4 }],
    glow: glowEyes(.45, 1.25, -3.6, .13, 'C77DFF').concat([{ kind: 'rune', at: [0, 1.55, .1], r: .16, color: 'C77DFF', bar: [.18, 3.2] }]),
    anchors: { crown: [0, 1.75, -2.4], shoulder: [1.1, 1.1, -1.5], chest: [0, .3, -2.4], ring: 3.4 } });

  // Shardglass Seer (hip 3.2, floating): crystal-faced oracle in a folded robe
  // with a gold hem, hood folds, sleeves of torn strips, a halo torus.
  creature('CreatureSeer', { smooth: ORG, tint: '7A5BC4', kind: 'creature', boss: true }, kit => {
    kit.lathe([[1.25, -2.95], [1.36, -2.85], [1.3, -2.7], [1.22, -2.3], [1.12, -1.8], [1.02, -1.2], [.92, -.6], [.86, -.1], [.92, .4], [.95, .7], [.82, 1.0], [.6, 1.15], [.4, 1.2]], {
      n: 22, sz: .85, turn: 21 * DEG, color: bands(C.GOLD, C.GOLD, TL, TL, T, T, T, T, TD, TD, TD, TD) });
    kit.group({ pos: [0, 1.65, 0] }, () => kit.lathe([[0, -.6], [.22, -.42], [.38, -.2], [.46, .05], [.4, .3], [.25, .55], [0, .8]], { n: 16, turn: 20 * DEG, color: bands(C.ICE, C.ICE, C.ICE, C.GLINT, C.ICE, C.ICE) }));
    kit.lathe([[.85, 1.25], [.88, 1.5], [.84, 1.8], [.74, 2.1], [.58, 2.35], [.38, 2.55], [.18, 2.7], [0, 2.75]], { n: 22, sz: .95, color: bands(C.GOLD, TD, TD, TD, TD, TD, TD) });
    ell(kit, 0, 1.75, -.5, .55, .62, .3, C.VOID, 1);
    torus(kit, { pos: [0, 3.05, 0], rot: [-.25, 0, 0], R: 1.15, r: .06, n: 18, m: 16, color: C.GOLD });
  });
  rig('seer', { hip: 3.2, hitbox: [3.4, 6.2, 3.4], gait: 'float', core: 'CreatureSeer', breath: .1,
    segs: [{ shape: 'WraithArm', at: [.95, .75, -.2], rot: [-.25, 0, .3], role: 'armA', k: 2.1 }, { shape: 'WraithArm', at: [-.95, .75, -.2], rot: [-.25, 0, -.3], role: 'armB', mirror: 'yaw', k: 2.1 },
      ...[0, 1, 2, 3, 4].map(i => ({ shape: 'CrystalShard', at: [Math.cos(i * 2 * PI / 5) * 2.3, .7 + (i % 2) * .5, Math.sin(i * 2 * PI / 5) * 2.3], role: 'orbit', k: 1.25, phase: i * 2 * PI / 5 }))],
    glow: [{ kind: 'eye', at: [-.2, 1.7, -.42], r: .1, color: 'FFFFFF' }, { kind: 'eye', at: [.2, 1.7, -.42], r: .1, color: 'FFFFFF' }, { kind: 'core', at: [0, 1.65, 0], r: .3, color: 'BFF4FF' }],
    anchors: { crown: [0, 2.8, 0], shoulder: [.95, 1.0, 0], chest: [0, .5, -.95], ring: 2 } });

  // Crownforged Colossus (hip 4.6): a lofted forge-construct torso (n = 28)
  // with trim bands, panel seams and rivets, a furnace core, a sculpted helm
  // with brow, visor and jaw, and a lofted crystal crest.
  creature('CreatureColossus', { smooth: HARD, tint: '8A6E9E', kind: 'creature', boss: true }, kit => {
    kit.lathe([[1.1, -1.2], [1.3, -1.08], [1.5, -.85], [1.7, -.4], [1.85, .1], [1.92, .45], [1.97, .75], [2.03, 1.0], [2.05, 1.12], [2.0, 1.6], [1.96, 1.8], [1.85, 2.2], [1.4, 2.7], [.7, 2.9], [0, 2.96]],
      { n: 22, sz: .7, turn: 22 * DEG, color: bands(TD, TD, T, T, T, T, T, C.GOLD, C.GOLD, T, T, T, TL, TL) });
    kit.lathe([[0, -1.78], [.8, -1.76], [1.2, -1.72], [1.32, -1.6], [1.35, -1.45], [1.25, -1.28], [1.15, -1.18]], { n: 20, sz: .72, turn: 28 * DEG, color: C.IRON });
    kit.group({ pos: [0, 1.2, -1.42], rot: [-PI / 2, 0, 0] }, () => kit.lathe([[.75, -.05], [.8, .05], [.82, .1], [.72, .17], [.6, .22], [.3, .24], [0, .245]], { n: 20, turn: FINE, color: bands(C.IRON, C.GOLD, C.GOLD, C.IRON, C.SOCKET, C.SOCKET) }));
    kit.group({ pos: [0, 2.9, -.2] }, () => {
      kit.lathe([[.75, -.05], [.85, .15], [.92, .38], [.94, .52], [.94, .64], [.9, .78], [.8, .98], [.64, 1.14], [.42, 1.25], [.2, 1.3], [0, 1.32]], { n: 20, sz: .9, color: bands(TD, TD, T, C.SOCKET, C.SOCKET, T, C.BRASS, TL, TL, TL) });
      for (let i = 0; i < 3; i++) kit.group({ pos: [(i - 1) * .4, 1.15, 0], rot: [0, 0, (i - 1) * -.22] }, () =>
        kit.lathe([[0, -.15], [.16, .1], [.18, .4], [.13, .8 - Math.abs(i - 1) * .2], [.06, 1.05 - Math.abs(i - 1) * .3], [0, 1.25 - Math.abs(i - 1) * .35]], { n: 16, turn: FINE, color: bands(TL, C.GLASS, C.GLASS, C.ICE, C.ICE) }));
    });
  });
  rig('colossus', { hip: 4.6, hitbox: [6.2, 9.2, 4], gait: 'biped', core: 'CreatureColossus', stride: 3, breath: .05,
    segs: [
      { shape: 'GolemLeg', at: [-.95, -1.6, 0], role: 'legA', k: [2.2, 3.0, 2.2] }, { shape: 'GolemLeg', at: [.95, -1.6, 0], role: 'legB', k: [2.2, 3.0, 2.2] },
      { shape: 'GolemArm', at: [-2.5, 2.35, 0], role: 'armB', mirror: 'yaw', k: [2.8, 3.1, 2.8] }, { shape: 'GolemArm', at: [2.5, 2.35, 0], role: 'armA', k: [2.8, 3.1, 2.8] }],
    glow: [{ kind: 'eye', at: [0, 3.65, -1.08], r: .22, color: 'FFB347', bar: [1.2, .16] }, { kind: 'core', at: [0, 1.2, -1.6], r: .48, color: 'FFB347' }],
    anchors: { crown: [0, 4.85, -.2], shoulder: [2.5, 2.85, 0], chest: [0, 1.2, -1.7], ring: 3.8 } });

  // Voidcrown Drake (hip 3.6, flying) and the Wyrm world boss.
  const drakeBody = (kit, wyrm) => {
    along(kit, [0, 0, .5], [[.3, -2.2], [.6, -2.1], [.85, -1.9], [1.02, -1.55], [1.1, -1.1], [1.14, -.6], [1.15, -.1], [1.12, .4], [1.05, .9], [.9, 1.3], [.7, 1.7], [.5, 1.92], [.25, 2.02], [0, 2.05]], { n: 20, sx: .95, turn: 24 * DEG, color: dorsal(TD, T, wyrm ? TL : C.GOLD) });
    kit.tube([[0, .4, -1.35], [0, .7, -1.68], [0, 1.0, -2.0], [0, 1.25, -2.35], [0, 1.45, -2.65], [0, 1.55, -2.9], [0, 1.6, -3.1]], [.62, .57, .52, .48, .44, .41, .4], { n: 18, capStart: false, capEnd: false, color: (i, k, p) => p[1] > 0 ? TD : TL });
    along(kit, [0, 1.6, -3.05], [[.48, 0], [.53, .18], [.55, .38], [.5, .62], [.42, .85], [.3, 1.08], [.18, 1.28], [.08, 1.4], [0, 1.45]], { n: 18, sz: .8, color: dorsal(TD, T, TL) }, .06);
    along(kit, [0, 1.25, -3.2], [[.4, 0], [.4, .3], [.35, .6], [.25, .85], [.12, 1.05], [0, 1.15]], { n: 20, sz: .35, color: TD }, -.18);
    for (const a of [-.5, .5]) tooth(kit, [Math.sin(a) * .3, 1.42, -4.1 - Math.cos(a) * .12], [Math.sin(a) * .29, 1.22, -4.11 - Math.cos(a) * .12], .04, C.BONE);
    eyes(kit, .36, 1.85, -3.75, .11, C.LAVENDER);
    for (const s of [-1, 1]) {
      horn(kit, [[s * .3, 2.0, -3.2], [s * .5, 2.35, -2.8], [s * .62, 2.6, -2.3], [s * .58, 2.75, -1.8]], .14, C.HORN);
      if (wyrm) tooth(kit, [s * .42, 1.7, -3.0], [s * 1.2, 1.86, -2.4], .09, C.HORN);
    }
    for (const [y, z, h, l] of (wyrm ? [] : [[1.2, -.1, .65, .65]]))
      blade(kit, { pos: [0, y, z], rot: [-.5, 0, 0], len: h, w: l, th: .06, cols: [wyrm ? C.GLASS : TL] });
    if (wyrm) {
      for (const a of [0]) { blade(kit, { pos: [Math.sin(a) * .45, 1.55 + Math.cos(a) * .3, -2.45], rot: [.6, a, 0], len: .62 - Math.abs(a) * .15, w: .24, th: .035, tip: .05, cols: [TL, C.GLASS] }) }
    }
  };
  creature('CreatureDrake', { smooth: ORG, tint: '4B3F72', kind: 'creature' }, kit => drakeBody(kit, false));
  creature('CreatureWyrm', { smooth: ORG, tint: '2E2448', kind: 'creature', boss: true }, kit => drakeBody(kit, true));
  const drakeSegs = wyrm => [
    { shape: 'DrakeWing', at: [.75, .75, -.3], rot: [0, -.1, .15], role: 'wing', k: [wyrm ? 4.6 : 4.0, 2.5, wyrm ? 3.4 : 3.0] },
    { shape: 'DrakeWing', at: [-.75, .75, -.3], rot: [0, .1, -.15], role: 'wing', mirror: 'roll', k: [wyrm ? 4.6 : 4.0, 2.5, wyrm ? 3.4 : 3.0] },
    { shape: 'ClawLeg', at: [-.75, -.55, 1.2], rot: [.5, 0, 0], role: 'tuck', k: 1.5 }, { shape: 'ClawLeg', at: [.75, -.55, 1.2], rot: [.5, 0, 0], role: 'tuck', k: 1.5 },
    { shape: 'ScaleTail', at: [0, .1, 2.35], rot: [-.1, 0, 0], role: 'tail', k: wyrm ? 3.6 : 3.1 }]
    .concat(wyrm ? [{ shape: 'DrakeWing', at: [.8, .15, .9], rot: [0, -.45, .1], role: 'wing', k: [2.8, 1.8, 2.0] },
      { shape: 'DrakeWing', at: [-.8, .15, .9], rot: [0, .45, -.1], role: 'wing', mirror: 'roll', k: [2.8, 1.8, 2.0] }] : []);
  rig('drake', { hip: 3.6, hitbox: [5, 4, 9], gait: 'fly', core: 'CreatureDrake', flap: 3.2, breath: .06, segs: drakeSegs(false),
    glow: glowEyes(.36, 1.85, -3.75, .11, '8E7CF0').concat([{ kind: 'rune', at: [0, -1.05, .4], r: .2, color: '8E7CF0', bar: [.5, 2.6] }]),
    anchors: { crown: [0, 2.2, -3.0], shoulder: [.85, 1.0, -.9], chest: [0, .2, -1.6], ring: 4 } });
  rig('wyrm', { hip: 3.6, hitbox: [5.4, 4.4, 10], gait: 'fly', core: 'CreatureWyrm', flap: 2.8, breath: .06, segs: drakeSegs(true),
    glow: glowEyes(.36, 1.85, -3.75, .11, 'B48CFF').concat([{ kind: 'rune', at: [0, -1.05, .4], r: .22, color: 'B48CFF', bar: [.5, 2.6] }]),
    anchors: { crown: [0, 2.2, -3.0], shoulder: [.85, 1.0, -.9], chest: [0, .2, -1.6], ring: 4.4 } });

  // Sovereign (hip 4.4): the crowned marble king. Robe (n = 32) with
  // sinusoidal folds and a gold hem, a rolled fur mantle, a sculpted gold mask
  // under a glass helm, a heart gem, domed rivets on the breastplate.
  creature('CreatureSovereign', { smooth: ORG, tint: 'D9CBA3', kind: 'creature', boss: true }, kit => {
    kit.lathe([[1.0, -1.2], [1.18, -.8], [1.42, -.1], [1.58, .7], [1.6, 1.4], [1.5, 1.95], [1.2, 2.45], [.9, 2.75]], { n: 22, sz: .7, turn: 28 * DEG, color: bands(T, C.GOLD, T, TL, TL, T, T) });
    kit.lathe([[1.86, -4.38], [1.98, -4.34], [2.02, -4.24], [1.98, -4.05], [1.8, -3.3], [1.6, -2.55], [1.38, -1.8], [1.18, -1.3], [1.05, -1.0]], { n: 22, sz: .8, turn: 28 * DEG,
      color: bands(C.GOLD, C.GOLD, C.GOLD, C.CRIMSON, C.CRIMSON, C.CRIMSON, C.CRIMSON, C.CRIMSON) });
    // Mantle: crimson cape over the shoulders with a rolled fur collar.
    kit.lathe([[2.22, 2.2], [2.3, 2.35], [2.3, 2.5], [2.2, 2.68], [2.0, 2.85], [1.62, 3.02], [1.2, 3.12], [.7, 3.2]], { n: 22, sz: .72, turn: 28 * DEG, color: bands(C.CRIMSON, C.FUR, C.FUR, C.FUR, C.FUR, TD, TD) });
    kit.group({ pos: [0, 1.4, -1.12], rot: [-PI / 2, 0, 0] }, () => kit.lathe([[.62, -.05], [.7, .07], [.62, .13], [.35, .16], [0, .165]], { n: 16, turn: FINE, color: bands(C.GOLD, C.GOLD, C.SOCKET, C.SOCKET) }));
    // Helm: a glass dome over a sculpted gold mask.
    ell(kit, 0, 4.1, -.1, .85, .9, .85, C.GLASS, 2);
    kit.group({ pos: [0, 4.0, -.55] }, () => kit.lathe([[0, -.55], [.32, -.5], [.52, -.32], [.6, -.08], [.61, .1], [.58, .25], [.5, .4], [.3, .52], [0, .55]],
      { n: 18, sz: .45, turn: 34 * DEG, color: bands(C.GOLD, C.GOLD, C.BRASS, C.SOCKET, C.GOLD, C.BRASS, C.GOLD, C.GOLD) }));
  });
  rig('sovereign', { hip: 4.4, hitbox: [6, 9.4, 4], gait: 'biped', core: 'CreatureSovereign', stride: 2.2, breath: .05, rear: .4, wind: .45, swing: .3,
    segs: [
      { shape: 'StoneLeg', at: [-.8, -2.05, 0], role: 'legA', k: [1.6, 2.35, 1.6] }, { shape: 'StoneLeg', at: [.8, -2.05, 0], role: 'legB', k: [1.6, 2.35, 1.6] },
      { shape: 'StoneArm', at: [-2.4, 2.15, 0], role: 'armB', mirror: 'yaw', k: [2.0, 3.0, 2.0] }, { shape: 'SovereignArm', at: [2.4, 2.15, 0], role: 'armA', k: [2.0, 3.0, 2.0] },
      ...[0, 1, 2, 3].map(i => ({ shape: 'CrystalShard', at: [Math.cos(i * PI / 2 + PI / 4) * 3.6, 2.2, Math.sin(i * PI / 2 + PI / 4) * 3.6], role: 'orbit', k: 1.9, phase: i * PI / 2 }))],
    glow: [{ kind: 'eye', at: [-.3, 4.15, -.85], r: .14, color: 'FFE08A' }, { kind: 'eye', at: [.3, 4.15, -.85], r: .14, color: 'FFE08A' }, { kind: 'core', at: [0, 1.4, -1.25], r: .45, color: 'FFE08A' }],
    anchors: { crown: [0, 4.55, -.1], shoulder: [2.4, 2.55, 0], chest: [0, 1.4, -1.3], ring: 4 } });

  // Hollowcap Shrieker (hip 2.2): a towering mushroom (cap n = 32) with gill
  // fins, raised spots and a gaping mouth.
  creature('CreatureShrieker', { smooth: ORG, tint: 'C88B5A', kind: 'creature' }, kit => {
    kit.lathe([[.85, -1.9], [.8, -1.6], [.75, -1.2], [.68, -.7], [.65, -.2], [.66, .3], [.72, .7], [.8, 1.1]], { n: 18, color: bands(C.CLOTH, C.CLOTH, C.FUR, C.CLOTH, C.FUR, C.CLOTH, C.FUR) });
    // Cap with its gilled underside (one closed lathe: gills, rounded rim, dome).
    kit.lathe([[.75, 1.02], [1.2, .97], [1.7, .93], [2.1, .94], [2.28, 1.0], [2.35, 1.12], [2.34, 1.28], [2.28, 1.48], [2.12, 1.75], [1.85, 2.08], [1.5, 2.38], [1.1, 2.62], [.62, 2.8], [.25, 2.88], [0, 2.9]],
      { n: 26, turn: 24 * DEG, color: bands(C.FUR, C.FUR, C.FUR, TD, TD, TD, T, T, T, T, T, TL, TL, TL) });
    kit.lathe([[.68, .4], [.92, .45], [1.04, .52], [1.04, .58], [.92, .64], [.7, .7]], { n: 16, turn: FINE, color: C.FUR });
    for (const [a, h, rr, r] of [[.3, 2.15, 1.75, .3], [3.4, 2.4, 1.4, .28]]) {
      stud(kit, Math.cos(a) * rr, h + .02, Math.sin(a) * rr, r, .08, C.FUR);
    }
    ell(kit, 0, -.35, -.64, .42, .3, .12, C.SOCKET, 1);
    for (const x of [-.2, .2]) tooth(kit, [x, -.08, -.7], [x, -.3, -.76], .05, C.BONE);
    eyes(kit, .32, .25, -.72, .12, C.AMBER);
  });
  rig('shrieker', { hip: 2.2, hitbox: [4.4, 5, 4.4], gait: 'roots', core: 'CreatureShrieker', stride: 1.2, breath: .09, pulse: true,
    segs: [0, 1, 2].map(i => ({ shape: 'RootLeg', at: [Math.cos(i * 2 * PI / 3 + PI / 2) * .65, -1.75, Math.sin(i * 2 * PI / 3 + PI / 2) * .65], rot: [0, -(i * 2 * PI / 3 + PI / 2), 0], role: i % 2 ? 'legA' : 'legB', k: [1.0, .5, 1.0] })),
    glow: glowEyes(.32, .25, -.72, .12, 'E9F5B0').concat([0, 1, 2, 3, 4].map(i => ({ kind: 'mote', at: [Math.cos(i * 2 * PI / 5) * 1.55, 2.2, Math.sin(i * 2 * PI / 5) * 1.55], r: .24, color: 'E9F5B0' }))),
    anchors: { crown: [0, 2.9, 0], chest: [0, 0, -.8], ring: 2.6 } });

  // Mirrorscale Basilisk (hip 1.4): a long lizard plated with mirror scales.
  creature('CreatureBasilisk', { smooth: ORG, tint: '6F8F7A', kind: 'creature' }, kit => {
    along(kit, [0, 0, .2], [[.3, -2.4], [.55, -2.3], [.75, -2.1], [.88, -1.7], [.93, -1.2], [.95, -.5], [.94, .2], [.9, .9], [.78, 1.5], [.62, 2.0], [.45, 2.3]], { n: 20, color: dorsal(TD, T, TL) });
    along(kit, [0, .3, -2.45], [[.6, 0], [.66, .2], [.68, .4], [.62, .7], [.5, .98], [.32, 1.3], [.15, 1.48], [0, 1.55]], { n: 18, sz: .78, color: dorsal(TD, T, TL) }, .05);
    eyes(kit, .42, .58, -3.55, .12, C.GOLD);
    for (let i = 0; i < 4; i++) { const z = -1.6 + i * .95; stud(kit, 0, .86 - Math.abs(z) * .04, z, .3, .06, C.GLASS, [-.15, 0, 0]) }
    for (let i = 0; i < 2; i++) blade(kit, { pos: [0, .98 - i * .12, -3.0 + i * .5], rot: [-.6, 0, 0], len: .5 - i * .08, w: .42, th: .035, cols: [TL, C.GLASS] });
  });
  rig('basilisk', { hip: 1.4, hitbox: [3, 2.8, 8.4], gait: 'quad', core: 'CreatureBasilisk', stride: 1.8, breath: .04, sprawl: true,
    segs: [
      { shape: 'ClawLeg', at: [-.8, -.35, -1.4], rot: [0, 0, -.35], role: 'legA', k: 1.15 }, { shape: 'ClawLeg', at: [.8, -.35, -1.4], rot: [0, 0, .35], role: 'legB', k: 1.15 },
      { shape: 'ClawLeg', at: [-.8, -.35, 1.3], rot: [0, 0, -.35], role: 'legB', k: 1.15 }, { shape: 'ClawLeg', at: [.8, -.35, 1.3], rot: [0, 0, .35], role: 'legA', k: 1.15 },
      { shape: 'ScaleTail', at: [0, .05, 2.45], role: 'tail', k: [2.0, 2.0, 1.9] }],
    glow: glowEyes(.42, .58, -3.55, .12, 'E9FBFF'), anchors: { crown: [0, .95, -2.6], shoulder: [.8, .7, -1.5], chest: [0, 0, -2.4], ring: 3.6 } });

  // Thundercrag Gargant (hip 4): a crag giant (sub-3 torso mass) with glowing
  // inset cracks under a soft thunderhead.
  creature('CreatureGargant', { smooth: ORG, tint: '6F7B8C', kind: 'creature' }, kit => {
    ell(kit, 0, 1.0, 0, 2.35, 2.05, 1.55, [TL, T, TD], 2, { seed: 51, amount: .02 });
    ell(kit, 0, -1.25, 0, 1.55, .8, 1.15, [T, TD, TD], 2, { seed: 52, amount: .02 });
    ell(kit, 0, 3.55, -.35, 1.0, .85, .95, [TL, T, TD], 2, { seed: 53, amount: .06 });
    // Glowing cracks: tubes pressed into the torso.
    for (const [x0, y0, x1, y1] of [[-.9, 2.0, -.3, .4], [.6, 2.2, 1.1, .8]]) {
      const pts = [];
      for (let s = 0; s <= 4; s++) { const t = s / 4, x = x0 + (x1 - x0) * t + Math.sin(t * 9) * .08, y = y0 + (y1 - y0) * t; const zz = -Math.sqrt(Math.max(.01, 1 - (x / 2.35) ** 2 - ((y - 1) / 2.05) ** 2)) * 1.55 * .985; pts.push([x, y, zz]) }
      kit.tube(pts, .055, { n: 16, color: C.RUNE, capStart: false, capEnd: false, turn: FINE });
    }
    ell(kit, -.75, 5.05, .45, .72, .5, .62, C.STONE_LIGHT, 2, { seed: 60, amount: .03 });
    ell(kit, 0, 5.3, .3, 1.0, .65, .9, C.GLINT, 2, { seed: 70, amount: .05 });
    for (const s of [-1, 1]) horn(kit, [[s * 1.7, 2.3, .5], [s * 1.95, 2.5, .68], [s * 2.15, 2.7, .82]], .22, C.STONE_DARK);
  });
  rig('gargant', { hip: 4, hitbox: [6.4, 9, 4], gait: 'biped', core: 'CreatureGargant', stride: 2.8, breath: .06, rear: .4, wind: .6,
    segs: [
      { shape: 'StoneLeg', at: [-1.05, -1.75, 0], role: 'legA', k: [2.2, 2.3, 2.2] }, { shape: 'StoneLeg', at: [1.05, -1.75, 0], role: 'legB', k: [2.2, 2.3, 2.2] },
      { shape: 'StoneArm', at: [-2.65, 2.2, .1], role: 'armB', mirror: 'yaw', k: [2.8, 4.1, 2.8] }, { shape: 'StoneArm', at: [2.65, 2.2, .1], role: 'armA', k: [2.8, 4.1, 2.8] }],
    glow: [{ kind: 'eye', at: [0, 3.55, -1.3], r: .18, color: 'BFE4FF', bar: [1.0, .14] }, { kind: 'core', at: [0, 5.2, .3], r: .55, color: 'BFE4FF', flicker: true }],
    anchors: { crown: [0, 4.35, -.35], shoulder: [2.6, 2.7, 0], chest: [0, 1.2, -1.55], ring: 3.8 } });

  // Umbral Dreadmaw (hip 2.2): a shadow beast with tattered shade fins.
  creature('CreatureDreadmaw', { smooth: ORG, tint: '2B2238', kind: 'creature' }, kit => {
    along(kit, [0, .2, .4], [[.35, -2.4], [.65, -2.3], [.9, -2.1], [1.08, -1.75], [1.2, -1.2], [1.28, -.6], [1.3, -.1], [1.38, .4], [1.4, .9], [1.35, 1.3], [1.25, 1.75], [1.08, 2.1], [.8, 2.38], [.4, 2.5], [0, 2.52]], { n: 20, sx: .88, turn: 23 * DEG, color: dorsal(C.VOID, T, TD) });
    along(kit, [0, .95, -2.7], [[.78, 0], [.86, .2], [.88, .45], [.82, .7], [.72, .95], [.58, 1.15], [.42, 1.35], [.2, 1.45], [0, 1.48]], { n: 18, sz: .82, color: dorsal(C.VOID, T, TD) }, .1);
    along(kit, [0, .3, -2.85], [[.7, 0], [.71, .28], [.66, .55], [.52, .8], [.3, 1.02], [0, 1.15]], { n: 20, sz: .42, color: TD }, -.3);
    for (let i = 0; i < 5; i++) { const a = -1.0 + i * .5; tooth(kit, [Math.sin(a) * .6, .6, -3.7 - Math.cos(a) * .2], [Math.sin(a) * .58, .32 - (i % 2) * .1, -3.71 - Math.cos(a) * .2], .05, C.BONE) }
    eyes(kit, .48, 1.3, -3.75, .13, C.LAVENDER);
    for (let i = 0; i < 2; i++) blade(kit, { pos: [0, 1.45 - i * .12, -1.6 + i * 1.5], rot: [-.65, 0, 0], len: 1.15 - i * .2, w: .75, th: .03, tip: .15, belly: .3, sweep: .2, cols: [C.VOID, T, TL] });
    for (const s of [-1, 1]) horn(kit, [[s * .45, 1.6, -2.5], [s * .72, 1.85, -2.32], [s * .95, 2.05, -2.0], [s * 1.0, 2.1, -1.7]], .13, C.BONE);
  });
  rig('dreadmaw', { hip: 2.2, hitbox: [3.6, 4.2, 7.8], gait: 'quad', core: 'CreatureDreadmaw', stride: 2.6, breath: .07,
    segs: [
      { shape: 'ClawLeg', at: [-.9, -.35, -1.5], role: 'legA', k: [1.8, 1.9, 1.8] }, { shape: 'ClawLeg', at: [.9, -.35, -1.5], role: 'legB', k: [1.8, 1.9, 1.8] },
      { shape: 'ClawLeg', at: [-.85, -.35, 1.6], role: 'legB', k: [1.7, 1.9, 1.7] }, { shape: 'ClawLeg', at: [.85, -.35, 1.6], role: 'legA', k: [1.7, 1.9, 1.7] },
      { shape: 'ScaleTail', at: [0, .7, 2.6], rot: [-.35, 0, 0], role: 'tail', k: 2.4 }],
    glow: glowEyes(.48, 1.3, -3.75, .13, 'C77DFF').concat([{ kind: 'core', at: [0, .5, -3.1], r: .32, color: 'C77DFF' }]),
    anchors: { crown: [0, 1.85, -2.5], shoulder: [1.1, 1.1, -1.5], chest: [0, .3, -2.5], ring: 3.6 } });

  // Fallback slime (any unknown body): a glossy blob with a face.
  creature('CreatureBlob', { smooth: ORG, tint: '88C0A8', kind: 'creature' }, kit => {
    ell(kit, 0, -.45, 0, 1.5, 1.35, 1.5, [T, T, TD], 3, { squash: .75 });
    ell(kit, .55, .3, -.75, .32, .2, .2, C.GLINT, 1, { lo: true });
    eyes(kit, .45, -.1, -1.4, .17, C.GLINT);
    stud(kit, 0, -.62, -1.46, .22, .06, C.SOCKET, [-PI / 2, 0, 0]);
  });
  rig('blob', { hip: 1.5, hitbox: [3, 3, 3], gait: 'hop', core: 'CreatureBlob', stride: 1.2, breath: .1,
    segs: [], glow: glowEyes(.45, -.1, -1.4, .17, 'FFE680'), anchors: { crown: [0, .9, 0], chest: [0, -.4, -1.4], ring: 1.8 } });

  // Pet companions -----------------------------------------------------------
  creature('PetFlyer', { smooth: ORG, tint: 'F2C14E', kind: 'pet' }, kit => {
    ell(kit, 0, 0, 0, .5, .46, .62, [TD, T, C.FUR], 2);
    ell(kit, 0, .5, -.45, .38, .36, .38, [TD, T, C.FUR], 1);
    kit.group({ pos: [0, .44, -.8], rot: [-PI / 2 + .3, 0, 0] }, () => kit.lathe([[.1, -.03], [.09, .06], [.06, .13], [0, .2]], { n: 16, turn: FINE, color: C.GOLD }));
    eyes(kit, .17, .58, -.74, .07, C.GLINT);
    for (const i of [-1, 1]) blade(kit, { pos: [i * .1, .05, .55], rot: [PI / 2 - .3, i * .3, 0], len: .45, w: .14, th: .025, cols: [T, TL] });
    blade(kit, { pos: [0, .82, -.42], rot: [-.4, 0, 0], len: .25, w: .12, th: .025, cols: [TL] });
  });
  creature('PetQuad', { smooth: ORG, tint: 'C98D4F', kind: 'pet' }, kit => {
    along(kit, [0, 0, 0], [[0, -.8], [.2, -.77], [.32, -.68], [.4, -.48], [.42, -.2], [.42, .15], [.39, .45], [.32, .65], [.18, .78], [0, .82]], { n: 18, sz: .95, color: dorsal(TD, T, C.FUR) });
    ell(kit, 0, .42, -.82, .36, .32, .34, [TD, T, C.FUR], 1);
    along(kit, [0, .32, -1.0], [[.18, -.05], [.18, .1], [.14, .2], [.07, .27], [0, .29]], { n: 18, turn: 20 * DEG, color: bands(C.FUR, C.FUR, C.FUR, C.SOCKET) }, -.1);
    eyes(kit, .15, .5, -1.08, .06, C.GLINT);
    for (const s of [-1, 1]) kit.group({ pos: [s * .2, .7, -.8], rot: [0, 0, s * -.25] }, () => kit.lathe([[.1, -.02], [.095, .08], [.075, .17], [.04, .25], [0, .3]], { n: 16, sz: .5, turn: FINE, color: bands(TD, T, T, TL) }));
  });
  creature('PetShell', { smooth: ORG, tint: '6BAF5A', kind: 'pet' }, kit => {
    kit.lathe([[0, -.25], [.5, -.24], [.68, -.2], [.72, -.12], [.77, -.04], [.78, .05], [.74, .18], [.66, .3], [.54, .41], [.4, .5], [.22, .56], [0, .58]], { n: 24, sz: .95, turn: 20 * DEG, color: bands(C.FUR, C.FUR, C.FUR, C.GOLD, C.GOLD, TD, T, TD, T, TD, TL) });
    for (let i = 0; i < 1; i++) { const a = PI / 2; stud(kit, Math.cos(a) * .36, .5, Math.sin(a) * .34, .14, .035, TL, [Math.sin(a) * .5, 0, -Math.cos(a) * .5]) }
    ell(kit, 0, .02, -.88, .26, .24, .3, [T, T, C.FUR], 1);
    eyes(kit, .13, .1, -1.1, .055, C.GLINT);
  });
  creature('PetHopper', { smooth: ORG, tint: '8EF0F8', kind: 'pet' }, kit => {
    ell(kit, 0, 0, 0, .56, .5, .56, [T, T, C.FUR], 2, { squash: .85 });
    for (const s of [-1, 1]) stud(kit, s * .35, -.4, -.05, .22, .1, TD, [PI, 0, 0], 7);
    eyes(kit, .24, .38, -.4, .1, C.GLINT);
    for (const s of [-1, 1]) kit.group({ pos: [s * .2, .45, .05], rot: [-.35, 0, s * -.2] }, () => kit.lathe([[.09, -.02], [.1, .12], [.1, .25], [.08, .36], [.05, .45], [0, .5]], { n: 18, sz: .5, turn: 16 * DEG, color: bands(T, T, T, TL, TL) }));
  });
  creature('PetFloat', { smooth: ORG, tint: '9583B9', kind: 'pet' }, kit => {
    kit.lathe([[0, -.55], [.22, -.5], [.38, -.38], [.5, -.18], [.52, .02], [.46, .25], [.34, .42], [.22, .55], [.12, .68], [.05, .78], [0, .82]], { n: 18, turn: 15 * DEG, color: bands(TD, TD, T, T, T, T, TL, TL, TL, TL), wobble: l => [0, l >= 6 ? (l - 5) * .05 : 0] });
    torus(kit, { rot: [.3, 0, 0], R: .7, r: .045, n: 22, m: 16, color: C.GOLD });
    eyes(kit, .14, .05, -.44, .06, C.GLINT);
  });
  const petRig = (core, gait, segs, glow, anchors, yaw = PI) => ({ hip: gait === 'float' ? 1.2 : .5, hitbox: [1.2, 1.2, 1.6], gait, core, stride: .9, breath: .06, yaw, segs, glow, anchors });
  rig('pet_flyer', petRig('PetFlyer', 'fly', [{ shape: 'FeatherWing', at: [.4, .15, -.05], role: 'wing', k: .75 }, { shape: 'FeatherWing', at: [-.4, .15, -.05], role: 'wing', mirror: 'roll', k: .75 }],
    glowEyes(.17, .58, -.74, .07, '10141A'), { crown: [0, .9, -.45] }));
  rig('pet_quad', petRig('PetQuad', 'quad', [
    { shape: 'PawLeg', at: [-.24, -.2, -.45], role: 'legA', k: .42 }, { shape: 'PawLeg', at: [.24, -.2, -.45], role: 'legB', k: .42 },
    { shape: 'PawLeg', at: [-.24, -.2, .45], role: 'legB', k: .42 }, { shape: 'PawLeg', at: [.24, -.2, .45], role: 'legA', k: .42 },
    { shape: 'FurTail', at: [0, .2, .75], role: 'tail', k: .7 }], glowEyes(.15, .5, -1.08, .06, '10141A'), { crown: [0, .78, -.8] }));
  rig('pet_shell', petRig('PetShell', 'quad', [
    { shape: 'ClawLeg', at: [-.5, -.05, -.4], rot: [0, 0, -.4], role: 'legA', k: .36 }, { shape: 'ClawLeg', at: [.5, -.05, -.4], rot: [0, 0, .4], role: 'legB', k: .36 },
    { shape: 'ClawLeg', at: [-.5, -.05, .4], rot: [0, 0, -.4], role: 'legB', k: .36 }, { shape: 'ClawLeg', at: [.5, -.05, .4], rot: [0, 0, .4], role: 'legA', k: .36 }],
    glowEyes(.13, .1, -1.1, .055, '10141A'), { crown: [0, .62, 0] }));
  rig('pet_hopper', petRig('PetHopper', 'hop', [], glowEyes(.24, .38, -.4, .1, '10141A'), { crown: [0, .75, 0] }));
  rig('pet_float', petRig('PetFloat', 'float', [0, 1, 2].map(i => ({ shape: 'WispShard', at: [Math.cos(i * 2.1) * .85, .1, Math.sin(i * 2.1) * .85], role: 'orbit', k: .35, phase: i * 2.1 })),
    [{ kind: 'core', at: [0, 0, 0], r: .22, color: 'FFFFFF' }], { crown: [0, .85, 0] }));

  return { rigs };
};
