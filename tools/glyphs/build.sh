#!/usr/bin/env bash
# Map label glyphs (SDF PBF) from the bundled fonts, with node-fontnik (BSD-3-Clause) and
# @mapbox/glyph-pbf-composite (BSD-2-Clause) in Docker. Noto Sans (OFL 1.1) fills Greek and Cyrillic, which
# Atkinson Hyperlegible lacks; it is fetched at a pinned commit and checked, and only its glyphs ship.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NOTO_COMMIT=28b15b4b43b7bed62b5cf6e6b0b5ff5846270535  # notofonts/notofonts.github.io, NotoSans v2.015
docker run --rm -v "$ROOT:/work" -w /work node:22.11.0-bookworm bash -c "
  set -euo pipefail
  mkdir -p /tmp/noto && cd /tmp/noto
  for f in Regular Bold; do
    curl -sSfL -o NotoSans-\$f.ttf https://raw.githubusercontent.com/notofonts/notofonts.github.io/$NOTO_COMMIT/fonts/NotoSans/unhinted/ttf/NotoSans-\$f.ttf
  done
  printf '%s\n' \
    'f3961a9cde016d41a4879aecda1474d3a36d6bf54fa0e4643de029cc2248b0e8  NotoSans-Regular.ttf' \
    '87cb2d84472a7d66da659ee47b6cdb9552326e8c128245231f191b6ac72529d9  NotoSans-Bold.ttf' | sha256sum -c --quiet
  cd /tmp && npm install --silent --no-save fontnik@0.7.7 @mapbox/glyph-pbf-composite@0.0.3 >/dev/null
  NOTO_DIR=/tmp/noto NODE_PATH=/tmp/node_modules node /work/tools/glyphs/build.js"
