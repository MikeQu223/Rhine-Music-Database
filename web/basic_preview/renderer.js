/**
 * BASIC-89 lane C: real three.js preview of one bundled Siren GLB.
 *
 * Qt truth ported here:
 *   Qt/src/NativeSceneCamera.cpp:13-107  camera pose, fov, fog distances
 *   Qt/src/NativeSceneFrame.cpp:110-119  background / fog colour blend, detail
 *   Qt/src/SceneMath.cpp:64-95           perspective and lookAt
 *   Qt/src/SceneAppearance.cpp:10-68     hidden parts, skip list, material overrides
 *   Qt/src/SceneAppearance.cpp:225-258   floor material and transform
 *   Qt/src/RhiScene.cpp:1422-1433        per-name dark colour table
 *   Qt/shaders/enhancement/opticalSurface.frag:51  KEY_LIGHT direction
 *   Qt/src/NativeScene.cpp:76-78         default actor cell position
 *
 * Qt music scene, ported in this file so far:
 *   Qt/src/DiscGeometry.cpp:11-79        procedural annuli, exact triangle order,
 *                                        square-crop UV over PrintRadius
 *   Qt/src/RhiScene.cpp:822-825, 832      disc print/body/hub buffer arguments,
 *                                        musicLabelPlane quad (label atom)
 *   Qt/src/RhiScene.cpp:1472-1571        musicDraws: selected shell arm, disc parts
 *   Qt/src/RhiScene.cpp:1434-1470        surface types 6 (print) and 8 (body, hub)
 *   Qt/src/RhiScene.cpp:1958-2066        cover production and cover reuse
 *   Qt/src/RhiScene.cpp:904-913          placeholder cover recipe
 *   Qt/shaders/enhancement/opticalSurface.frag type 6  cover UV SETUP only
 *                                        (sample centre 0.5, flipY); the spin
 *                                        is the clock's, which is not ported
 *
 * Qt music scene NOT ported yet (each is its own later atom, not claimed here):
 *   - the label plane (RhiScene.cpp:832 musicLabelPlane, surface type 1,
 *     Glyphs.cpp:860-888 painter) does not exist in this file yet, so no title,
 *     artist or kind/id text is drawn anywhere;
 *   - the disc clock (Engine.cpp:1230-1249: identity reset :1231-1234, the
 *     seven-field gate :1236-1239, the 2*pi/20 advance with dt <= 0.05 on
 *     :1240-1245) is not implemented yet: the disc is static, and nothing here
 *     advances or resets an angle.
 *
 * Explicit gaps (nothing is invented to hide them):
 *   - Qt shadow map is not ported; no castShadow is enabled.
 *   - Qt frame.draws JSON is not part of the asset bundle, so materials come
 *     from the GLB itself plus the three PART_OVERRIDES proven by
 *     SceneAppearance.cpp. Missing parts are reported, never faked.
 *   - Ambient 0.55 has no direct Qt value (same approximation as T15 GAP-1).
 *   - GAP-3: Qt KEY_LIGHT (opticalSurface.frag:51-61) is a custom Lambert +
 *     specular term applied only to hero surfaces (v_mode > 0.5). Three uses
 *     one DirectionalLight with the exact KEY_LIGHT direction, applied
 *     globally; the custom NDotL/spec curve is not reproduced.
 *   - GAP-4: Qt opticalLight is a scalar multiplying the baked light atlas and
 *     emission (RhiScene.cpp:1402,1412-1419; opticalSurface.frag:44,196). The
 *     asset bundle has no light atlas, so this port does not invent a
 *     positional light or per-pixel emission.
 *   - GAP-5: Music_Case_Marks (mesh -5) samples the case decoration atlas, which
 *     is not in the asset bundle; Qt's own fallback there is an untextured white
 *     bind, i.e. an opaque slab over the case front (RhiScene.cpp:2695-2822).
 *     The part is omitted, not faked.
 *   - GAP-6: the case lettering atlases for mesh -6/-7 are equally absent, so no
 *     case lettering plane is drawn. The music label plane (mesh -1, type 1)
 *     that carries the painted title/artist text is not part of this file yet
 *     (see the "NOT ported yet" list above); until it lands, no text is drawn at
 *     all rather than a substitute being invented.
 *   - GAP-7: GLB models contain zero embedded images and no Music_Disc_* nodes,
 *     so the disc below is generated geometry. Qt's cover LRU (32 entries,
 *     RhiScene.cpp:1958-2066) is reduced to the single current texture.
 */
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';

const DEG = Math.PI / 180;
const NEAR_PLANE = 5;                 // Qt/src/NativeSceneCamera.cpp:98
const FAR_PLANE = 300;                // Qt/src/NativeSceneCamera.cpp:98
const DEFAULT_SHOT = 29.1;            // Qt/src/NativeSceneCamera.cpp:14
const SHOT_ORBIT_START = 22.6;        // Qt/src/NativeSceneCamera.cpp:15
const SHOT_SETTLE_START = 24.25;      // Qt/src/NativeSceneCamera.cpp:16
const DIRECTION_DETAIL = { x: -0.277, y: 0.238, z: 0.931 };  // Qt/src/NativeSceneCamera.cpp:34
const BACKGROUND_DAY = 0xeae5e1;      // Qt/src/NativeSceneFrame.cpp:110-111
const BACKGROUND_NIGHT = 0x11181b;    // Qt/src/NativeSceneFrame.cpp:110-111
const FOG_DAY = 0xeae5e1;             // Qt/src/NativeSceneFrame.cpp:112-113
const FOG_NIGHT = 0x263136;           // Qt/src/NativeSceneFrame.cpp:112-113
const FLOOR_DAY = 0xd8c9b9;           // Qt/src/SceneAppearance.cpp:225-258
const FLOOR_NIGHT = 0x192125;         // Qt/src/SceneAppearance.cpp:225-258
const FLOOR_ROUGHNESS = 0.95;         // Qt/src/SceneAppearance.cpp:225-258
const FLOOR_Y = -4.63;                // Qt/src/NativeSceneFrame.cpp:62
const ACTOR_POSITION = { x: 0, y: -4.6, z: -2.17 };  // Qt/src/NativeScene.cpp:76-78 + NativeScene.h:83-96
const SELECTION_COLOR = 0xe3b15c;
// SceneAppearance::hidden (Qt/src/SceneAppearance.cpp:8-11) is the card cull, and
// in this port it is also the cull for the hero assembly: the desktop export
// prunes five of these families plus Carbon_Ink out of the source model
// (scripts/export-assets.py:84-95), so Qt never draws them; Champagne_Index and
// Printed_Label survive the export and are dropped by the draw list (:60-66).
// The shipped GLB still carries all seven, which is why applying the card set
// here lands on Qt's ten visible assembly draws (22 nodes - 12 culled = 10,
// RhiScene.cpp:1472).
const HIDDEN_PARTS = ['Internal_Ceramic', 'Optical_Edges', 'Subsurface_Optics', 'Optical_Film_Edge', 'Amber_Optical_Inlay', 'Champagne_Index', 'Printed_Label'];  // Qt/src/SceneAppearance.cpp:10-11
const ALWAYS_SKIP_PARTS = ['Carbon_Ink'];  // Qt/src/SceneAppearance.cpp:66-68

// RhiScene::musicDraws() (RhiScene.cpp:1472-1571) subtracts only four names
// because its input is already the pruned export: Champagne_Index and
// Printed_Label are the two families the export keeps but the draw list drops,
// while Optical_Edges / Subsurface_Optics / Optical_Film_Edge are gone before
// Qt sees the mesh. The "must keep the optical wrap" comment at
// RhiScene.cpp:1475-1476 predates that pruning. Optical_Film is kept on both
// sides and is the one film family that must survive the cull.
const ASSEMBLY_SHELL_PARTS = ['Frosted_Polymer', 'Ivory_Edges', 'Optical_Diffuser'];  // RhiScene.cpp:1486-1487
const FASTENER_DAY_COLOR = { r: 0.065, g: 0.075, b: 0.08 };      // RhiScene.cpp:1488-1491
const OPTICAL_FILM_OPACITY = 0.35;                               // RhiScene.cpp:1492-1499

const PART_OVERRIDES = {  // Qt/src/SceneAppearance.cpp:86-103
  Frosted_Polymer: { color: 0xfffdfa, transmission: 0.9, thickness: 0.12, roughness: 0.21, ior: 1.46, attenuation: 0xeee6df, attenuationDistance: 2 },
  Ivory_Edges: { color: 0xf0e7df, roughness: 0.31, transmission: 0.65, thickness: 0.04 },
  Optical_Diffuser: { color: 0xe2dad4, transmission: 0, roughness: 0.7 }
};

// Qt RhiScene::dark(name) (RhiScene.cpp:1422-1433) is applied by the surface
// shader as mix(dayColor, darkColor, v_theme). The values below are the exact
// sRGB hex constants from that table; the default and "Orange" fallbacks are
// kept as well. Every cloned/overridden material gets its own day/dark pair.
const DARK_COLORS = {
  Frosted_Polymer: 0x626b70,
  Ivory_Edges: 0x687277,
  Optical_Diffuser: 0x192226,
  Titanium_Fasteners: 0xb1b9bb,
  Index_Inlay: 0xc6a36b,
  Printed_Label: 0x303a3e,
  Subsurface_Optics: 0x939e9f,
  Optical_Edges: 0xbbc3bc,
  Carbon_Ink: 0xb6bdb8
};
const DARK_DEFAULT = 0x969f9f;
const DARK_ORANGE = 0xbb8850;

const ASSET_URLS = {
  'Assets/models/archive-assembly.glb': '/Assets/models/archive-assembly.glb',
  'Assets/models/archive-cassette.glb': '/Assets/models/archive-cassette.glb'
};
const DEFAULT_MODEL = 'Assets/models/archive-assembly.glb';

function clamp01(value) {
  return value < 0 ? 0 : (value > 1 ? 1 : value);
}

function lerp(a, b, t) {
  return a + (b - a) * t;
}

function lerp3(a, b, t) {
  return { x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t), z: lerp(a.z, b.z, t) };
}

function cross3(a, b) {
  return { x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x };
}

function normalize3(v) {
  const length = Math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
  return length > 0 ? { x: v.x / length, y: v.y / length, z: v.z / length } : { x: 0, y: 0, z: 1 };
}

// Qt's KEY_LIGHT is the direction from the surface towards the light
// (opticalSurface.frag:51). Three's DirectionalLight direction is
// light.position - target, so place the light at normalise(0, 0.55, 0.84).
const KEY_LIGHT_DIRECTION = normalize3({ x: 0.0, y: 0.55, z: 0.84 });

function smooth(value) {
  const v = clamp01(value);
  return v * v * v * (10 + v * (-15 + 6 * v));
}

function rotateY(v, angle) {
  const c = Math.cos(angle);
  const s = Math.sin(angle);
  return { x: v.x * c + v.z * s, y: v.y, z: -v.x * s + v.z * c };
}

function srgbToLinear1(channel) {
  return channel < 0.04045 ? channel * 0.0773993808 : Math.pow(channel * 0.9478672986 + 0.0521327014, 2.4);
}

function hexToLinear(hex) {
  return {
    r: srgbToLinear1(((hex >> 16) & 255) / 255),
    g: srgbToLinear1(((hex >> 8) & 255) / 255),
    b: srgbToLinear1((hex & 255) / 255)
  };
}

function blendLinear(light, dark, t) {
  return { r: lerp(light.r, dark.r, t), g: lerp(light.g, dark.g, t), b: lerp(light.b, dark.b, t) };
}

function darkHexFor(part) {
  if (part && Object.prototype.hasOwnProperty.call(DARK_COLORS, part)) {
    return DARK_COLORS[part];
  }
  if (part && part.indexOf('Orange') >= 0) return DARK_ORANGE;
  return DARK_DEFAULT;
}

// ---------------------------------------------------------------------------
// Qt music identity: the HUD's selection and the player's real track
// ---------------------------------------------------------------------------
// Qt draws the disc from the item the HUD selected, and spins it from the
// PLAYER identity. The two are deliberately different values:
//   RhiScene.cpp:2637  selectedKey = musicItem["key"]
//   RhiScene.cpp:1502  selectedShell = name == "Frosted_Polymer" && musicSelected
//   RhiScene.cpp:1543  discAngle = musicSelected ? frame.discAngle : 0
//   Engine.cpp:1230    identity = PlaybackQueue::identity(player.current)
// so a selected-but-idle song keeps a static disc, and a playing song that is not
// the selected item does not paint that item's cover.
//
// The producer (lib/basic/scene_preview.dart BasicSceneMusicState, forwarded by
// BasicSceneView.kt v3 setScene) therefore sends both keys plus the exact Qt
// clock gates. Nothing here derives one from the other, and an empty player
// identity never falls back to the selected item.
const MUSIC_TEXT_MAX = 200;
const MUSIC_KIND_MAX = 24;
const MUSIC_ID_MAX = 64;
const MUSIC_COVER_KEY_MAX = 200;
// Bounds the data URL this page receives, not raw image bytes: BasicSceneView.kt
// base64-encodes the blob (Dart/both native sides cap the RAW bytes at 1 MiB),
// and base64 is ~4/3 larger, so 2 MiB here can never reject an accepted cover.
const MUSIC_COVER_MAX = 2 * 1024 * 1024;
const MUSIC_KEY_PATTERN = /^[A-Za-z0-9_.-]{1,64}:\S{1,160}$/;
const MUSIC_COVER_PATTERN = /^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/=]+$/;

function musicText(value, max) {
  return typeof value === 'string' ? value.trim().slice(0, max) : '';
}

/** provider:id (PlaybackQueue.cpp:36-38), or '' when the value cannot be one. */
function musicIdentity(value) {
  const text = musicText(value, MUSIC_TEXT_MAX);
  return MUSIC_KEY_PATTERN.test(text) ? text : '';
}

/**
 * Only a bounded data: raster may become a cover.
 *
 * The page's CSP allows data: images and nothing remote for them
 * (web/basic_preview/index.html), so a URL from anywhere else is dropped and
 * Qt's placeholder recipe is painted instead of a broken texture.
 */
function musicCover(value) {
  if (typeof value !== 'string' || value.length > MUSIC_COVER_MAX) return '';
  return MUSIC_COVER_PATTERN.test(value) ? value : '';
}

function normalizeMusic(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const key = musicIdentity(raw.key);
  return {
    key: key,
    title: musicText(raw.title, MUSIC_TEXT_MAX),
    artist: musicText(raw.artist, MUSIC_TEXT_MAX),
    album: musicText(raw.album, MUSIC_TEXT_MAX),
    kind: musicText(raw.kind, MUSIC_KIND_MAX),
    id: musicText(raw.id, MUSIC_ID_MAX),
    coverKey: musicText(raw.coverKey, MUSIC_COVER_KEY_MAX),
    cover: musicCover(raw.coverUrl),
    // musicSelected is a conjunction, never a default: Qt can only select a
    // shell for an item that exists.
    selected: raw.selected === true && key !== '',
    playing: raw.playing === true,
    playingKey: musicIdentity(raw.playingKey),
    loading: raw.loading === true,
    failed: raw.failed === true,
    reducedMotion: raw.reducedMotion === true,
    modal: raw.modal === true,
    discRotation: raw.discRotation === true,
    viewer: raw.viewer === true
  };
}

/**
 * Cheap content digest, so two covers of equal length still differ.
 *
 * The signature decides whether a push is a no-op; comparing cover length alone
 * would let a same-size replacement of a different album keep the old texture.
 */
function musicDigest(text) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash.toString(16);
}

/** Identity of one payload; equal signatures must not touch any resource. */
function musicSignature(music) {
  if (!music) return '';
  return [music.key, music.title, music.artist, music.album, music.kind, music.id,
    music.coverKey, musicDigest(music.cover), music.selected, music.playing, music.playingKey,
    music.loading, music.failed, music.reducedMotion, music.modal, music.discRotation,
    music.viewer].join('\u001f');
}

// Qt derives detailMode from the mode alone (RhiScene.cpp:3524): boot rides with
// detail, viewer forces it, archive does not. sceneMode is the same three-state
// value the page decoded from ?mode= / setScene.
function musicDetailMode() {
  return sceneMode === 'detail' || sceneMode === 'boot' || !!(sceneMusic && sceneMusic.viewer);
}

let sceneMusic = null;
let sceneMusicSignature = '';
let coverTexture = null;
let coverTextureKey = '';
let coverTextureDigest = '';
let coverRequest = 0;
let discRoot = null;
let discPrintMaterial = null;
const shellMaterials = [];

// ---------------------------------------------------------------------------
// Qt procedural disc (DiscGeometry.cpp), same frame as the Frosted_Polymer part
// ---------------------------------------------------------------------------
const DISC_CENTER_X = 0;          // Qt/src/DiscGeometry.h
const DISC_CENTER_Y = 1.85;
const DISC_RADIUS = 1.57;
const DISC_PRINT_RADIUS = 1.51;
const DISC_HUB_RADIUS = 0.23;
const DISC_HOLE_RADIUS = 0.085;
const DISC_SEGMENTS = 192;
// opticalSurface.frag type 6 samples the cover and multiplies it by 0.8 in
// linear space; the draw colour itself stays (1,1,1) (RhiScene.cpp:1530).
const DISC_PRINT_TINT = 0.8;

/**
 * One annulus, triangle for triangle as Qt builds it (DiscGeometry.cpp:11-58).
 *
 * Front faces first, then the optional back faces and both rims; every vertex
 * carries the same square-crop UV Qt writes, so the disc body and the print
 * sample one continuous cover. A hole is real geometry here — no transparent
 * texture is faked over a solid disc.
 */
function buildDiscAnnulus(inner, outer, frontZ, backZ, solid) {
  const positions = [];
  const normals = [];
  const uvs = [];
  const push = function (x, y, z, nx, ny, nz) {
    positions.push(x, y, z);
    normals.push(nx, ny, nz);
    uvs.push(
        0.5 + (x - DISC_CENTER_X) / (2 * DISC_PRINT_RADIUS),
        0.5 + (y - DISC_CENTER_Y) / (2 * DISC_PRINT_RADIUS));
  };
  for (let i = 0; i < DISC_SEGMENTS; i++) {
    const a = (2 * Math.PI * i) / DISC_SEGMENTS;
    const b = (2 * Math.PI * (i + 1)) / DISC_SEGMENTS;
    const ix = DISC_CENTER_X + inner * Math.cos(a);
    const iy = DISC_CENTER_Y + inner * Math.sin(a);
    const ox = DISC_CENTER_X + outer * Math.cos(a);
    const oy = DISC_CENTER_Y + outer * Math.sin(a);
    const jx = DISC_CENTER_X + outer * Math.cos(b);
    const jy = DISC_CENTER_Y + outer * Math.sin(b);
    const kx = DISC_CENTER_X + inner * Math.cos(b);
    const ky = DISC_CENTER_Y + inner * Math.sin(b);
    // Front: (inner,a) (outer,a) (outer,b) and (inner,a) (outer,b) (inner,b).
    push(ix, iy, frontZ, 0, 0, 1);
    push(ox, oy, frontZ, 0, 0, 1);
    push(jx, jy, frontZ, 0, 0, 1);
    push(ix, iy, frontZ, 0, 0, 1);
    push(jx, jy, frontZ, 0, 0, 1);
    push(kx, ky, frontZ, 0, 0, 1);
    if (!solid) continue;
    // Back, wound the other way round so the normal stays (0,0,-1).
    push(ix, iy, backZ, 0, 0, -1);
    push(jx, jy, backZ, 0, 0, -1);
    push(ox, oy, backZ, 0, 0, -1);
    push(ix, iy, backZ, 0, 0, -1);
    push(kx, ky, backZ, 0, 0, -1);
    push(jx, jy, backZ, 0, 0, -1);
    const nr = (a + b) / 2;
    const nx = Math.cos(nr);
    const ny = Math.sin(nr);
    // Outer rim: (outer,a) (outer,a,back) (outer,b,back), then the second half.
    push(ox, oy, frontZ, nx, ny, 0);
    push(ox, oy, backZ, nx, ny, 0);
    push(jx, jy, backZ, nx, ny, 0);
    push(ox, oy, frontZ, nx, ny, 0);
    push(jx, jy, backZ, nx, ny, 0);
    push(jx, jy, frontZ, nx, ny, 0);
    // Inner rim: the mixed winding is Qt's own — it faces the hole, not the eye.
    push(ix, iy, frontZ, -nx, -ny, 0);
    push(kx, ky, backZ, -nx, -ny, 0);
    push(ix, iy, backZ, -nx, -ny, 0);
    push(ix, iy, frontZ, -nx, -ny, 0);
    push(kx, ky, frontZ, -nx, -ny, 0);
    push(kx, ky, backZ, -nx, -ny, 0);
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
  geometry.setAttribute('normal', new THREE.Float32BufferAttribute(normals, 3));
  geometry.setAttribute('uv', new THREE.Float32BufferAttribute(uvs, 2));
  geometry.computeBoundingSphere();
  return geometry;
}

/** Qt's exact placeholder cover (RhiScene.cpp:904-913), painted at 512x512. */
function placeholderCoverCanvas() {
  const canvas = document.createElement('canvas');
  canvas.width = 512;
  canvas.height = 512;
  const context = canvas.getContext('2d');
  context.fillStyle = '#5e7370';
  context.fillRect(0, 0, 512, 512);
  context.strokeStyle = '#b9c4b2';
  context.lineWidth = 2;
  context.beginPath();
  context.ellipse(256, 256, 204, 204, 0, 0, Math.PI * 2);
  context.stroke();
  // Glyphs::text (Qt/src/Glyphs.cpp:530-564) treats y as the top of the run and
  // draws the baseline at y + size * 1.044. Its advance is
  // `x += g.advance * size + tracking`, so tracking is PIXELS, not em: the
  // placeholder call (RhiScene.cpp:912) passes tracking 1, i.e. +1 px between
  // glyph origins, and "RHINE LAB" at (130,340) size 34 sits on baseline 375.5.
  context.fillStyle = '#d7dccc';
  context.font = '600 34px sans-serif';
  if ('letterSpacing' in context) context.letterSpacing = '1px';
  context.fillText('RHINE LAB', 130, 340 + 34 * 1.044);
  return canvas;
}

function makeCoverTexture(source) {
  const texture = new THREE.Texture(source);
  texture.colorSpace = THREE.SRGBColorSpace;
  // DiscGeometry.cpp writes u,v as a square crop around (CenterX,CenterY), and
  // opticalSurface.frag type 6 spins that sample about (0.5,0.5) with
  // mat2(z, -w, w, z) built from cos/sin, which GLSL reads column-major, i.e.
  // R(-theta); the cover turns under a static annulus. three's
  // texture matrix rotates in the unrotated uv frame while its default flipY
  // applies the shader's 1.0 - v_uv.y at sampling time; the two commute only
  // through a sign, F R(phi) = R(theta) F with phi = -theta. The clock therefore
  // sets a NEGATIVE angle here; at rest both are the identity and the disc shows
  // the cover upright.
  texture.center.set(0.5, 0.5);
  texture.needsUpdate = true;
  return texture;
}

function applyCoverToDisc(texture) {
  if (!discPrintMaterial) return;
  discPrintMaterial.map = texture;
  discPrintMaterial.needsUpdate = true;
  needsRender = true;
}

function replaceCoverTexture(key, texture, digest) {
  if (coverTexture && coverTexture !== texture) coverTexture.dispose();
  coverTexture = texture;
  coverTextureKey = key;
  coverTextureDigest = digest;
  applyCoverToDisc(texture);
}

/**
 * Picks the cover texture for one identity and drops every earlier decode.
 *
 * Qt keeps an LRU of covers keyed by the decoded image bytes and reuses one
 * texture while the album does not change (RhiScene.cpp:1958-2066); this page
 * keeps exactly the current one, disposed on replace. The generation counter is
 * the race guard: a slow decode of A that lands after B was requested is
 * discarded rather than painted.
 */
function applyCoverTexture(music) {
  // The generation is bumped first, before any early return: a decode that is
  // still in flight belongs to an older identity and must be dropped even when
  // the new identity has no cover at all. Qt cancels the pending cover prep when
  // the revision changes (RhiScene.cpp:2008-2011) and binds covers.value(key,
  // coverFallback) for the item in hand (:2737-2767), so cover art can never
  // land on a different item.
  const generation = ++coverRequest;
  const wanted = music && music.cover ? (music.coverKey || music.key) : '';
  const digest = music && music.cover ? musicDigest(music.cover) : '';
  // Reuse needs BOTH the identity and the image content: Qt's cache key is the
  // decoded image's own cacheKey (RhiScene.cpp:1965), so the same item with
  // re-encoded art is a different texture, not the old one.
  if (coverTexture && coverTextureKey === wanted && coverTextureDigest === digest) {
    applyCoverToDisc(coverTexture);
    return;
  }
  if (!music || !music.cover) {
    replaceCoverTexture('', makeCoverTexture(placeholderCoverCanvas()), '');
    return;
  }
  const image = new Image();
  image.onload = function () {
    if (generation !== coverRequest) return;
    replaceCoverTexture(wanted, makeCoverTexture(image), digest);
  };
  image.onerror = function () {
    if (generation !== coverRequest) return;
    replaceCoverTexture('', makeCoverTexture(placeholderCoverCanvas()), '');
  };
  image.src = music.cover;
}

function makeDiscPrintMaterial() {
  const material = new THREE.MeshPhysicalMaterial({
    roughness: 0.36,
    metalness: 0,
    transmission: 0,
    thickness: 0,
    clearcoat: 0.12,
    clearcoatRoughness: 0.25,
    transparent: false,
    depthWrite: true,
    side: THREE.DoubleSide
  });
  material.color.setRGB(DISC_PRINT_TINT, DISC_PRINT_TINT, DISC_PRINT_TINT, THREE.LinearSRGBColorSpace);
  // Surface types 6 and 8 never blend the Qt dark table into their colour
  // (surface() in RhiScene.cpp:1434-1470), so the theme pass must leave them be.
  material.rhineDisc = true;
  material.name = 'basic:Music_Disc_Print';
  return material;
}

function makeDiscSilverMaterial() {
  // Qt copies the draw once (:1528), writes the print arm (:1529-1545) and then
  // mutates that same object for silver (:1547-1552), so silver keeps side 2,
  // transparent=false, depthWrite=true and the print's clearcoat; only colour,
  // metalness and roughness are overridden.
  const material = new THREE.MeshPhysicalMaterial({
    metalness: 0.82,
    roughness: 0.22,
    transmission: 0,
    thickness: 0,
    clearcoat: 0.12,
    clearcoatRoughness: 0.25,
    transparent: false,
    depthWrite: true,
    side: THREE.DoubleSide
  });
  material.color.setRGB(0.68, 0.72, 0.74, THREE.LinearSRGBColorSpace);
  material.rhineDisc = true;
  material.name = 'basic:Music_Disc_Silver';
  return material;
}

function makeDiscHubMaterial() {
  // Hub is the same object mutated again (RhiScene.cpp:1553-1560): it overrides
  // colour, metalness 0, transmission .65, thickness .02, roughness .13 and
  // depthWrite false, but still inherits side 2 (:1541), transparent=false and
  // the print's clearcoat.
  const material = new THREE.MeshPhysicalMaterial({
    metalness: 0,
    roughness: 0.13,
    transmission: 0.65,
    thickness: 0.02,
    clearcoat: 0.12,
    clearcoatRoughness: 0.25,
    transparent: false,
    depthWrite: false,
    side: THREE.DoubleSide
  });
  material.color.setRGB(0.96, 0.97, 0.96, THREE.LinearSRGBColorSpace);
  material.rhineDisc = true;
  material.name = 'basic:Music_Disc_Hub';
  return material;
}

/**
 * Adds Qt's three disc parts under the one non-instanced Frosted_Polymer part.
 *
 * Qt copies the whole draw for every disc part (RhiScene.cpp:1528 `auto part =
 * d`), transform included, so the disc shares the shell's local frame at
 * identity; nothing here invents a transform. Music_Case_Marks is deliberately
 * absent: it samples the case decoration atlas, which this asset bundle does
 * not ship, and Qt would bind solid white there (RhiScene.cpp:2695-2822) — an
 * opaque slab over the case.
 */
function attachDisc(shellMesh) {
  if (!shellMesh || discRoot) return;
  discRoot = new THREE.Group();
  discRoot.name = 'basic:Music_Disc';
  const parts = [
    new THREE.Mesh(
        buildDiscAnnulus(DISC_HUB_RADIUS, DISC_PRINT_RADIUS, 0.105, 0.105, false),
        makeDiscPrintMaterial()),
    new THREE.Mesh(
        buildDiscAnnulus(DISC_HOLE_RADIUS, DISC_RADIUS, 0.10, 0.055, true),
        makeDiscSilverMaterial()),
    new THREE.Mesh(
        buildDiscAnnulus(DISC_HOLE_RADIUS, DISC_HUB_RADIUS, 0.112, 0.055, true),
        makeDiscHubMaterial())
  ];
  for (let i = 0; i < parts.length; i++) {
    const mesh = parts[i];
    mesh.userData.rhinePart = mesh.material.name.slice('basic:'.length);
    // The selection event is a preview affordance over the loaded draws; the
    // disc is procedural, so it is not offered as a selectable part.
    mesh.raycast = function () {};
    mesh.castShadow = false;
    discRoot.add(mesh);
  }
  discPrintMaterial = parts[0].material;
  // -5 (Music_Case_Marks) is the one generated part this page cannot draw
  // honestly; it is reported as a gate instead of being faked.
  shellMesh.add(discRoot);
  // Bind whatever cover is already resolved rather than re-resolving it: the GLB
  // can land while a cover decode is still in flight, and applyCoverTexture bumps
  // the generation first, so calling it here would cancel that decode and start a
  // second one of the same image. A pending decode keeps its current generation
  // and still replaces the placeholder below when it lands.
  if (coverTexture) {
    applyCoverToDisc(coverTexture);
  } else {
    replaceCoverTexture('', makeCoverTexture(placeholderCoverCanvas()), '');
  }
}

// ---------------------------------------------------------------------------
// Draw-list rules (RhiScene.cpp:1472-1571)
// ---------------------------------------------------------------------------
// Qt keeps the shell opaque and lets the baked light atlas carry the frosted
// look: transmission is switched off, the outer wrap goes double sided, and the
// fasteners get a baked near-black base so they cannot read as white dots once
// the realtime environment light is gone. Reproducing that here is what makes
// the night pane dark instead of a grey glass box.
//
// These rules belong to the draw list, not to one template: RhiScene::update()
// runs musicDraws(frame) on every frame for whichever template is loaded
// (RhiScene.cpp:3525), so both admitted models — the assembly and the cassette —
// take them. Gating them on the assembly left the cassette with its GLB
// transmission (0.9 / 0.65) and an opaque Optical_Film.
//
// selection: Qt's selected arm (RhiScene.cpp:1500-1517) is Frosted_Polymer plus
// musicSelected, nothing looser. view.selectedShell already carries that
// conjunction, so no other shell part can pick up the transparent arm. Opacity
// is 0.20 while detailMode holds, 0.62 in archive, and 0.14 in viewer mode;
// every other shell stays opaque with depth writes on.
function applyMusicDrawRules(material, part, view) {
  if (!material || !part) return;
  if (part === 'Titanium_Fasteners') {
    material.color.setRGB(
        FASTENER_DAY_COLOR.r, FASTENER_DAY_COLOR.g, FASTENER_DAY_COLOR.b, THREE.LinearSRGBColorSpace);
  }
  if (part.indexOf('Optical_Film') === 0 || part.indexOf('Optical_Glass') === 0 ||
      part === 'Optical_Bridge_Glass') {
    // Qt re-writes these fields on every frame (RhiScene.cpp:1492-1499); three
    // only needs a program refresh when a flag it compiles actually changes, so
    // the assignment is guarded and needsUpdate stays truthful.
    if (material.transparent !== true || material.depthWrite !== false ||
        material.opacity !== OPTICAL_FILM_OPACITY) {
      material.transparent = true;
      material.depthWrite = false;
      material.opacity = OPTICAL_FILM_OPACITY;
      material.needsUpdate = true;
    }
    material.side = THREE.DoubleSide;
    return;
  }
  if (ASSEMBLY_SHELL_PARTS.indexOf(part) >= 0) {
    const selectedShell = !!(view && view.selectedShell && part === 'Frosted_Polymer');
    // Qt: side = instanced ? 0 : 2 (RhiScene.cpp:1506). Both templates here are
    // hero draws, never instanced, so the hero value is the only one reachable.
    material.side = THREE.DoubleSide;
    // The selected shell is the one draw Qt lets the cover show through; every
    // other shell stays opaque with depth writes on. transmission, transparent
    // and depthWrite all feed the compiled program, so they are compared before
    // assignment and needsUpdate is only raised for a real change.
    const transparent = selectedShell;
    const depthWrite = !selectedShell;
    const opacity = selectedShell
        ? (view.viewer ? 0.14 : (view.detailMode ? 0.20 : 0.62))
        : 1;
    if (material.transmission !== 0 || material.transparent !== transparent ||
        material.depthWrite !== depthWrite || material.opacity !== opacity) {
      material.transmission = 0;
      material.transparent = transparent;
      material.depthWrite = depthWrite;
      material.opacity = opacity;
      material.needsUpdate = true;
    }
  }
}

/** Current view flags for one draw rule pass (Qt frame fields, not guesses). */
function musicDrawView() {
  return {
    selectedShell: !!(sceneMusic && sceneMusic.selected),
    detailMode: musicDetailMode(),
    viewer: !!(sceneMusic && sceneMusic.viewer)
  };
}

/**
 * Re-applies the shell arm after a selection, mode or viewer change.
 *
 * The signature guard keeps an identical push from recompiling every shell
 * material; only a real state change re-runs the rule.
 */
let shellRuleSignature = '';
function refreshShellRules() {
  if (shellMaterials.length === 0) return;
  const view = musicDrawView();
  const signature = String(view.selectedShell) + '|' + String(view.detailMode) + '|' + String(view.viewer);
  if (signature === shellRuleSignature) return;
  shellRuleSignature = signature;
  for (let i = 0; i < shellMaterials.length; i++) {
    const material = shellMaterials[i];
    applyMusicDrawRules(material, material.rhineMusicPart, view);
  }
  needsRender = true;
}

/**
 * Applies one normalized identity to the mounted scene.
 *
 * Called from setScene and once the GLB is in place. It never reloads the page
 * or the model, and never touches yawOffset: identity is data, not a remount
 * key. An identical payload returns before any resource work, so a repeated
 * push cannot re-decode a cover or recompile a shell material.
 */
function applyMusic(next) {
  const signature = musicSignature(next);
  if (signature === sceneMusicSignature) return false;
  sceneMusicSignature = signature;
  sceneMusic = next;
  applyCoverTexture(next);
  refreshShellRules();
  needsRender = true;
  return true;
}

// Snapshot the GLB/override day colour once, then remember the Qt dark colour
// for the same part. applyMaterialTheme can therefore re-blend without ever
// accumulating previous theme values.
function prepareMaterialTheme(material, part) {
  if (!material || !material.color) return;
  // Own properties, not userData: Material.copy may share the source userData
  // object, and two clones must not overwrite each other's day/dark colours.
  if (!material.rhineDayColor) {
    material.rhineDayColor = material.color.clone();
  }
  material.rhineDarkColor = new THREE.Color().setHex(darkHexFor(part), THREE.SRGBColorSpace);
  material.color.copy(material.rhineDayColor).lerp(material.rhineDarkColor, theme);
}

function applyMaterialTheme(themeValue) {
  if (!modelRoot) return;
  modelRoot.traverse(function (child) {
    if (!child.isMesh) return;
    const materials = Array.isArray(child.material) ? child.material : [child.material];
    for (let i = 0; i < materials.length; i++) {
      const material = materials[i];
      if (!material || !material.color) continue;
      // Disc print/silver/hub colours come from surface() types 6 and 8, which
      // never consult the Qt dark table (RhiScene.cpp:1434-1470).
      if (material.rhineDisc) continue;
      if (material.rhineDayColor && material.rhineDarkColor) {
        material.color.copy(material.rhineDayColor).lerp(material.rhineDarkColor, themeValue);
      }
    }
  });
}

function computePose(width, height, detail, actorPosition) {
  const shot = DEFAULT_SHOT;
  const orbit = smooth((shot - SHOT_ORBIT_START) / 1.6);
  const settle = smooth((shot - SHOT_SETTLE_START) / 2.25);
  const yaw = (89 - 22 * orbit - 8 * settle) * DEG;
  const elevation = (3 + 40 * smooth((shot - 21.96) / 0.22) - 8 * orbit - 16 * settle) * DEG;
  const span = lerp(lerp(10.8, 10.3, orbit), 7.33, settle);
  const distance = lerp(lerp(28 + 7 * orbit, 140, settle), 72, detail);
  let aim = {
    x: -1.091,
    y: lerp(-2.55 + 0.4 * orbit, -0.045, settle),
    z: lerp(2.48, 0.481, settle)
  };
  let direction = {
    x: -Math.sin(yaw) * Math.cos(elevation),
    y: Math.sin(elevation),
    z: Math.cos(yaw) * Math.cos(elevation)
  };
  direction = normalize3(lerp3(direction, DIRECTION_DETAIL, detail));
  const right = normalize3(cross3({ x: 0, y: 1, z: 0 }, direction));
  const up = normalize3(cross3(direction, right));

  const aspect = width / height;
  const portrait = aspect < 1.05;
  const compact = !portrait && width < 1100;
  const baseSpan = lerp(span, 5.9, detail);
  const portraitDetail = Math.max(6.3 / aspect, 3.7 * height / Math.max(100, 0.54 * height - 156));
  let anchorX = 550 / 1920;
  let anchorY = 560 / 1080;
  let viewSpan = Math.max(baseSpan, baseSpan * (16 / 9) / aspect);
  if (portrait) {
    viewSpan = Math.max(baseSpan, lerp(8.4 / aspect, portraitDetail, detail));
    anchorX = 0.5;
    anchorY = 0.27 + 34 / height;
  } else if (compact) {
    anchorX = 0.27;
    anchorY = 0.49;
  }

  const pixelScale = height / viewSpan;
  if (portrait) {
    // cinematicField is 0 for the default archive field (T15 GAP-6).
    const baseAim = { x: 0, y: -4.6 + 0 + 0.4 + 1.85, z: -2.17 };
    const portraitShift = (0.36 - 0.5) * height / pixelScale;
    aim = {
      x: baseAim.x + up.x * portraitShift,
      y: baseAim.y + up.y * portraitShift,
      z: baseAim.z + up.z * portraitShift
    };
  }
  const rightOffset = (0.5 - anchorX) * width / pixelScale;
  const upOffset = (anchorY - 0.5) * height / pixelScale;
  const detailAim = {
    x: actorPosition.x + right.x * rightOffset + up.x * upOffset,
    y: actorPosition.y + 1.85 + right.y * rightOffset + up.y * upOffset,
    z: actorPosition.z + right.z * rightOffset + up.z * upOffset
  };
  aim = lerp3(aim, detailAim, detail);

  const desiredSpan = viewSpan;
  const targetFov = 2 * Math.atan(desiredSpan / (2 * distance)) / DEG;
  return {
    eye: {
      x: aim.x + direction.x * distance,
      y: aim.y + direction.y * distance,
      z: aim.z + direction.z * distance
    },
    aim: aim,
    direction: direction,
    right: right,
    up: up,
    distance: distance,
    viewSpan: viewSpan,
    targetFov: targetFov
  };
}

function normalizePartName(raw) {
  if (!raw) return '';
  let name = String(raw).trim();
  const cut = name.lastIndexOf('__');
  if (cut >= 0) name = name.slice(cut + 2);
  const dot = name.lastIndexOf('.');
  if (dot > 0) {
    const tail = name.slice(dot + 1);
    let numeric = tail.length > 0;
    for (let i = 0; i < tail.length; i++) {
      const code = tail.charCodeAt(i);
      if (code < 48 || code > 57) { numeric = false; break; }
    }
    if (numeric) name = name.slice(0, dot);
  }
  return name;
}

function round(value, digits) {
  const scale = Math.pow(10, digits);
  return Math.round(value * scale) / scale;
}

function post(type, payload) {
  const bridge = window.RhineSceneBridge;
  if (!bridge || typeof bridge.postMessage !== 'function') return;
  const message = Object.assign({ type: type }, payload || {});
  try {
    bridge.postMessage(JSON.stringify(message));
  } catch (error) {
    // The host may have detached the WebView; there is nothing to report to.
  }
}

function fail(stage, error) {
  const message = error && error.message ? error.message : String(error || 'unknown');
  post('error', { stage: stage, message: String(message).slice(0, 400) });
}

window.addEventListener('error', function (event) {
  fail('script', event.message || 'script error');
});
window.addEventListener('unhandledrejection', function (event) {
  fail('script', event.reason || 'unhandled rejection');
});

const query = new URLSearchParams(window.location.search);
function finiteNumber(value, fallback) {
  if (value === null || value === undefined || value === '') return fallback;
  const number = Number(value);
  return Number.isFinite(number) ? number : fallback;
}
const requestedModel = query.get('model');
const modelKey = Object.prototype.hasOwnProperty.call(ASSET_URLS, requestedModel) ? requestedModel : DEFAULT_MODEL;
let theme = clamp01(finiteNumber(query.get('theme'), 1));
let yawOffset = finiteNumber(query.get('yaw'), 0);
// Qt NativeScene::m_detail (Qt/src/NativeSceneCamera.cpp:22,58,82,96-97) is a
// 0..1 blend between the archive page (0) and the detail page (1); it is not a
// boolean, so both the distance and the fog keep their Qt interpolation.
// The launch phase is NOT library: this pane is mounted from launch by
// lib/basic/basic_hud.dart:407 on every BasicPhase, and that phase starts at
// BasicPhase.boot (lib/basic/basic_models.dart:348 `this.phase = BasicPhase.boot,`,
// lib/basic/siren_controller.dart:114 `BasicPhase _phase = BasicPhase.boot;`).
// Qt composes boot through the same setMode entry point as the other pages
// (Qt/src/NativeScene.cpp:165-198): :188 gives every non-detail string detail 0,
// and Qt/src/NativeSceneCamera.cpp:101 holds the archive lens offset at zero for
// m_mode == "boot" while the archive page keeps it.
//
// Boot therefore travels as an explicit third mode, never as an absent or
// malformed detail value. An absent ?mode= keeps the archive framing this page
// has always composed, and an unknown string is ignored rather than guessed.
function resolveSceneMode(value) {
  if (value === 'boot' || value === 'archive' || value === 'detail') return value;
  return null;
}
let sceneMode = resolveSceneMode(query.get('mode')) || 'archive';
// Qt derives the detail blend from the mode alone (NativeScene.cpp:188), so boot
// and archive both ride at 0 and detail at 1; ?detail= stays the legacy creation
// hint it always was, clamped and finite-guarded.
let sceneDetail = clamp01(finiteNumber(query.get('detail'), 0));
if (sceneMode === 'boot') sceneDetail = 0;

// Qt never snaps m_detail: every frame it moves a fixed fraction of the
// remaining distance, blend = 1 - exp(-seconds * 2.8) with seconds clamped to
// 0.05 (Qt/src/NativeSceneUpdate.cpp:62 and the clamp at :48), so a mode switch
// settles over roughly a second. sceneDetail is the target, sceneDetailEased is
// what the pose and the fog actually read. The loop draws only when the blend is
// still travelling or the view was invalidated - a resize, a theme change or a
// drag all set needsRender - while the frame callback stays armed so a later
// setMode or setScene still moves; Qt instead stops its render loop entirely
// once the scene is stable (Qt/src/Engine.cpp:1188-1225). Neither is an invented
// idle spin.
const DETAIL_BLEND_RATE = 2.8;
const MAX_FRAME_SECONDS = 0.05;
let sceneDetailEased = sceneDetail;
let lastFrameTime = 0;

/// Advances the eased detail by exactly one Qt frame and reports whether this
/// frame moved the view (the blend is still travelling, or it just snapped).
function stepDetailBlend(now) {
  const previous = lastFrameTime > 0 ? lastFrameTime : now;
  lastFrameTime = now;
  const seconds = Math.min(Math.max((now - previous) / 1000, 0), MAX_FRAME_SECONDS);
  if (seconds <= 0) return sceneDetailEased !== sceneDetail;
  if (sceneDetailEased === sceneDetail) return false;
  const before = sceneDetailEased;
  const blend = 1 - Math.exp(-seconds * DETAIL_BLEND_RATE);
  sceneDetailEased += (sceneDetail - sceneDetailEased) * blend;
  if (Math.abs(sceneDetail - sceneDetailEased) < 1e-3) sceneDetailEased = sceneDetail;
  // The snapping frame still moved the camera, so it has to be drawn: reporting
  // only "still settling" left the last 1e-3 of the travel unrendered forever.
  return sceneDetailEased !== sceneDetail || sceneDetailEased !== before;
}

const canvas = document.getElementById('scene-canvas');
let renderer = null;
let scene = null;
let camera = null;
let floor = null;
let modelRoot = null;
let basePose = null;
let resizeObserver = null;
let viewWidth = 1;
let viewHeight = 1;
let needsRender = true;
let readyPosted = false;
let currentEye = { x: 0, y: 0, z: 0 };
let currentAim = { x: 0, y: 0, z: 0 };

function applyThemeColors() {
  if (!scene) return;
  const background = blendLinear(hexToLinear(BACKGROUND_DAY), hexToLinear(BACKGROUND_NIGHT), theme);
  scene.background = new THREE.Color().setRGB(background.r, background.g, background.b, THREE.LinearSRGBColorSpace);
  const fogColor = blendLinear(hexToLinear(FOG_DAY), hexToLinear(FOG_NIGHT), theme);
  if (!scene.fog) {
    scene.fog = new THREE.Fog(new THREE.Color().setRGB(fogColor.r, fogColor.g, fogColor.b, THREE.LinearSRGBColorSpace), NEAR_PLANE, FAR_PLANE);
  } else {
    scene.fog.color.setRGB(fogColor.r, fogColor.g, fogColor.b, THREE.LinearSRGBColorSpace);
  }
  const floorColor = blendLinear(hexToLinear(FLOOR_DAY), hexToLinear(FLOOR_NIGHT), theme);
  if (floor && floor.material) {
    floor.material.color.setRGB(floorColor.r, floorColor.g, floorColor.b, THREE.LinearSRGBColorSpace);
  }
  applyMaterialTheme(theme);
  needsRender = true;
}

function cameraYawRadians() {
  return Math.atan2(currentEye.x - currentAim.x, currentEye.z - currentAim.z);
}

function postYaw() {
  post('yaw', { radians: round(cameraYawRadians(), 6) });
}

// Qt/src/NativeSceneCamera.cpp:100-105: the browse composition shifts the
// projection matrix by (0.16, 0.20) and fades that shift out once the detail
// blend passes 0.25. Qt zeroes the shift outright for cinema and for
// m_mode == "boot" (:101); boot reaches this page as an explicit mode, so the
// gate below is the actual camera mode rather than a comment about one. The
// offset still travels only with the EASED detail, because m_mode is discrete
// while m_detail moves (NativeSceneCamera.cpp:100).
function applyArchiveLensShift(target, mode, detail) {
  const detailProgress = smooth((detail - 0.25) / 0.55);
  const archiveOffset = mode === 'boot' ? 0 : 1 - detailProgress;
  target.projectionMatrix.elements[8] += 0.16 * archiveOffset;
  target.projectionMatrix.elements[9] += 0.20 * archiveOffset;
  target.projectionMatrixInverse.copy(target.projectionMatrix).invert();
}

function applyView() {
  if (!camera) return;
  // Qt reads the EASED m_detail here (NativeSceneCamera.cpp:22,58,82,96-97),
  // never the target, which is why a mode switch travels instead of jumping.
  const posedDetail = sceneDetailEased;
  basePose = computePose(viewWidth, viewHeight, posedDetail, ACTOR_POSITION);
  const direction = rotateY(basePose.direction, yawOffset);
  const eye = {
    x: basePose.aim.x + direction.x * basePose.distance,
    y: basePose.aim.y + direction.y * basePose.distance,
    z: basePose.aim.z + direction.z * basePose.distance
  };
  currentEye = eye;
  currentAim = basePose.aim;
  camera.position.set(eye.x, eye.y, eye.z);
  camera.up.set(0, 1, 0);
  camera.lookAt(basePose.aim.x, basePose.aim.y, basePose.aim.z);
  camera.fov = basePose.targetFov;
  camera.aspect = viewWidth / viewHeight;
  camera.near = NEAR_PLANE;
  camera.far = FAR_PLANE;
  camera.updateProjectionMatrix();
  applyArchiveLensShift(camera, sceneMode, posedDetail);

  // Qt/src/NativeSceneCamera.cpp:94-97: fog is measured from the RENDERED
  // eye/aim distance (not from the requested one) and blended by theme AND
  // detail, so a night archive view never fogs at the detail distance:
  //   fogNear = renderedDistance + lerp(5 - 4 * theme, -1, detail)
  //   fogFar  = renderedDistance + lerp(25 - 9 * theme, 12, detail)
  const renderedDistance = Math.sqrt(
    (eye.x - basePose.aim.x) * (eye.x - basePose.aim.x) +
    (eye.y - basePose.aim.y) * (eye.y - basePose.aim.y) +
    (eye.z - basePose.aim.z) * (eye.z - basePose.aim.z)
  );
  if (scene && scene.fog) {
    scene.fog.near = renderedDistance + lerp(5 - 4 * theme, -1, posedDetail);
    scene.fog.far = renderedDistance + lerp(25 - 9 * theme, 12, posedDetail);
  }
  needsRender = true;
}

function resize() {
  if (!renderer) return;
  viewWidth = Math.max(1, canvas.clientWidth);
  viewHeight = Math.max(1, canvas.clientHeight);
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.setSize(viewWidth, viewHeight, false);
  applyView();
}

function makeOverrideMaterial(source, override) {
  const material = new THREE.MeshPhysicalMaterial();
  if (source && source.isMaterial && source.copy) {
    material.copy(source);
  } else {
    material.roughness = 1;
    material.metalness = 1;
  }
  const color = hexToLinear(override.color);
  material.color = new THREE.Color().setRGB(color.r, color.g, color.b, THREE.LinearSRGBColorSpace);
  if (override.transmission !== undefined) material.transmission = override.transmission;
  if (override.thickness !== undefined) material.thickness = override.thickness;
  if (override.roughness !== undefined) material.roughness = override.roughness;
  if (override.ior !== undefined) material.ior = override.ior;
  if (override.metalness !== undefined) material.metalness = override.metalness;
  if (override.attenuation !== undefined) {
    const attenuation = hexToLinear(override.attenuation);
    material.attenuationColor = new THREE.Color().setRGB(attenuation.r, attenuation.g, attenuation.b, THREE.LinearSRGBColorSpace);
  }
  if (override.attenuationDistance !== undefined) material.attenuationDistance = override.attenuationDistance;
  material.needsUpdate = true;
  return material;
}

function cloneMaterial(material) {
  if (Array.isArray(material)) return material.map(function (entry) { return entry && entry.clone ? entry.clone() : entry; });
  return material && material.clone ? material.clone() : material;
}

let meshes = [];
let selected = null;

function clearSelectionHighlight() {
  if (!selected) return;
  for (let i = 0; i < selected.saved.length; i++) {
    const entry = selected.saved[i];
    entry.material.emissive.setHex(entry.emissive);
    entry.material.emissiveIntensity = entry.intensity;
    entry.material.needsUpdate = true;
  }
  selected = null;
}

function highlightMesh(mesh) {
  clearSelectionHighlight();
  const list = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
  const saved = [];
  for (let i = 0; i < list.length; i++) {
    const material = list[i];
    if (!material || !material.emissive || typeof material.emissive.getHex !== 'function') continue;
    saved.push({
      material: material,
      emissive: material.emissive.getHex(),
      intensity: material.emissiveIntensity
    });
    material.emissive.setHex(SELECTION_COLOR);
    material.emissiveIntensity = 0.55;
    material.needsUpdate = true;
  }
  selected = { mesh: mesh, saved: saved };
}

function trianglesOf(geometry) {
  if (!geometry) return 0;
  if (geometry.index && geometry.index.count) return geometry.index.count / 3;
  const position = geometry.getAttribute ? geometry.getAttribute('position') : null;
  return position && position.count ? position.count / 3 : 0;
}

function isVisibleInTree(mesh) {
  let node = mesh;
  while (node) {
    if (node.visible === false) return false;
    if (node === modelRoot) return true;
    node = node.parent;
  }
  return false;
}

function postReady() {
  if (readyPosted) return;
  let triangles = 0;
  let visibleMeshes = 0;
  const parts = [];
  const bounds = new THREE.Box3();
  const temp = new THREE.Box3();
  for (let i = 0; i < meshes.length; i++) {
    const mesh = meshes[i];
    if (!mesh || !isVisibleInTree(mesh)) continue;
    visibleMeshes++;
    triangles += trianglesOf(mesh.geometry);
    const part = mesh.userData.rhinePart;
    if (part && parts.indexOf(part) < 0) parts.push(part);
    mesh.updateMatrixWorld(true);
    if (mesh.geometry) {
      mesh.geometry.computeBoundingBox();
      if (mesh.geometry.boundingBox) {
        temp.copy(mesh.geometry.boundingBox).applyMatrix4(mesh.matrixWorld);
        bounds.union(temp);
      }
    }
  }
  if (bounds.isEmpty()) bounds.set(new THREE.Vector3(0, 0, 0), new THREE.Vector3(0, 0, 0));
  const size = new THREE.Vector3();
  const center = new THREE.Vector3();
  bounds.getSize(size);
  bounds.getCenter(center);
  readyPosted = true;
  post('ready', {
    model: modelKey,
    meshes: visibleMeshes,
    triangles: Math.round(triangles),
    webgl2: !!(renderer && renderer.capabilities && renderer.capabilities.isWebGL2),
    fovDeg: round(camera.fov, 3),
    yaw: round(cameraYawRadians(), 6),
    parts: parts,
    bounds: {
      min: { x: round(bounds.min.x, 4), y: round(bounds.min.y, 4), z: round(bounds.min.z, 4) },
      max: { x: round(bounds.max.x, 4), y: round(bounds.max.y, 4), z: round(bounds.max.z, 4) },
      center: { x: round(center.x, 4), y: round(center.y, 4), z: round(center.z, 4) },
      size: { x: round(size.x, 4), y: round(size.y, 4), z: round(size.z, 4) }
    }
  });
}

function onModelLoaded(gltf) {
  if (!gltf || !gltf.scene) {
    fail('glb', 'GLTFLoader returned no scene');
    return;
  }
  modelRoot = gltf.scene;
  modelRoot.position.set(ACTOR_POSITION.x, ACTOR_POSITION.y, ACTOR_POSITION.z);
  meshes = [];
  // Both models are culled by SceneAppearance::hidden. The assembly's extra
  // optical families only exist in the unpruned GLB; Qt removes them at export
  // (scripts/export-assets.py:84-95), so the same set reproduces its ten draws.
  const cullParts = HIDDEN_PARTS;
  // One collection pass decides both the shell arm and which part carries the
  // Qt disc: only a non-instanced Frosted_Polymer draw gets one
  // (RhiScene.cpp:1525), and this preview has exactly one such draw.
  let shellMesh = null;
  shellMaterials.length = 0;
  // Cleared to '' rather than the current signature, so the first
  // refreshShellRules() after a load re-applies the same rules once. That pass
  // only raises needsUpdate where a flag really differs (a GLB shell that ships
  // transmission 0.9 differs on this first pass, then not again); afterwards the
  // signature guard skips it entirely, and the load path stays free of a second
  // signature computation.
  shellRuleSignature = '';
  // A load rebuilds the part tree, so the disc attached to the previous shell
  // mesh goes with it; drop the stale handles before attachDisc targets the new
  // one. No label exists in this file yet (see the header's NOT-ported list).
  discRoot = null;
  discPrintMaterial = null;
  const drawView = musicDrawView();
  modelRoot.traverse(function (child) {
    if (!child.isMesh) return;
    const part = normalizePartName(child.name);
    child.userData.rhinePart = part;
    if (part && (cullParts.indexOf(part) >= 0 || ALWAYS_SKIP_PARTS.indexOf(part) >= 0)) {
      child.visible = false;
      return;
    }
    // meshIndex is the index in the rendered (visible) mesh list, matching the
    // `meshes` count in the ready event; hidden Qt parts never consume a slot.
    child.userData.rhineMeshIndex = meshes.length;
    const override = part ? PART_OVERRIDES[part] : null;
    if (override) {
      const source = Array.isArray(child.material) ? child.material[0] : child.material;
      child.material = makeOverrideMaterial(source, override);
    } else {
      child.material = cloneMaterial(child.material);
    }
    const materials = Array.isArray(child.material) ? child.material : [child.material];
    for (let i = 0; i < materials.length; i++) {
      if (materials[i]) {
        materials[i].name = 'basic:' + (part || 'part');
        // Rules run before the theme snapshot: Qt replaces the fastener base
        // colour first, and the day/dark pair must snapshot that new day value.
        // No model gate: musicDraws is applied to the loaded template every
        // frame (RhiScene.cpp:3525), and both admitted templates use the same
        // shell, film and fastener families.
        applyMusicDrawRules(materials[i], part, drawView);
        prepareMaterialTheme(materials[i], part);
        if (ASSEMBLY_SHELL_PARTS.indexOf(part) >= 0) {
          // Kept for the selection/viewer arm, which changes after load.
          materials[i].rhineMusicPart = part;
          shellMaterials.push(materials[i]);
        }
      }
    }
    if (part === 'Frosted_Polymer') shellMesh = child;
    meshes.push(child);
  });
  if (meshes.length === 0) {
    fail('glb', 'GLB has no visible meshes after Qt part filtering');
    return;
  }
  // Qt spawns the disc under every non-instanced, non-shadowOnly Frosted_Polymer
  // draw (RhiScene.cpp:1525); musicSelected does not gate attachment, it only
  // scales that shell's opacity (:1507-1516) and the print's discAngle (:1543).
  // The copy carries the draw's transform, so the disc inherits this part's
  // local frame and its theme-free materials.
  attachDisc(shellMesh);
  scene.add(modelRoot);
  resize();
  renderer.render(scene, camera);
  postReady();
}

const raycaster = new THREE.Raycaster();
const pointer = new THREE.Vector2();
let pointerDown = false;
let pointerId = null;
let startX = 0;
let startY = 0;
let lastX = 0;
let dragging = false;
let lastYawPost = 0;

function pick(clientX, clientY) {
  if (!modelRoot || !camera) return;
  const rect = canvas.getBoundingClientRect();
  const x = ((clientX - rect.left) / Math.max(1, rect.width)) * 2 - 1;
  const y = -((clientY - rect.top) / Math.max(1, rect.height)) * 2 + 1;
  pointer.set(x, y);
  raycaster.setFromCamera(pointer, camera);
  const hits = raycaster.intersectObject(modelRoot, true);
  for (let i = 0; i < hits.length; i++) {
    const mesh = hits[i].object;
    if (!mesh || !mesh.isMesh || !isVisibleInTree(mesh)) continue;
    highlightMesh(mesh);
    post('selection', {
      partName: mesh.userData.rhinePart || normalizePartName(mesh.name),
      meshIndex: Number.isInteger(mesh.userData.rhineMeshIndex) ? mesh.userData.rhineMeshIndex : -1,
      point: {
        x: round(hits[i].point.x, 3),
        y: round(hits[i].point.y, 3),
        z: round(hits[i].point.z, 3)
      }
    });
    return;
  }
  // No hit: no selection event, no invented part name.
}

function endPointer(event) {
  if (!pointerDown || event.pointerId !== pointerId) return;
  pointerDown = false;
  try {
    canvas.releasePointerCapture(event.pointerId);
  } catch (error) {
    // Pointer capture may already be gone.
  }
  if (dragging) {
    postYaw();
  } else if (event.type === 'pointerup') {
    pick(event.clientX, event.clientY);
  }
  dragging = false;
  needsRender = true;
}

canvas.addEventListener('pointerdown', function (event) {
  if (event.button !== undefined && event.button !== 0) return;
  pointerDown = true;
  pointerId = event.pointerId;
  startX = event.clientX;
  startY = event.clientY;
  lastX = event.clientX;
  dragging = false;
  try {
    canvas.setPointerCapture(event.pointerId);
  } catch (error) {
    // Some WebView builds do not expose pointer capture; drag still works.
  }
});

canvas.addEventListener('pointermove', function (event) {
  if (!pointerDown || event.pointerId !== pointerId) return;
  const dx = event.clientX - lastX;
  lastX = event.clientX;
  if (!dragging && (Math.abs(event.clientX - startX) + Math.abs(event.clientY - startY)) > 3) {
    dragging = true;
  }
  if (!dragging) return;
  yawOffset -= dx * 0.008;
  applyView();
  const now = Date.now();
  if (now - lastYawPost > 80) {
    lastYawPost = now;
    postYaw();
  }
  event.preventDefault();
});

canvas.addEventListener('pointerup', endPointer);
canvas.addEventListener('pointercancel', endPointer);
canvas.addEventListener('contextmenu', function (event) { event.preventDefault(); });
canvas.addEventListener('webglcontextlost', function (event) {
  event.preventDefault();
  fail('webgl', 'WebGL context lost');
});

window.__rhineBasicScene = {
  setYaw: function (radians) {
    const value = Number(radians);
    if (!Number.isFinite(value)) return;
    yawOffset = value;
    applyView();
    postYaw();
  },
  resetView: function () {
    yawOffset = 0;
    applyView();
    postYaw();
  },
  setTheme: function (value) {
    const next = Number(value);
    if (!Number.isFinite(next)) return;
    theme = clamp01(next);
    applyThemeColors();
    // Fog near/far read the theme (Qt/src/NativeSceneCamera.cpp:95-97), so the
    // view has to be re-derived, not just the colours.
    applyView();
  },
  // Qt/src/NativeScene.cpp:165-197 owns the mode string (archive/detail/boot);
  // RhiScene.cpp:3524 is only the consumer that turns it into detailMode. All
  // three spellings are accepted so a boot host can forward BasicPhase.boot
  // (lib/basic/basic_models.dart:348); nothing here selects boot on its own,
  // and an unknown string is still ignored instead of guessed.
  // Note: Qt eases m_detail through the actor lift (NativeSceneUpdate.cpp:178-186,
  // blend 1-exp(-seconds*2.8)), so a real page switch takes ~1 s. This only moves
  // the target; stepDetailBlend() walks there at the same rate.
  setMode: function (mode) {
    const known = resolveSceneMode(mode);
    if (known === null) return;
    sceneMode = known;
    sceneDetail = known === 'detail' ? 1 : 0;
    // detailMode reads the mode (RhiScene.cpp:3524), so the selected shell's
    // opacity has to follow a mode switch.
    refreshShellRules();
    applyView();
  },
  // One entry point for the live push from Dart: the platform view sends the
  // fields that changed together, and this applies them in a single view
  // rebuild so theme and detail can never be observed half-applied.
  setScene: function (next) {
    if (!next || typeof next !== 'object') return;
    let changed = false;
    if (next.theme !== undefined) {
      const value = Number(next.theme);
      if (Number.isFinite(value)) {
        theme = clamp01(value);
        applyThemeColors();
        changed = true;
      }
    }
    const nextMode = resolveSceneMode(next.mode);
    if (nextMode !== null) {
      sceneMode = nextMode;
      sceneDetail = nextMode === 'detail' ? 1 : 0;
      refreshShellRules();
      changed = true;
    }
    if (next.music !== undefined) {
      // An explicit null is a real instruction (clear back to Qt's placeholder
      // cover), not "no change". Identity never moves the camera.
      applyMusic(normalizeMusic(next.music));
    }
    if (changed) applyView();
  }
};

function loop(now) {
  window.requestAnimationFrame(loop);
  const settling = stepDetailBlend(typeof now === 'number' ? now : performance.now());
  if (!renderer || !scene || !camera) return;
  if (!settling && !needsRender) return;
  if (settling) applyView();
  needsRender = false;
  renderer.render(scene, camera);
}

function boot() {
  if (!canvas) {
    fail('webgl', 'canvas #scene-canvas missing');
    return;
  }
  try {
    renderer = new THREE.WebGLRenderer({
      canvas: canvas,
      antialias: true,
      alpha: false,
      powerPreference: 'high-performance'
    });
    renderer.outputColorSpace = THREE.SRGBColorSpace;  // GAP-2: Qt has no tonemap flag
    renderer.toneMapping = THREE.NoToneMapping;        // GAP-2
    renderer.autoClear = true;
    renderer.sortObjects = true;
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  } catch (error) {
    renderer = null;
    fail('webgl', error);
    return;
  }

  scene = new THREE.Scene();
  camera = new THREE.PerspectiveCamera(5, 16 / 9, NEAR_PLANE, FAR_PLANE);
  camera.matrixAutoUpdate = true;

  // GAP-3: exact Qt KEY_LIGHT direction, but Three applies it globally rather
  // than only to the hero/v_mode > 0.5 surfaces. No Qt shadow map is ported.
  const key = new THREE.DirectionalLight(0xffffff, 1.0);
  key.position.set(
    KEY_LIGHT_DIRECTION.x * 20,
    KEY_LIGHT_DIRECTION.y * 20,
    KEY_LIGHT_DIRECTION.z * 20
  );
  key.target.position.set(0, 0, 0);
  key.target.updateMatrixWorld();
  key.name = 'qt-key-light-direction';
  scene.add(key);
  scene.add(key.target);

  const ambient = new THREE.AmbientLight(0xffffff, 0.55);  // GAP-1 approximation
  ambient.name = 'approx-ambient';
  scene.add(ambient);

  // GAP-4: Qt opticalLight is a scalar on the baked light atlas, not a point
  // light. No positional light or emission is invented without that atlas.

  floor = new THREE.Mesh(
    new THREE.PlaneGeometry(200, 200),
    new THREE.MeshStandardMaterial({ roughness: FLOOR_ROUGHNESS, metalness: 0 })
  );
  floor.position.set(0, FLOOR_Y, 0);
  floor.rotation.x = -Math.PI / 2;
  floor.name = 'qt-floor';
  scene.add(floor);

  applyThemeColors();
  resize();
  window.addEventListener('resize', resize);
  if (typeof ResizeObserver !== 'undefined') {
    resizeObserver = new ResizeObserver(resize);
    resizeObserver.observe(canvas);
  }
  window.requestAnimationFrame(loop);

  const loader = new GLTFLoader();
  loader.load(ASSET_URLS[modelKey], onModelLoaded, undefined, function (error) {
    fail('glb', error);
  });
}

boot();
