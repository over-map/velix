// SDF glyph PBFs for the map labels (P3: Atkinson Hyperlegible Regular + Bold only, self-hosted).
// Noto Sans is the fallback for Greek and Cyrillic, which Atkinson lacks (4 Greek letters, no Cyrillic): its glyphs
// go into the Atkinson font folders, so the style's font stacks don't change. Atkinson wins wherever both have one.
// Run with tools/glyphs/build.sh; output App/Resources/MapStyle/glyphs/<fontstack>/<start>-<end>.pbf.
const fs = require('fs');
const path = require('path');
const fontnik = require('fontnik');
const composite = require('@mapbox/glyph-pbf-composite');

const root = path.resolve(__dirname, '../..');
const noto = process.env.NOTO_DIR;
const fonts = {
  'Atkinson Hyperlegible Regular': ['App/Resources/Fonts/AtkinsonHyperlegible-Regular.ttf', 'NotoSans-Regular.ttf'],
  'Atkinson Hyperlegible Bold': ['App/Resources/Fonts/AtkinsonHyperlegible-Bold.ttf', 'NotoSans-Bold.ttf'],
};
// Atkinson only: Latin, Latin-1, Latin Extended-A/B, IPA/spacing, general punctuation (·, –, ’, …), currency,
// letterlike, arrows.
const atkinson = [0, 256, 512, 8192, 8448, 8704];
// Combining accents (Atkinson) + Greek (Noto).
const merged = [768];
// Noto only: Cyrillic. Greek Extended (7936, polytonic) is left out: rare in OSM names, +267 KB.
const notoOnly = [1024];

const range = (font, start) =>
  new Promise((ok, fail) => fontnik.range({ font, start, end: start + 255 }, (e, d) => (e ? fail(e) : ok(d))));

async function main() {
  if (!noto) throw new Error('NOTO_DIR not set: run tools/glyphs/build.sh');
  for (const [stack, [file, fallback]] of Object.entries(fonts)) {
    const font = fs.readFileSync(path.join(root, file));
    const notoFont = fs.readFileSync(path.join(noto, fallback));
    const dir = path.join(root, 'App/Resources/MapStyle/glyphs', stack);
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
    const write = (start, pbf) => fs.writeFileSync(path.join(dir, `${start}-${start + 255}.pbf`), pbf);
    for (const start of atkinson) write(start, await range(font, start));
    // combine keeps the first buffer's glyph when both have the same code point.
    for (const start of merged) write(start, composite.combine([await range(font, start), await range(notoFont, start)], stack));
    for (const start of notoOnly) write(start, composite.combine([await range(notoFont, start)], stack));
    console.log(stack, atkinson.length + merged.length + notoOnly.length, 'ranges');
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
