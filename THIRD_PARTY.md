# Third-party software, data and assets

Velix is licensed under Apache-2.0 (see `LICENSE`). Everything below keeps its own licence. Every dependency must have an OSI licence (fonts: OFL; icons: ISC; data: ODbL / CC BY). Update this file with every new dependency.

## Swift packages (pinned in `project.yml`, resolved in `Package.resolved`)

| Package | Version | Licence | Used for |
|---|---|---|---|
| [Ferrostar](https://github.com/stadiamaps/ferrostar) (FerrostarCore, FerrostarMapLibreUI, FerrostarSwiftUI) | 0.57.0 | BSD-3-Clause | Navigation core, route progress, rerouting |
| [MapLibre Native iOS](https://github.com/maplibre/maplibre-gl-native-distribution) | 6.31.0 | BSD-2-Clause | Map rendering |
| [MapLibre SwiftUI DSL](https://github.com/maplibre/swiftui-dsl) (MapLibreSwiftUI; also via Ferrostar) | 0.25.0 | BSD-3-Clause | SwiftUI map wrapper |
| [valhalla-mobile](https://github.com/Rallista/valhalla-mobile) | 0.6.3 | MIT | On-device Valhalla routing |
| [Valhalla](https://github.com/valhalla/valhalla) (inside valhalla-mobile) | bundled | MIT | Routing engine |
| [valhalla-openapi-models-swift](https://github.com/Rallista/valhalla-openapi-models-swift) (via valhalla-mobile) | 0.5.4 | MIT | Valhalla request/response models |
| [Light-Swift-Untar](https://github.com/UInt2048/Light-Swift-Untar) (via valhalla-mobile) | 1.0.4 | BSD-2-Clause | Tile archive extraction |
| [AnyCodable](https://github.com/Flight-School/AnyCodable) (via valhalla models) | 0.6.7 | MIT | JSON models |
| [swift-syntax](https://github.com/swiftlang/swift-syntax) (build-time, macros) | 602.0.0 | Apache-2.0 | MapLibre DSL macros |
| [swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing) (tests only) | 1.19.6 | MIT | Snapshot tests |
| [swift-custom-dump](https://github.com/pointfreeco/swift-custom-dump) (tests only) | 1.7.3 | MIT | Test diffs |
| [xctest-dynamic-overlay](https://github.com/pointfreeco/xctest-dynamic-overlay) (tests only) | 1.13.1 | MIT | Test support |

## Build tools (not shipped)

| Tool | Licence | Used for |
|---|---|---|
| [Valhalla](https://github.com/valhalla/valhalla) Docker image `ghcr.io/valhalla/valhalla:3.9.0` | MIT | Building routing tiles |
| [osmium-tool](https://osmcode.org/osmium-tool/) | GPL-3.0 (tool only, not linked) | Clipping OSM extracts |
| [Colima](https://github.com/abiosoft/colima) | MIT | Local Docker engine |
| [fontTools](https://github.com/fonttools/fonttools) | MIT | Cutting static font instances |
| [GDAL](https://gdal.org) image `ghcr.io/osgeo/gdal:ubuntu-small-3.11.4` | MIT | DEM → SRTM tiles |
| [MapLibre GL JS](https://github.com/maplibre/maplibre-gl-js) 4.7.1 | BSD-3-Clause | Golden-route review map (`tools/route-review`, not in the app) |
| [pyosmium](https://osmcode.org/pyosmium/) 4.0.2 | BSD-2-Clause | Reading OSM in the pipeline |
| [Shapely](https://github.com/shapely/shapely) 2.0.7 | BSD-3-Clause | Hazard geometry |
| [pyproj](https://github.com/pyproj4/pyproj) 3.7.1 | MIT | Metric projection |
| [PyYAML](https://github.com/yaml/pyyaml) 6.0.2 | MIT | Config |
| [jsonschema](https://github.com/python-jsonschema/jsonschema) 4.23.0 | MIT | Manifest validation |
| [timezonefinder](https://github.com/jannikmi/timezonefinder) 6.5.9 | MIT | Each region's time zone (region catalogue) |
| Geofabrik extract index (download.geofabrik.de/index-v1.json) | ODbL 1.0 (OSM-derived polygons) | Region catalogue: leaf extracts, their borders and the country borders in `pipeline/regions/` |
| [planetiler](https://github.com/onthegomap/planetiler) 0.10.2 (OpenMapTiles profile) | Apache-2.0 (profile BSD-3-Clause) | Building the basemap tiles |
| [tippecanoe](https://github.com/felt/tippecanoe) 2.79.0 | BSD-2-Clause | Building the overlay tiles |
| [node-fontnik](https://github.com/mapbox/node-fontnik) 0.7.7 | BSD-3-Clause | Map label glyphs (SDF PBF) from the bundled fonts |
| [@mapbox/glyph-pbf-composite](https://github.com/mapbox/glyph-pbf-composite) 0.0.3 | BSD-2-Clause | Merging Atkinson's and Noto Sans's glyphs in one range (`tools/glyphs`) |
| [@maplibre/maplibre-gl-style-spec](https://github.com/maplibre/maplibre-style-spec) 26.4.4 (`gl-style-validate`) | BSD-3-Clause | Validating the generated map styles (CI) |
| [d3](https://d3js.org) 7.9.0 (cdnjs, P3 frame harness only) | ISC | `tools/p3-frames` runs the design's renderer, which uses d3 for contours |

## In-app licence texts

You → About → Open-source licences shows the full text of every licence above that ships in the app (`App/Resources/Licenses.json`, from `tools/licenses/licenses.py`; CI checks it against this file).

## Fonts (bundled in `App/Resources/Fonts/`)

| Font | Files | Licence |
|---|---|---|
| Atkinson Hyperlegible, © 2020 Braille Institute of America | Regular, Bold (from google/fonts); also as map glyphs in `App/Resources/MapStyle/glyphs/` (SDF PBF built from the same files) | SIL OFL 1.1 (`OFL-AtkinsonHyperlegible.txt`) |
| Familjen Grotesk, © 2021 The Familjen Grotesk Project Authors | Medium, SemiBold, Bold: static instances cut from the google/fonts variable font v2.002 with fontTools `varLib.instancer` (no Reserved Font Name declared) | SIL OFL 1.1 (`OFL-FamiljenGrotesk.txt`) |
| Noto Sans, © 2022 The Noto Project Authors | Not bundled as a font: only its Greek and Cyrillic glyphs, as map label glyphs in the Atkinson folders of `App/Resources/MapStyle/glyphs/` (SDF PBF built by `tools/glyphs/build.sh` from the unhinted Regular and Bold TTFs, notofonts.github.io, NotoSans v2.015) | SIL OFL 1.1 (`tools/licenses/texts/noto-sans.txt`) |

## Icons and artwork

| Asset | Licence |
|---|---|
| [Lucide](https://lucide.dev) icons (`design/assets/lucide/`, and `tools/icons-extra/` from lucide-static 0.460.0) | ISC (`design/assets/lucide/LICENSE`) |
| Velix custom glyphs and app icon (`design/assets/`, `tools/glyphs-extra/`) | Apache-2.0 (this project) |

## Map and routing data

| Data | Licence | Attribution |
|---|---|---|
| OpenStreetMap (Geofabrik extracts) | ODbL 1.0 | "© OpenStreetMap contributors" on every map |
| OpenMapTiles schema; basemap tiles built from OSM with planetiler (in the pack) | CC BY 4.0 (schema/tiles), ODbL (data) | "© OpenMapTiles © OpenStreetMap contributors" on the map |
| OSM water polygons and lake centerlines (osmdata.openstreetmap.de, osm-lakelines) | ODbL 1.0 | "© OpenStreetMap contributors" |
| Natural Earth vector | Public domain | "Made with Natural Earth" (You → About) |
| Photon geocoder (komoot, photon.komoot.io; OpenStreetMap data) | Service: fair use; data ODbL 1.0 | "Search by Photon · © OpenStreetMap contributors" (You → About) |
| OpenFreeMap tiles (outside the downloaded regions, 100 MB cache) | Free, attribution requested | "OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors" (You → About) |
| Mapterhorn terrain tiles (tiles.mapterhorn.com; hillshade, z0–12, 100 MB cache): Copernicus GLO-30 and national elevation data (e.g. swisstopo swissALTI3D, Regione Lombardia DTM 5×5) | Per source: COPERNICUS free and open licence, CC BY 4.0, Open Government Data, … (download.mapterhorn.com/attribution.json) | "Mapterhorn: Copernicus GLO-30 (© DLR e.V. 2010–2014 and © Airbus 2014–2018, provided under COPERNICUS by the EU and ESA), swisstopo, Regione Lombardia and other national elevation data" (You → About) |
| EOX Sentinel-2 cloudless 2024 (tiles.maps.eox.at; the satellite style, z0–14, online only, 100 MB cache; Esri World Imagery dropped 9 Nov 2026) | CC BY-NC-SA 4.0 (non-commercial: Velix is free and non-commercial) | "Sentinel-2 cloudless (s2maps.eu) by EOX IT Services GmbH, contains modified Copernicus Sentinel data 2024" (map ⓘ, You → About) |
| GEDTM30 global 30 m terrain model, Ho et al. (2025), OpenGeoHub (doi:10.5281/zenodo.15689805) | CC BY 4.0 | "GEDTM30, OpenGeoHub, CC BY 4.0" (You → About, release notes). Grades in the routing tiles only; the DEM is not shipped |
| Transitous (api.transitous.org, MOTIS 2; online only: bike + train since M11 PR 4) with each operator's GTFS and GTFS-RT feeds | Service: free for open-source non-commercial apps (transitous.org/api), User-Agent with a contact; data: each feed's licence (transitous.org/sources) | "Trains and metro: Transitous" linking to transitous.org/sources (You → About) |
