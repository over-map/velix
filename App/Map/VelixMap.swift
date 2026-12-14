import MapLibre
import SwiftUI

/// Camera for ``VelixMap`` (MapLibre zoom, 512 px tiles: the same zooms as P3).
struct MapCamera: Equatable {
    var center: LatLon
    var zoom: Double
    var pitch: Double = 0
    var bearing: Double = 0
    /// Where the centre sits, as a share of the map's height from the top (riding: the rider low on screen, P5).
    var anchor: Double = 0.5
    /// The same across the map's width (riding in landscape: the rider in the middle of the map right of the cards).
    var anchorX: Double = 0.5
    /// Bumped to fly back to a camera equal to the last one set: after the rider pans, the set camera hasn't changed,
    /// so Recenter on the same position would otherwise do nothing.
    var revision = 0
}

/// How ``VelixMap`` moves to a new camera.
enum MapCameraMotion: Equatable {
    /// The default flight (S1, S3).
    case standard
    /// A view change while riding: 450 ms (`viewMode` token); a cut with Reduce Motion.
    case viewMode(reduceMotion: Bool)
    /// Following the rider fix by fix: a linear glide over the fix interval, so the map doesn't jump.
    case track
}

/// The Velix map: a P3 style from the region pack, the MapStyleSheet overlays and the route stack.
struct VelixMap: UIViewRepresentable {
    var style: MapStyleKind = .standard
    var mode: MapMode = .day
    var bikeLanes = false
    var transitLines = false
    var route: MapRouteModel?
    var camera: MapCamera
    var showsAttribution = true
    /// The rider (P3 puck) when there is no route puck.
    var userLocation: LatLon?
    var userHeading: Double?
    /// Space covered by sheets and bars, so the camera centres in what's left.
    var insets = UIEdgeInsets.zero
    /// Fit these points above the sheets (S3 route options); overrides `camera` while set.
    var fit: [LatLon]?
    var motion: MapCameraMotion = .standard
    /// Riding: coarser tiles far from the camera in the pitched 3D view (see ``Coordinator/applyDetail(on:)``).
    var riding = false
    /// How much of the map's bottom a panel covers, when it isn't `insets.bottom` (riding: the ETA bar): the ⓘ sits
    /// just above it.
    var coveredBottom: CGFloat?
    /// The screen frame of the controls on the map's right edge (Ride: Map and Recenter; riding: the control stack):
    /// the ⓘ sits centred just above them, always on the right (Filippo, 14 Dec), instead of under them.
    var attributionAbove: CGRect?
    /// The rider moved the map (S1b: the Recenter button appears).
    var onUserPan: () -> Void = {}
    /// Routes tab: a tap on a listed route's line (its relation id).
    var onTapRoute: ((Int64) -> Void)?
    /// Ride map: a tapped POI, park or station, as a place to route to (``MapFeaturePlace``).
    var onTapFeature: ((Place) -> Void)?
    /// The camera settled after the rider moved the map: its centre and zoom (Routes: "Search routes in this area";
    /// Ride: offer the region there).
    var onRegionChange: ((LatLon, Double) -> Void)?

    /// How much of the screen's bottom a panel covers, from its top to the screen's bottom edge (the map's insets and
    /// ⓘ follow the panel as it grows or folds).
    static func covered(fromTop minY: CGFloat) -> CGFloat {
        max(0, UIScreen.main.bounds.height - minY)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let map = SizedMapView(frame: .zero)
        // The camera is worked out from the view's size: set it again once the view first has one (a riding map
        // opened at z≈5 and glided in, Filippo 7 Nov).
        map.onFirstSize = { [weak coordinator = context.coordinator] map in coordinator?.applyCamera(on: map, animated: false) }
        map.onResize = { [weak coordinator = context.coordinator] map in
            // After this layout pass: MapLibre lays its ornaments out in it.
            DispatchQueue.main.async { coordinator?.placeAttribution(on: map) }
        }
        // P8: map lines aren't focusable; route cards, hazard rows and route keys are their accessible twins.
        map.accessibilityElementsHidden = true
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.compassView.isHidden = true
        map.attributionButton.isHidden = !showsAttribution
        // Velix ink, not the system blue (a credit, not an action).
        map.attributionButton.tintColor = UIColor(Color.velix.ink2)
        // M10: the riding map draws at most 30 frames a second (MapLibre's low-power rate), for the battery; the rider chevron is SwiftUI and stays at 60. Other maps keep 60.
        if riding { map.preferredFramesPerSecond = .lowPower }
        context.coordinator.state = self
        #if DEBUG
        // `-map-fps 15`: the riding map's frame cap, for battery experiments.
        let args = ProcessInfo.processInfo.arguments
        if riding, let i = args.firstIndex(of: "-map-fps"), i + 1 < args.count, let fps = Int(args[i + 1]) {
            map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: fps)
        }
        Perf.startHeartbeat()
        #endif
        context.coordinator.applyDetail(on: map)
        context.coordinator.loadStyle(on: map)
        context.coordinator.applyCamera(on: map, animated: false)
        if onTapRoute != nil || onTapFeature != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
            // After the map's own double-tap zoom fails.
            for g in map.gestureRecognizers ?? [] where (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 { tap.require(toFail: g) }
            map.addGestureRecognizer(tap)
        }
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        #if DEBUG
        let t0 = CACurrentMediaTime()
        defer { Perf.add("update", CACurrentMediaTime() - t0) }
        #endif
        let old = c.state
        c.state = self
        if old?.riding != riding { c.applyDetail(on: map) }
        if old?.style != style || old?.mode != mode { c.loadStyle(on: map) } else { c.applyStyleState(on: map) }
        if old?.camera != camera || old?.insets != insets || old?.fit != fit { c.applyCamera(on: map, animated: old != nil) }
        else if old?.coveredBottom != coveredBottom || old?.attributionAbove != attributionAbove { c.placeAttribution(on: map) }
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate {
        var state: VelixMap?
        private var loaded = false

        func loadStyle(on map: MLNMapView) {
            guard let s = state else { return }
            loaded = false
            styleKey = nil
            shapes = [:]
            position = nil
            shown = nil
            glide = nil
            windows = [:]
            clearUntil = [:]
            do { map.styleURL = try VelixMapStyle.url(s.style, s.mode) } catch { print("VelixMap: \(error)") }
        }

        /// Riding: tiles far from the camera at lower zooms once pitched beyond 30°, and sooner (scale 1.5). MapLibre's
        /// own threshold is above the 50° 3D view, so it loaded and drew full-detail tiles out to the horizon (most of
        /// them under the banner), which dropped frames on the iPhone 11 at the start and after unlocking.
        func applyDetail(on map: MLNMapView) {
            guard state?.riding == true else { return }
            map.tileLodPitchThreshold = 30 * .pi / 180
            map.tileLodScale = 1.5
        }

        /// A fit asked for before the view had a size (a screen's first frame): applied again once the style loads.
        private var cameraPending = false

        func applyCamera(on map: MLNMapView, animated: Bool) {
            cameraPending = map.bounds.isEmpty
            if map.bounds.isEmpty {
                // No size yet: altitudes mean nothing, so place centre, zoom and heading directly (no fit, no pitch);
                // the first layout applies the full camera.
                if let c = state?.camera {
                    map.setCenter(CLLocationCoordinate2D(latitude: c.center.lat, longitude: c.center.lon), zoomLevel: c.zoom,
                                  direction: c.bearing, animated: false)
                }
                return
            }

            // Timed motions (riding) glide or cut; the standard one keeps MapLibre's flight.
            let motion = state?.motion ?? .standard
            let duration = motion == .standard ? nil : animated ? Self.duration(motion) : 0
            if let pts = state?.fit, pts.count > 1 {
                // The whole route inside what the sheets and bars leave free, with a margin all round, north up and
                // flat: worked out here (MapLibre's own bounds fit drifted under the sheet) and centred in the free
                // area via content insets. Every route overview fits this way (S3, the transit card, S4d, S6).
                let i = state?.insets ?? .zero
                let padding = UIEdgeInsets(top: i.top + Self.fitMargin, left: i.left + Self.fitMargin,
                                           bottom: i.bottom + Self.fitMargin, right: i.right + Self.fitMargin)
                guard let fit = Self.fitting(pts, in: map.bounds.size, padding: padding) else { return }
                map.contentInset = padding
                placeAttribution(on: map)
                let cam = MLNMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: fit.center.lat, longitude: fit.center.lon),
                                       altitude: Self.altitude(for: fit, from: map), pitch: 0, heading: 0)
                map.setCamera(cam, withDuration: duration ?? (animated && !Self.reduceMotion ? 0.35 : 0),
                              animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
                return
            }
            guard let c = state?.camera else { return }
            map.contentInset = Self.insets(state?.insets ?? .zero, anchor: c.anchor, anchorX: c.anchorX, size: map.bounds.size)
            placeAttribution(on: map)
            let center = CLLocationCoordinate2D(latitude: c.center.lat, longitude: c.center.lon)
            let cam = MLNMapCamera(lookingAtCenter: center, altitude: Self.altitude(for: c, from: map), pitch: c.pitch, heading: c.bearing)
            guard let duration else {
                // One flight to centre, zoom, tilt and heading together. (A centre animation followed by a camera built
                // from `map.camera`, the current camera, cancelled the move: Recenter only flattened the tilt, Filippo 2 Nov.)
                map.setCamera(cam, withDuration: animated && !Self.reduceMotion ? 0.45 : 0, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
                return
            }
            let timing = state?.motion == .track ? CAMediaTimingFunction(name: .linear) : CAMediaTimingFunction(name: .easeInEaseOut)
            map.setCamera(cam, withDuration: duration, animationTimingFunction: timing)
        }

        /// Free space kept around a fitted route.
        static let fitMargin: CGFloat = 40
        /// P8 Reduce Motion: Recenter and route fits jump instead of flying (riding's tracking moves stay).
        @MainActor static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

        /// Timed motions; nil for MapLibre's default flight.
        /// The ⓘ in the bottom-right corner of the map left free (above the sheet), whatever extra inset the fit or the
        /// camera anchor adds: MapLibre lays its ornaments out inside the content inset.
        func placeAttribution(on map: MLNMapView) {
            map.attributionButtonPosition = .bottomRight
            let free = state?.insets ?? .zero
            if let above = state?.attributionAbove, !above.isEmpty {
                // MapLibre lays ornaments out inside the map's safe area and content inset; the map fills the screen,
                // so the panel's screen frame is in the map's own coordinates.
                let size = map.attributionButton.bounds.size
                let right = map.bounds.width - map.safeAreaInsets.right - map.contentInset.right
                let bottom = map.bounds.height - map.safeAreaInsets.bottom - map.contentInset.bottom
                map.attributionButtonMargins = CGPoint(x: right - (above.midX + size.width / 2),
                                                       y: bottom - (above.minY - Self.attributionMargin))
                return
            }
            let bottom = state?.coveredBottom ?? free.bottom
            map.attributionButtonMargins = CGPoint(x: Self.attributionMargin - (map.contentInset.right - free.right),
                                                   y: Self.attributionMargin - (map.contentInset.bottom - bottom))
        }

        static let attributionMargin: CGFloat = 8

        static func duration(_ motion: MapCameraMotion) -> TimeInterval? {
            switch motion {
            case .standard: nil
            case let .viewMode(reduceMotion): reduceMotion ? 0 : VelixMotions.viewMode.durationMs / 1000
            // One fix interval (a fix a second, faster in debug time-scale): the glide ends as the next fix lands.
            case .track: 1 / AppClock.scale
            }
        }

        /// The north-up camera that shows `points` inside `size` less `padding` (Web Mercator, 512 pt world at z0).
        static func fitting(_ points: [LatLon], in size: CGSize, padding: UIEdgeInsets) -> MapCamera? {
            let w = Double(size.width - padding.left - padding.right), h = Double(size.height - padding.top - padding.bottom)
            guard w > 0, h > 0, !points.isEmpty else { return nil }
            func x(_ lon: Double) -> Double { (lon + 180) / 360 }
            func y(_ lat: Double) -> Double { let s = sin(lat * .pi / 180); return 0.5 - log((1 + s) / (1 - s)) / (4 * .pi) }
            let xs = points.map { x($0.lon) }, ys = points.map { y($0.lat) }
            let (x0, x1, y0, y1) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
            let span = max((x1 - x0) * 512 / w, (y1 - y0) * 512 / h, 512 / pow(2, 18) / 256)
            let my = (y0 + y1) / 2
            let lat = atan(sinh(.pi * (1 - 2 * my))) * 180 / .pi
            return MapCamera(center: LatLon(lat: lat, lon: (x0 + x1) / 2 * 360 - 180), zoom: min(18, max(0, log2(1 / span))))
        }

        /// Content insets that put the centre at `anchor` of the height and `anchorX` of the width (the rest of the
        /// insets kept).
        static func insets(_ base: UIEdgeInsets, anchor: Double, anchorX: Double = 0.5, size: CGSize) -> UIEdgeInsets {
            var i = base
            if anchor != 0.5, size.height > 0 {
                let shift = CGFloat(2 * anchor - 1) * size.height
                if shift > 0 { i.top += shift } else { i.bottom -= shift }
            }
            if anchorX != 0.5, size.width > 0 {
                let shift = CGFloat(2 * anchorX - 1) * size.width
                if shift > 0 { i.left += shift } else { i.right -= shift }
            }
            return i
        }

        /// The eye altitude for a zoom, scaled from the current camera: MapLibre's altitude halves per zoom level and
        /// goes with cos(pitch) and cos(latitude) (MLNAltitudeForZoomLevel).
        static func altitude(for c: MapCamera, from map: MLNMapView) -> CLLocationDistance {
            let now = map.camera
            let rad = { (d: Double) in d * .pi / 180 }
            let zoom = pow(2, map.zoomLevel - c.zoom)
            let pitch = cos(rad(c.pitch)) / max(0.1, cos(rad(now.pitch)))
            let lat = cos(rad(c.center.lat)) / max(0.1, cos(rad(now.centerCoordinate.latitude)))
            return now.altitude * zoom * pitch * lat
        }

        nonisolated func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            MainActor.assumeIsolated {
                loaded = true
                if let style = mapView.style { VelixMapStyle.localize(style) }
                tilted = nil
                applyBuildingMode(on: mapView)
                applyStyleState(on: mapView)
                if cameraPending { applyCamera(on: mapView, animated: false) }
            }
        }

        nonisolated func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            let byGesture = !reason.intersection([.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut,
                                                  .gestureOneFingerZoom, .gestureTilt]).isEmpty
            guard byGesture else { return }
            MainActor.assumeIsolated { state?.onUserPan(); movedByUser = true }
        }

        private var movedByUser = false

        /// Flat or tilted, as last applied to the building layers (nil: not yet, for this style).
        private var tilted: Bool?

        /// Buildings extruded only while the map is tilted, whoever tilts it (riding in 3D, or two fingers): flat, they
        /// are roofs with the outline on their edge (Filippo, 22 Nov). Reads the map's own pitch, so gestures count too;
        /// touches the style only when flat ↔ tilted flips.
        func applyBuildingMode(on map: MLNMapView) {
            guard loaded, let style = map.style else { return }
            let now = VelixMapStyle.isTilted(pitch: map.camera.pitch)
            guard now != tilted else { return }
            tilted = now
            for (id, on) in VelixMapStyle.buildingVisibility(tilted: now, layerIDs: style.layers.map(\.identifier)) {
                style.layer(withIdentifier: id)?.isVisible = on
            }
        }

        nonisolated func mapViewRegionIsChanging(_ mapView: MLNMapView) {
            MainActor.assumeIsolated { applyBuildingMode(on: mapView) }
        }

        nonisolated func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            MainActor.assumeIsolated {
                applyBuildingMode(on: mapView)
                guard movedByUser else { return }
                movedByUser = false
                let c = mapView.centerCoordinate
                state?.onRegionChange?(LatLon(lat: c.latitude, lon: c.longitude), mapView.zoomLevel)
            }
        }

        /// The listed route nearest the tap, within a finger's width; else the POI or station there.
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map = g.view as? MLNMapView else { return }
            let p = g.location(in: map)
            let rect = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)
            if let onTap = state?.onTapRoute {
                let ids: Set<String> = ["route-list", "route-focus", "route-list-grey"]
                let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ids).compactMap { ($0.attribute(forKey: "id") as? NSNumber)?.int64Value }
                if let id = hit.first { return onTap(id) }
            }
            guard let onTapFeature = state?.onTapFeature else { return }
            let present = Set(map.style?.layers.map(\.identifier) ?? [])
            let ids = MapFeaturePlace.layers.intersection(present)
            guard !ids.isEmpty else { return }
            // The nearest named feature to the finger.
            let places: [(Place, CGFloat)] = map.visibleFeatures(in: rect, styleLayerIdentifiers: ids).compactMap { f in
                var a = f.attributes
                if a["id"] == nil, let id = f.identifier as? NSNumber { a["id"] = id }
                let c = f.coordinate
                let at = map.convert(c, toPointTo: map)
                guard let place = MapFeaturePlace.place(attributes: a, at: LatLon(lat: c.latitude, lon: c.longitude)) else { return nil }
                return (place, hypot(at.x - p.x, at.y - p.y))
            }
            if let nearest = places.min(by: { $0.1 < $1.1 }) { onTapFeature(nearest.0) }
        }

        // Every build: the ride log's fps and the launch's first map frame (PerfLog); `-map-perf` in DEBUG.
        nonisolated func mapViewWillStartRenderingFrame(_ mapView: MLNMapView) {
            MainActor.assumeIsolated { MapFrames.willRender() }
        }

        nonisolated func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
            MainActor.assumeIsolated { MapFrames.didRender(fullyRendered: fullyRendered) }
        }

        nonisolated func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? {
            MainActor.assumeIsolated {
                #if DEBUG
                Perf.add("img:" + imageName.prefix(4), 0)
                #endif
                return MapImages.image(named: imageName)
            }
        }

        /// What was last handed to the style, so an update that changes nothing costs nothing: re-setting a source
        /// makes MapLibre re-place every symbol on it, which shows as dropped frames while riding (once a fix).
        private var styleKey: String?
        private var shapes: [String: Data] = [:]

        func applyStyleState(on map: MLNMapView) {
            guard loaded, let s = state, let style = map.style else { return }
            let key = "\(s.bikeLanes)|\(s.transitLines)|\(s.route == nil)|\(s.riding)|\(s.camera.pitch > 0)"
            if key != styleKey {
                styleKey = key
                let ids = style.layers.map(\.identifier)
                for (id, on) in VelixMapStyle.visibility(bikeLanes: s.bikeLanes, transitLines: s.transitLines, layerIDs: ids) {
                    style.layer(withIdentifier: id)?.isVisible = on
                }
                // Buildings stay opaque while riding too (Filippo, 22 Nov; 30 Oct–22 Nov they were 85 % in 3D).
                // Riding: only the bike POIs, without names (see tools/stylegen: the full POI layers cost 3 fps).
                for l in style.layers where l.identifier.hasPrefix("poi-t") { l.isVisible = !s.riding }   // the POI tiers
                style.layer(withIdentifier: "poi-riding")?.isVisible = s.riding
                // P3: train & metro at 60 % while a route is shown.
                for id in ids where id.hasPrefix("overlay-train") || id.hasPrefix("overlay-metro") {
                    (style.layer(withIdentifier: id) as? MLNLineStyleLayer)?.lineOpacity = NSExpression(forConstantValue: s.route == nil ? 1 : 0.6)
                }
            }
            MapImages.avoidedTexts = Dictionary(uniqueKeysWithValues: (s.route?.avoided ?? []).map { ($0.id, $0.reason) })
            if let street = s.route?.street { MapImages.streetTexts[street.id] = (street.name, street.side) }
            let r = s.route
            setShape("velix-route", r?.routeGeoJSON(), in: style)
            setTravelled(r, in: map)
            setShape("velix-hazards", r?.hazardsGeoJSON(), in: style)
            var markers = r ?? MapRouteModel(best: [])
            if markers.puck == nil, let user = s.userLocation { markers.puck = user; markers.heading = s.userHeading ?? 0 }
            setShape("velix-markers", markers.markersGeoJSON(), in: style)
            #if DEBUG
            // `-map-lite a,b`: hide layers whose id starts with any of these (performance experiments). Last, so the switches above don't show them again.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-map-lite"), i + 1 < args.count {
                let prefixes = args[i + 1].split(separator: ",").map(String.init)
                for l in style.layers where prefixes.contains(where: { l.identifier.hasPrefix($0) }) { l.isVisible = false }
            }
            if args.contains("-map-poi-notext") {
                for l in style.layers where l.identifier.hasPrefix("poi-t") { (l as? MLNSymbolStyleLayer)?.text = nil }
            }
            #endif
        }

        /// The rider's position along the route, as last handed over and as drawn now (it glides between fixes).
        private var position: Double?
        private var shown: Double?
        private var glide: (from: Double, to: Double, start: CFTimeInterval)?
        /// Per slot (0, 1): the stretch it draws, and until when a new one stays clear (its shape is uploaded with the
        /// route but drawn a few frames later; its fade is a paint change, applied at once).
        private var windows: [Int: (start: Double, length: Double)] = [:]
        private var clearUntil: [Int: CFTimeInterval] = [:]
        private var link: CADisplayLink?
        private weak var map: MLNMapView?

        /// How long a new stretch waits before it shows: the old one, in the other slot, covers the next 200 m meanwhile.
        static let newStretchDelay: CFTimeInterval = 0.5

        /// Fades the ridden part of the near stretches: a step on line-progress, clear before the rider and the layer's
        /// own colour after. A paint change only, so it follows the rider without re-uploading the route. While tracking
        /// the rider's position glides to each new fix over the camera's step, so the cut stays under the rider.
        private func setTravelled(_ route: MapRouteModel?, in map: MLNMapView) {
            self.map = map
            let now = CACurrentMediaTime()
            var changed = false
            for slot in 0 ... 1 {
                let w = route?.nearWindows.first { $0.slot == slot }.map { (start: $0.start, length: $0.length) }
                if w?.start != windows[slot]?.start || w?.length != windows[slot]?.length {
                    // A stretch replacing another stays clear until its shape is on screen; the first one shows at once.
                    if w != nil, windows[slot] != nil || windows[1 - slot] != nil { clearUntil[slot] = now + Self.newStretchDelay }
                    windows[slot] = w
                    changed = true
                }
            }
            let target = route?.position
            guard target != position || changed else { return }
            position = target
            if let target, let from = shown, state?.motion == .track, target > from, target - from < 40 {
                glide = (from, target, now)
            } else {
                glide = nil
                drawTravelled(target)
            }
            if link == nil, glide != nil || !clearUntil.isEmpty {
                let l = CADisplayLink(target: self, selector: #selector(stepGlide))
                // 20 steps a second (M10, was up to 30): at 5 m/s a step moves the cut 0.25 m, under a pixel at riding zooms.
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
                l.add(to: .main, forMode: .common)
                link = l
            }
        }

        @objc private func stepGlide() {
            guard glide != nil || !clearUntil.isEmpty else { link?.invalidate(); link = nil; return }
            if let g = glide {
                let t = min(1, (CACurrentMediaTime() - g.start) / (Self.duration(.track) ?? 1))
                drawTravelled(g.from + (g.to - g.from) * t)
                if t >= 1 { glide = nil }
            } else {
                drawTravelled(shown)
            }
        }

        static let nearLayers = [["route-best-near-halo", "route-best-near-casing", "route-best-near"],
                                 ["route-best-near-b-halo", "route-best-near-b-casing", "route-best-near-b"]]

        private func drawTravelled(_ position: Double?) {
            #if DEBUG
            let t0 = CACurrentMediaTime()
            defer { Perf.add("fade", CACurrentMediaTime() - t0) }
            #endif
            shown = position
            guard let style = map?.style else { return }
            let now = CACurrentMediaTime()
            for (slot, ids) in Self.nearLayers.enumerated() {
                if let until = clearUntil[slot], now >= until { clearUntil[slot] = nil }
                let w = windows[slot]
                let clear = clearUntil[slot] != nil || w == nil
                for id in ids {
                    guard let layer = style.layer(withIdentifier: id) as? MLNLineStyleLayer else { continue }
                    // No stretch in this slot, or a new one not drawn yet: clear (a removed shape lingers a few frames too).
                    guard let w, let position, !clear, let color = layer.lineColor.constantValue as? UIColor else {
                        layer.lineGradient = NSExpression(forConstantValue: UIColor.clear)
                        continue
                    }
                    let share = (position - w.start) / max(1, w.length)
                    let at = NSNumber(value: min(max(share, 0.0001), 0.9999))
                    layer.lineGradient = NSExpression(format: "mgl_step:from:stops:($lineProgress, %@, %@)", UIColor.clear, [at: color])
                }
            }
        }

        private func setShape(_ id: String, _ data: Data?, in style: MLNStyle) {
            guard let source = style.source(withIdentifier: id) as? MLNShapeSource else { return }
            let empty = Data(#"{"type":"FeatureCollection","features":[]}"#.utf8)
            let data = data ?? empty
            guard shapes[id] != data else { return }
            shapes[id] = data
            source.shape = try? MLNShape(data: data, encoding: String.Encoding.utf8.rawValue)
        }
    }
}

/// An MLNMapView that reports the first time it has a size (``VelixMap`` sets its camera then).
final class SizedMapView: MLNMapView {
    var onFirstSize: ((MLNMapView) -> Void)?
    /// A new size (the riding screen turned): the ⓘ placed against panels is worked out again.
    var onResize: ((MLNMapView) -> Void)?
    private var lastSize: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize, !bounds.isEmpty {
            lastSize = bounds.size
            onResize?(self)
        }
        guard !bounds.isEmpty, let first = onFirstSize else { return }
        onFirstSize = nil
        first(self)
    }
}

#if DEBUG
/// `-map-perf`: once a second, frames the map drew and main-thread time in updates and fade steps (console).
@MainActor
enum Perf {
    static let on = ProcessInfo.processInfo.arguments.contains("-map-perf")
    private static var counts: [String: (n: Int, t: Double)] = [:]
    private static var since = CACurrentMediaTime()
    /// A 60 Hz heartbeat: fewer ticks than 60 a second means the main thread was busy.
    private static var beat: CADisplayLink?
    private final class Beat: NSObject { @objc func tick() { MainActor.assumeIsolated { Perf.add("main", 0) } } }
    private static let beatTarget = Beat()
    static func startHeartbeat() {
        guard on, beat == nil else { return }
        let l = CADisplayLink(target: beatTarget, selector: #selector(Beat.tick))
        l.add(to: .main, forMode: .common)
        beat = l
    }

    static func add(_ key: String, _ t: Double) {
        guard on else { return }
        let c = counts[key] ?? (0, 0)
        counts[key] = (c.n + 1, c.t + t)
        let now = CACurrentMediaTime()
        guard now - since >= 1 else { return }
        print("PERF " + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.n)× \(Int($0.value.t * 1000)) ms" }.joined(separator: " · "))
        counts = [:]
        since = now
    }
}
#endif
