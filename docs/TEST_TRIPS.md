# Test trips (golden routes)

Eleven trips × six ride types = 66 golden cases, run by `Tests/Golden/GoldenRouteTests.swift` against a real region pack.

```bash
TEST_RUNNER_VELIX_PACK_DIR=$PWD/pipeline/out/lombardy TEST_RUNNER_VELIX_GOLDEN_OUT=$PWD/build/golden \
  xcodebuild -scheme Velix -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.0' -derivedDataPath build/DerivedData \
  -skipMacroValidation -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO test -only-testing:VelixGoldenTests
```

## Trips

| # | Trip | From → to (lat,lon) | Why it's here |
|---|---|---|---|
| 1 | Porta Venezia → Politecnico | 45.4746,9.2050 → 45.4781,9.2272 | Daily commute; tram crossings in Città Studi; the pinned M1 benchmark. |
| 2 | Duomo → Bicocca | 45.4642,9.1900 → 45.5140,9.2110 | Design example: avoid busy Viale Fulvio Testi / Viale Monza. |
| 3 | Darsena → Città Studi | 45.4520,9.1757 → 45.4760,9.2350 | Cross-city; tram corridors and the cobbled centre. |
| 4 | Stazione Centrale → Brera (Via Fiori Chiari) | 45.4855,9.2035 → 45.4720,9.1865 | Cobbled destination: Cargo may be blocked by No cobbles. |
| 5 | Porta Romana → Arco della Pace | 45.4520,9.2030 → 45.4757,9.1725 | Through the centre: cobbles, pedestrian zones, tram streets. |
| 6 | San Siro → Duomo | 45.4781,9.1240 → 45.4642,9.1900 | Long western axis: lanes vs busy roads, tram streets near the centre. |
| 7 | Darsena → Abbiategrasso (Naviglio Grande) | 45.4520,9.1757 → 45.3986,8.9188 | 22 km Naviglio Grande towpath; Darsena start among tram rails. |
| 8 | Stazione Centrale → Villa Reale, Monza | 45.4855,9.2035 → 45.5885,9.2740 | 15 km out of Milan (transit trigger later); park paths in Monza. |
| 9 | Bovisa → Parco Nord | 45.5020,9.1590 → 45.5300,9.1960 | Off-road park network: Gravel/MTB go more off-road than Fastest. |
| 10 | Bergamo FS → Città Alta | 45.6905,9.6750 → 45.7037,9.6625 | Steep: Max grade 6 % blocks Cargo; climbs for the others. |
| 11 | Via Soave → Monza | 45.447767,9.1963936 → 45.5845,9.2744 | Filippo's 19 km ride (25–26 Nov): City keeps off the Bastioni, Via Ripamonti's rails and setts, and a zig-zag. His ride took the back streets parallel to the Bastioni (Corio, Vasari, Morosini, Poerio, Melzo) to Corso Buenos Aires; with one-ways followed (16 Dec) those are ridden the wrong way, so they're no longer expected. |
| 12 | Grugnotorto, east → west (GruBrìa GR6) | 45.5855,9.2090 → 45.5858,9.1690 | Signed MTB trail (GruBrìa ring GR6, OSM relation 7740967): MTB Best follows ≥ 1 km of it (12 Dec). |
| 13 | Pavia → Abbiategrasso (Dorsale Sesto Calende–Pavia) | 45.1886,9.1446 → 45.3986,8.9188 | MTB follows the Dorsale along the Ticino, a cycle route 60 % unpaved that Routes lists as fitting MTB: ≥ 15 km on signed trails (13 Dec). |
| 14 | Via Soave → Foro Buonaparte (Decathlon) | 45.447767,9.1963936 → 45.46845,9.18257 | Filippo's ride of 20 Dec: City took Via della Chiusa, Via Olmetto, Via dei Piatti, Via San Maurilio and Via Bocchetto, all setts with granite strips that OSM tags `cobblestone:flattened` or `surface_bike=milanese_paving`. They count as mild cobbles (Filippo, 20 Dec): Best may still ride them, but its cobbles must include them (80 m → ≈ 1 km counted). Cargo may be blocked by No cobbles (Via Antonio Banfi). |

## What every case must satisfy (robust to monthly OSM changes)

- A route exists (`noRoute` fails the test).
- **Cargo / kids** (strict): either Best meets every active rule, or the result is *No route meets your Cargo / kids rules* for a rule listed as an expected block below.
- **Other ride types** (soft rules, design: City Best keeps 70 m of cobbles with *No cobbles* on): never blocked, and Best scores no worse than Fastest on the planner's score (time + rule penalty; for City also lane-less main roads and turns, `RoutePlanner.score`).
- Fastest is never slower than Best. A separate Fastest card only when it is ≥ 5 % quicker; otherwise one *Best and fastest* card with its line.
- Road: ≤ 200 m unpaved. City trip 11: < 50 m on Via Giuseppe Ripamonti, < 200 m on the Bastioni (Caldara, Regina Margherita, Bianca Maria, Majno), < 3.2 km of lane-less main road (2.5 km before one-ways were followed), turns ≤ Fastest's + 12. Gravel on trips 7 and 9: at least as off-road as Fastest. MTB on trips 7, 9, 12 and 13: at least as many off-road metres (unpaved, paths, tracks) as Fastest; trip 12: ≥ 1 km on signed trails; trip 13: ≥ 15 km. Signed trails are what Routes → Fits MTB lists: MTB routes and cycle routes at least half unpaved (13 Dec). Gravel and MTB, like Road, have no *Never along tram rails* rule, and MTB's Best has no time cap (12 Dec). City trip 2: < 500 m on Viale Fulvio Testi. City: no steps except at the doorstep.
- Planning finishes in < 5 s on the simulator (phone budget 1.5 s, measured on the iPhone 11 separately).

**Expected Cargo / kids blocks** (data, not bugs): trip 3 and 7 *Never along tram rails* (tram corridors around Darsena); trip 4 *No cobbles* (cobbled destination); trip 5 any rule (cobbled, pedestrian centre); trip 8 *No steps or narrow gaps* (cycle barrier on the way into Monza, OSM n2704536133); trip 10 *Max grade 6%* (Città Alta); trip 12 *Bike lanes only* or *No steps or narrow gaps* (Grugnotorto park: cycle barriers and lane-less links); trip 13 *No cobbles* or *Bike lanes only* (country roads without lanes, cobbles in Pavia).

## Results on pack 2026.10 (M3 build, 60 cases)

Best card line, or the blocking rule. *one card* = a single *Best and fastest* card. Last row: metres of cobbles left on City's Best.

| # | City | E-bike | Road | Gravel | MTB | Cargo / kids |
|---|---|---|---|---|---|---|
| 1 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | +1 min · calmer streets |
| 2 | one card: Fastest is only 90 s quicker, with rails along Via Santa Margherita. So there’s one route. | +1 min · avoids rails along Via Santa Margherita and 530 m cobbles | one card: Fastest is only 40 s quicker. So there’s one route. | +2 min · 2.9 km of park path | +4 min · 2.9 km of park path | +2 min · calmer streets |
| 3 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | ⛔ Never along tram rails |
| 4 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | +17 min · avoids 270 m cobbles |
| 5 | +2 min · avoids rails along Corso Magenta and 330 m cobbles | one card: Fastest is only 20 s quicker, with rails along Corso Magenta. So there’s one route. | +5 min · avoids rails along Via Giosuè Carducci and 330 m cobbles | one card: Fastest is only 20 s quicker, with rails along Corso Magenta. So there’s one route. | +2 min · 890 m more off-road and 860 m of park path | +15 min · avoids rails along Corso Magenta and 630 m cobbles |
| 6 | +3 min · avoids rails along Via Vincenzo Monti and 400 m cobbles | +2 min · avoids rails along Via Vincenzo Monti and 360 m cobbles | +9 min · avoids rails along Via Giovanni Boccaccio and 210 m cobbles | +4 min · 5.3 km of park path | +5 min · 4.4 km of park path | +20 min · avoids rails along Via Vincenzo Monti and 590 m cobbles |
| 7 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | ⛔ Never along tram rails |
| 8 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | ⛔ No steps or narrow gaps |
| 9 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | +1 min · calmer streets | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | +4 min · calmer streets |
| 10 | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | one card: Fastest takes the same way. So there’s one route. | ⛔ Max grade 6% |

| Cobbles on City Best (m) | 1: 0 | 2: 0 | 3: 290 | 4: 62 | 5: 294 | 6: 188 | 7: 159 | 8: 24 | 9: 13 | 10: 670 |
|---|---|---|---|---|---|---|---|---|---|---|
