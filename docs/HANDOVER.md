# Velix handover (3 Dec 2026)

This is for a new Claude Code session that knows nothing about the work so far. Read it after `CLAUDE.md`, and keep it current: when an item here is done, strike it or delete it in the same PR.

## 1. Where the project stands
- **M0–M9 and M11 are done.** M11 "Europe, public release" closed on 3 Dec with the first Europe publish (2026.12) and the phone checks (§4). Velix is public on GitHub, free and open source.
- **What's left:** the open items below (§2.1–2.3), the backlog when Filippo asks for it (§2.4), then M10 PR 4, the demo (§2.5). M10 closes last.

| Milestone | State | Notes |
|---|---|---|
| M0–M9 | ✅ | Spike report `docs/spikes/M1_REPORT.md`; golden tests `docs/TEST_TRIPS.md`. Apple Health and Strava dropped (6 Nov) |
| M10 PR 1 Accessibility, PR 2 Performance | ✅ #49, #54, #55 | Numbers in §4 |
| M10 PR 3 Weather notice | ❌ removed | Filippo doesn't want it (8 Nov) |
| M11 PR 1–6 | ✅ #61–#64, #80, #81, #84, #85, #86 + this PR | 223 regions published, signed, monthly |
| Backlog | when asked | §2.4 |
| M10 PR 4 Demo build + script | last | §2.5. M10 closes when Filippo signs off the demo |

## 2. What to do next, in order

### 2.1 Phone signing: renew before Tue 8 Dec, 22:14 (Italy)
The free Personal Team profile expires then and the app stops opening on the iPhone. Rebuilding doesn't renew it; the steps are in the `velix-phone` skill, "Rules".

### 2.2 Small fixes found in the M11 phone checks (3 Dec)
1. **Resuming a pack download with an expired link restarts it from zero.** `URLSessionPackDownloader` resumes with URLSession resume data, which holds GitHub's signed download URL; that URL expires within minutes. The resumed request gets a 431-byte error page, the download fails, the resume file is deleted, and the next launch downloads the file again from the start (Lombardy's 274 MB map, 3 Dec). Fix: when a resumed download fails or returns non-2xx, retry once from the asset's own URL. App PR with a unit test.
2. **Background updates are invisible and stop when the phone locks.** "Update automatically" installs newer packs silently, one at a time, only while Velix is open and in front. Filippo took the untouched screen for "done". A small "Updating…" line in You → Offline map would need new copy (ask first); a background URLSession would let updates finish with the phone locked. Raise it with Filippo; don't build unasked.
3. **Greek all-caps labels keep their accent** (ΠΛ'ΑΚΑ instead of ΠΛΑΚΑ). The styles uppercase district and suburb names, and uppercasing keeps the tonos. Fix in `tools/stylegen` (strip Greek accents before `upcase`), all five styles. It's a map-style change: asked Filippo on 3 Dec, waiting for his OK.
4. **Pipeline retries.** Geofabrik (curl exit 7) and ghcr.io ("failed to resolve reference" for the planetiler and gdal images) failed from GitHub's runners in the first Europe run. Add longer retries with back-off to the leaf downloads and the `docker pull`s in `pipeline/` (Geofabrik is reachable again minutes later). Also give the golden test's 5000 ms timing check some CI headroom: it failed once at 5158 ms.
5. **59 stray `2026.11.x` releases** from a mixed rerun on 2 Dec are not in the index. The monthly pruning removes them when they're two months old; nothing to do unless they get in the way.

### 2.3 The monthly pack run
*Region pack* runs by itself on the 1st at 03:00 UTC, builds all 223 regions (≈ 14 h), signs and publishes. Check it the next day: every build green, the index updated (`pack-index` release), the golden job green. If something failed, see §5 "Pack runs".

### 2.4 Backlog: raised and never decided (ask Filippo when relevant; don't build unasked)
1. **Picking a start point other than the current location.** Asked 19 Oct and 29 Oct: "I can't set an origin and destination in the app, only the destination". DECISIONS (18 Oct) deferred it. `RouteOptionsModel` plans only from `app.location`. This is the most-requested missing feature.
2. **Hazards on the browse map.** 29 Oct: "Perhaps they are more useful in browsing mode and free driving modes… only show cobbles, steps, and steep climbs". There's no free-ride mode, and steep climbs aren't in the pack sidecar.
3. **A cap on long Best detours.** Noted "still to do" on 19 Oct; the Road golden trip 6 tolerance was raised instead. City Best got a 20 % cap on 26 Nov; the other ride types have none.
4. **Unanswered questions from 29 Oct:**
   - keep or remove the "Why this route → On your route" hazard text rows;
   - whether tram *crossings* should count in route scoring (today only rails running along the street do).
5. **The `trenitalia://` URL scheme has never been verified on a device.** It's in `App/Transit/TransitCopy.swift` and falls back to the App Store page.
6. **Unanswered questions from 7 Nov:**
   - the next-turn street tag can sit under the map controls;
   - country and region borders are hidden under satellite imagery.
7. **Riding in landscape.** The app is portrait-only, Filippo asked on 7 Nov and didn't follow up.
8. **An exact battery %/h.** Optional: Filippo said "no more rides". Today's figure is "under 10 %/h".
9. **Outside-region check:** DECISIONS (18 Oct) says it uses the pack bbox ("polygon later"). `coverage.geojson` may already cover this, so check before doing anything.
10. **Local branches:** many are merged and can be deleted. Ask first. `destination-preview` and `phone-test` have commits not in `main`; both can go once Filippo agrees.

**Dropped, don't bring back:**
- Apple Health and Strava;
- the M7 real-ride criterion;
- hazard visuals or voice while riding;
- the severe-weather notice;
- bevelled building corners;
- wall transparency (buildings are one slice since 24 Nov);
- the cold-start fixes (start is already ≈ 0.15 s);
- dark satellite;
- a map style remembered per ride type (it's per session now);
- more M10 test rides.

### 2.5 M10 PR 4: demo, last (plan agreed on 6 Nov: "Script + recorded clips (Recommended)")
- Install a Release build on the phone and run a smoke pass.
- Write `docs/demo/DEMO_SCRIPT.md` for a 60–90 s video in 5 scenes, with **no hazard-alert scene** (alerts while riding were set aside):
  1. commute in 2 taps;
  2. riding;
  3. a long trip with the train suggestion;
  4. a gravel route from Routes;
  5. the ride summary and GPX share.
  Show the OSM attribution.
- Record simulator clips with `xcrun simctl io booted recordVideo` into `build/demo/`. Filippo films or assembles the phone parts himself.
- **M10 closes only when Filippo signs off the demo build.**

## 3. How Filippo works (beyond CLAUDE.md "Working agreements")
- He is the only user and reviewer. He tests on an iPhone 11 after each round and sends feedback as numbered lists, sometimes with screen recordings in `~/Downloads`.
- He is often away from Lombardy: phone checks are simulated rides started from the Mac (`-fake-location`, `-simulate-ride`, `-ride-to`, `-start-ride`, `-install-region`; CLAUDE.md "Commands").
- He often says "you decide" or "disregard my suggestion if you have a better recommendation". Make a recommendation and act on it, then report.
- **Merge on green yourself** (22 Nov): no "check CI and merge #N" needed. Visual work merges after he has seen it.
- **"install it" / "phone connected, unlocked, launch it"** means build, check the .app, install, launch (velix-phone).
- He reads replies on screen, so keep them short:
  - lead with the outcome;
  - put numbers in a table;
  - end with what he needs to do, if anything.
  - Avoid internal IDs and jargon.
- **Personal project:** use only his personal accounts and tools (see `CLAUDE.local.md`). No company plugins or MCP servers.

## 4. Numbers worth knowing

**First Europe publish (2026.12, 1–2 Dec):**

| | |
|---|---|
| Regions published | 223 of 223, all signed, all with a time zone |
| Largest download | 311 MB (budget 300 MB per part: routing, optional map) |
| Golden tests (Lombardy) | pass |
| Runs needed | 4, all for infrastructure: Geofabrik and ghcr.io unreachable, no macOS runner, one mixed rerun (§5) |

**Phone checks (iPhone 11, 3 Dec, simulated rides at 10 m/s, 2D):**

| Check | Result |
|---|---|
| Lombardy, Munich, Paris, Zurich 2026.11 → 2026.12 from the signed index | ✅ time zone in each manifest (after the §2.2 stalls) |
| Lisbon bike + train at 08:05 Lisbon time | ✅ Rossio 08:11 on the CP Sintra line, as Transitous (Rome would show 09:11) |
| Greek (Athens) and Cyrillic (Sofia) labels, light and dark | ✅ apart from the Greek caps accent (§2.2) |

| Ride | Distance | fps median / worst minute | Memory peak | CPU median | Crash |
|---|---|---|---|---|---|
| Lisbon, Rossio → Belém | 8.1 km | 30 / 29 | 388 MB | 35 % | none |
| Athens, Syntagma → Kallithea | 5.1 km | 30 / 30 | 398 MB | 38 % | none |
| Sofia, centre → Studentski grad | 6.4 km | 30 / 30 | 292 MB | 32 % | none |
| Paris (30 Nov, for comparison) | | 30 | 494 MB | | none |

**App (iPhone 11, 8 Nov, see DECISIONS):**

| | |
|---|---|
| Cold start | ≈ 150 ms to the first screen, ≈ 390 ms to the first full map frame. ≈ 1 s on the first launch after an install |
| Riding map | capped at 30 fps, 0–3 slow frames per ride. Other maps run at 60 |
| App CPU while riding | 32–41 % of a core |
| Battery while riding | **under 10 %/h** (likely 6–9), down from 18 %/h on the M1 real ride |
| Memory over a ride | 300–500 MB on short rides, up to 600–790 MB on long ones. It's MapLibre's cache: it drops to ≈ 400 MB in the background |

## 5. Gotchas that cost hours before
- **Two Xcodes, one Package.resolved.** CI uses Xcode 26.x and the Mac uses Xcode 27, and `swift-custom-dump` 1.7.3 has two manifests. `Package.resolved` must pin both `xctest-dynamic-overlay` 1.13.1 and `swift-issue-reporting` 2.1.2. Don't let Xcode "clean up" either pin.
- **CI's package cache is keyed on Package.resolved.** Changing that file forces fresh downloads, and GitHub sometimes fails them with 504 or "could not connect". Rerun the job; it isn't a code problem.
- **CI without a macOS runner** is cancelled after 15 min in the queue. Rerun the job.
- **The colour-literal guard** in CI also catches hex colours in comments outside `Generated/`. Write colour names in comments.
- **Simulator destination:** `name=iPhone 16,OS=18.0`. Snapshot references come from that device, and re-recording needs two test runs.
- **Profiling:** xctrace's Power Profiler crashes on save in Xcode 27.0, and Activity Monitor hangs. Use the ride log's health line (`cpu`, `fps`, `slow`, `mb` per minute) and `tools/ride-report`.
- **Battery %:** reported in 5 % steps, held at 100 % for a while after charging. Compare builds on CPU.
- **Phone connection:** "connecting" or "unavailable", or copies that hang, mean it needs replugging, unlocking and Trust. See velix-phone.
- **Phone tests:** keep Auto-Lock off. A locked phone pauses pack downloads and throttles the map. A `devicectl … launch --console` that ends (timeout, `head`, kill) also quits the app: launch without `--console` when the app should stay open for Filippo.
- **A hidden map still renders:** the home map sits under the riding screen (fullScreenCover) and keeps drawing. That's why the app location moves only every 100 m while riding.
- **Stacked PRs:** retarget the child to `main` before deleting the parent's branch. #35 was auto-closed that way. Resolve DECISIONS.md conflicts by keeping both sides, newest first.
- **Pack runs:**
  - Failures from Geofabrik (curl exit 7), ghcr.io ("failed to resolve reference") or a missing macOS runner are infrastructure: rerun.
  - **Never `gh run rerun --failed` after a slice failure.** It reruns every build, the artifacts of two attempts mix, and the publish job's `cmp` of manifest against signed manifest fails for most regions. Rerun a single job (`gh run rerun <run> --job <id>`, e.g. golden), or dispatch *Region pack* with only the failed regions and `publish: true`: the index keeps the other regions.
  - The GitHub API returns 502 for a run's full job list; page it (`jobs?filter=latest&per_page=30&page=N`).
  - A manual dispatch publishes only with `publish: true`.
- **Pipeline on the Mac:**
  - Docker runs through Colima (12 GB); run `colima stop` when done.
  - Overpass needs a User-Agent (406/504 otherwise).
  - Use the system `/usr/bin/curl`, because another curl's CA bundle lacks GlobalSign R46.
- **Signing on the Mac:** macOS's `/usr/bin/openssl` is LibreSSL and has no `pkeyutl -rawin`; use Homebrew's OpenSSL, 3 or newer (`tools/packkey/new-key.sh` picks it).
- **Testing the installed pack:** `-use-sideloaded` forces the side-loaded copies, so test installed packs without it.

## 6. Files that matter most
- **Rules and context:**
  - `CLAUDE.md`
  - `CLAUDE.local.md` (local only)
  - `docs/BRIEF.md` §8
  - `docs/BUILD_PLAN.md`
  - `docs/DECISIONS.md` (≈ 280 rows; read the top 30)
- **Design (read-only):** `design/HANDOFF.md`, `design/README.md`, `design/*.dc.html`
- **Skills:** `.claude/skills/velix-{screen,verify,region-pack,ship,phone,pr}/SKILL.md`
- **App entry points:**
  - `App/VelixApp.swift`
  - `App/AppState/AppModel.swift` (app state)
  - `App/AppState/PackService.swift` (region downloads and updates)
  - `App/Features/Root/RootView.swift` (debug launch arguments)
  - `App/Features/Ride/RideView.swift`
  - `App/Features/Riding/RideSession.swift`
- **Tools:** `tools/ride-report/ride_report.py`, `pipeline/README.md`, `.github/workflows/region-pack.yml`
