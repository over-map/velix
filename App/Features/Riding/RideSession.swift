import ActivityKit
import Combine
import CoreLocation
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
import Foundation
import Observation
import UIKit

/// A ride on the route chosen in S3 (tap 2 of the commute). Ferrostar follows the planned route as is and advances
/// the steps; the app decides when to reroute (``ReroutePolicy``), plans reroutes with the ride's rules
/// (``PlannedRouteProvider``), tracks the next hazard and its alert, ends the ride at the door and keeps the Live
/// Activity and the ride log up to date. The P5 screen (M7b) reads everything from here.
@MainActor
@Observable
final class RideSession {
    enum Failure: Error { case badRoute }

    private(set) var destination: Place
    let rules: RuleSet
    private(set) var choice: RideChoice

    private(set) var navigationState: NavigationState?
    private(set) var option: RouteOption
    private(set) var track: RouteTrack
    private(set) var nextHazard: HazardTracker.Next?
    private(set) var gps: GPSQuality = .good
    /// Roads Best leaves out (S4f: tagged near the rider).
    private(set) var avoided: [AvoidedRoad]
    /// The last accepted fix, and the course to point the map along (GPS course when moving, else the route's).
    private(set) var here: LatLon?
    private(set) var course: Double = 0
    private(set) var policy = ReroutePolicy()
    private(set) var ended = false
    /// Set when the ride ended at the destination (S6 opens), not by End.
    private(set) var arrived = false
    var onEnd: (RideSession) -> Void = { _ in }

    // MARK: Legs (bike + transit, M8c)

    /// When set, reaching the destination ends this leg instead of the ride (the station of a bike + transit trip):
    /// navigation stops, the location, the log, the voice and the Live Activity go on.
    var onLegEnd: (() -> Void)?
    /// Between legs (on the train).
    private(set) var betweenLegs = false
    /// Every accepted fix, after the session has taken it (the transit coordinator's late check, the train stage).
    var onFixed: (CLLocation) -> Void = { _ in }
    /// Every accepted fix, for the app's own location, which pauses its GPS during a ride (M10: one GPS at a time).
    var onLocation: (CLLocation) -> Void = { _ in }
    /// Adds the transit stage to the Live Activity (P6 L3, D6, D7).
    var decorateActivity: ((inout RideActivityAttributes.ContentState) -> Void)?
    /// When the current leg started, on the app clock (the late check measures the rider's pace).
    private(set) var legStarted = AppClock.now

    let voice = RideVoice()
    private let haptics = RideHaptics()
    private var tracker: HazardTracker
    private let location = RideLocationProvider()
    private let coordinator = RideCoordinator()
    private let provider: PlannedRouteProvider
    private(set) var core: FerrostarCore?
    private(set) var log: RideLog?
    /// The ride as GPX, written when it ends (S6 Share GPX).
    private(set) var gpx: URL?
    private var cancellables = Set<AnyCancellable>()
    /// The map along the route, fetched for stretches without signal (``MapPrefetch``); again after a reroute.
    private var prefetch: Task<Void, Never>?
    private var activity: Activity<RideActivityAttributes>?
    private var lastActivityPosition = -Double.infinity
    private var lastActivityKey = ""
    /// Wakes already sent (a hazard or a turn lights the screen once).
    private var alertedWakes = Set<String>()
    // The M7 review in the log: reroute timing, the back-off, the minute's health and Live Activity updates.
    private var rerouteAsked: Date?
    private var lastHeldLogged = Date.distantPast
    /// Each step's end along the route being ridden (``StepSync``).
    private var stepEnds: [Double] = []
    private var fixesThisMinute = 0
    /// The process CPU time and the clock at the last health line.
    private var lastCPU = (cpu: RideSession.cpuSeconds(), at: CACurrentMediaTime())
    private var activityUpdates = 0
    private var healthTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// Within this of the destination the screen shows "Arriving" (S4i).
    static let arrivingWithin = 150.0
    /// The ride ends by itself this close to the destination, after most of the route (Ferrostar's arrival step
    /// alone can miss the door when the last step is short).
    nonisolated static let arrivedWithin = 30.0
    nonisolated static let arrivedAfterShare = 0.8
    /// The Live Activity updates every this many metres (P5 L1 "Updates every 10 m"), or at once on a change.
    static let activityStep = 10.0

    init(destination: Place, option: RouteOption, avoided: [AvoidedRoad] = [], rules: RuleSet, choice: RideChoice,
         planner: RoutePlanner?, follow vias: [LatLon]? = nil) {
        self.destination = destination
        self.option = option
        self.avoided = choice == .best ? avoided : []
        self.rules = rules
        self.choice = choice
        track = RouteTrack(shape: option.analysis.shape)
        tracker = HazardTracker(hazards: option.analysis.hazards)
        if let planner {
            provider = PlannedRouteProvider(planner: planner, rules: rules, choice: choice)
            if let vias {
                provider.follow = (vias, { from, ahead, to, heading in
                    try await planner.follow(from: from, through: ahead, to: to, heading: heading, rules: rules)
                })
            }
        } else {
            provider = PlannedRouteProvider(choice: choice) { _, _, _ in .noRoute }
        }
    }

    /// The planned option as a Ferrostar route (Valhalla's OSRM response, polyline6).
    nonisolated static func route(from option: RouteOption) throws -> Route {
        let parser = createOsrmResponseParser(polylinePrecision: 6)
        guard let route = try parser.parseResponse(response: Data(option.osrmJSON.utf8)).first else { throw Failure.badRoute }
        return route
    }

    static let navigationConfig = SwiftNavigationControllerConfig(
        waypointAdvance: .waypointWithinRange(30),
        stepAdvanceCondition: stepAdvanceDistanceEntryAndExit(distanceToEndOfStep: 20, distanceAfterEndOfStep: 5, minimumHorizontalAccuracy: 25),
        arrivalStepAdvanceCondition: stepAdvanceDistanceToEndOfStep(distance: 10, minimumHorizontalAccuracy: 25),
        routeDeviationTracking: .staticThreshold(minimumHorizontalAccuracy: 25, maxAcceptableDeviation: 30),
        snappedLocationCourseFiltering: .snapToRoute
    )

    func start() throws {
        let route = try Self.route(from: option)
        let core = FerrostarCore(customRouteProvider: provider, locationProvider: location,
                                 navigationControllerConfig: Self.navigationConfig, spokenInstructionObserver: voice.turns)
        // The app's policy decides when to reroute: Ferrostar asks on every off-route fix, standing still included.
        core.minimumTimeBeforeRecalculation = 1
        core.minimumMovementBeforeRecalculation = 0
        coordinator.session = self
        core.delegate = coordinator
        provider.onFailure = { [weak self] in Task { @MainActor in self?.rerouteFailed("planner: no route") } }
        let log = RideLog(started: AppClock.now)
        log.event(.start(destination: destination.name, meters: option.meters, type: rules.rideType, context: Self.context(voice: voice.mode)))
        self.log = log
        location.onFix = { [weak self] fix, quality in
            MainActor.assumeIsolated { self?.fix(fix, quality: quality) }
        }
        core.$state.receive(on: DispatchQueue.main).sink { [weak self] state in
            self?.stateChanged(state)
        }.store(in: &cancellables)
        voice.onEvent = { [weak self] phase, text in self?.logVoice(phase, text) }
        voice.start()
        logRoute(steps: route.steps.count)
        startHealthLog()
        #if DEBUG
        if RideLocationProvider.simulates { location.simulate(track.shape) }
        #endif
        location.startUpdating()
        try core.startNavigation(route: route)
        stepEnds = Self.stepEnds(route)
        self.core = core
        prefetch = MapPrefetch.warm(track.shape)
        UIApplication.shared.isIdleTimerDisabled = true
        startActivity()
    }

    /// End (the End button, or at the door).
    func end(arrived: Bool = false) {
        guard !ended else { return }
        ended = true
        self.arrived = arrived
        log?.event(.end(arrived ? "arrived" : "ended"))
        stopHealthLog()
        log?.close()
        gpx = try? log?.gpx(name: "Velix · \(destination.name)")
        core?.stopNavigation()
        core = nil
        prefetch?.cancel()
        cancellables.removeAll()
        location.stopUpdating()
        voice.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        activity = nil
        Task {
            for a in Activity<RideActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
        }
        onEnd(self)
    }

    // MARK: Progress, hazards, arrival

    var isRerouting: Bool { policy.isOffRoute || navigationState?.isCalculatingNewRoute == true }
    var isArriving: Bool { track.remaining <= Self.arrivingWithin }
    var stats: RideStats { log?.stats ?? RideStats() }

    private func fix(_ fix: CLLocation, quality: GPSQuality) {
        if quality != gps {
            gps = quality
            log?.event(.gps(quality == .weak ? "weak" : "good"))
        }
        log?.fix(fix, ridden: !betweenLegs)
        fixesThisMinute += 1
        onLocation(fix)
        let here = LatLon(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)
        self.here = here
        if betweenLegs {
            course = fix.course >= 0 ? fix.course : course
            onFixed(fix)
            updateActivity()
            return
        }
        track.update(here)
        course = Self.course(fix: fix, track: track)
        nextHazard = tracker.next(at: track.position, gps: gps)
        if let h = tracker.alert(at: track.position, gps: gps) {
            haptics.hazard()
            voice.speakHazard(HazardPrompt.voice(h))
            log?.event(.hazard(type: h.type.rawValue, distance: max(0, h.distanceAlong - track.position), at: here, speed: fix.speed,
                               gps: gps == .weak ? "weak" : "good", spoken: voice.mode.speaksHazards))
        }
        if Self.hasArrived(remaining: track.remaining, position: track.position, length: track.length,
                           toDestination: Geo.distance(here, destination.location)) {
            arrive()
            return
        }
        onFixed(fix)
        updateActivity()
    }

    /// At the destination: the ride ends (S6), or the leg (bike + transit).
    private func arrive() {
        guard let legEnd = onLegEnd else { return end(arrived: true) }
        guard !betweenLegs else { return }
        betweenLegs = true
        core?.stopNavigation()
        navigationState = nil
        log?.event(.end("leg"))
        lastActivityKey = ""
        legEnd()
    }

    /// The next leg (bike + transit stage 3): a new destination and route in the same ride.
    func rideLeg(_ next: RouteOption, to place: Place, choice: RideChoice = .best) throws {
        guard let core else { return }
        destination = place
        avoided = []
        try startRoute(next, choice: choice, on: core)
        betweenLegs = false
        legStarted = AppClock.now
        log?.event(.start(destination: place.name, meters: next.meters, type: rules.rideType))
        logRoute(steps: nil)
    }

    /// Swap the route of this leg (late: Fastest; time again: back to Best).
    func switchRoute(to next: RouteOption, choice: RideChoice) {
        guard let core, !betweenLegs else { return }
        try? startRoute(next, choice: choice, on: core)
        log?.event(.reroute(choice == .fastest ? "fastest" : "best", meters: next.meters))
        logRoute(steps: nil)
    }

    private func startRoute(_ next: RouteOption, choice: RideChoice, on core: FerrostarCore) throws {
        let route = try Self.route(from: next)
        try core.startNavigation(route: route)
        stepEnds = Self.stepEnds(route)
        option = next
        self.choice = choice
        provider.choice = choice
        track = RouteTrack(shape: next.analysis.shape)
        if let here { track.update(here) }
        prefetch?.cancel()
        prefetch = MapPrefetch.warm(next.analysis.shape)
        tracker = HazardTracker(hazards: next.analysis.hazards, alerted: tracker.alerted)
        lastActivityKey = ""
        #if DEBUG
        if RideLocationProvider.simulates { location.simulate(track.shape, from: track.position) }
        #endif
        updateActivity()
    }

    /// The stop is coming (bike + transit): the two taps and the voice, in every voice mode but mute.
    func buzz(_ voice: String) {
        haptics.hazard()
        self.voice.speakHazard(voice)
    }

    #if DEBUG
    /// `-simulate-ride` on the train: along the stops at timetable pace, from the departure.
    func simulateTrain(_ line: [LatLon], departs: Date, arrives: Date) {
        location.simulate(line, departs: departs, arrives: arrives)
    }
    #endif

    /// Heading up: the GPS course while moving (≥ 2 m/s, like ``LocationService/travelHeading``), else the route's
    /// direction at the rider, so the map doesn't spin at a light.
    static func course(fix: CLLocation, track: RouteTrack) -> Double {
        if fix.speed >= 2, fix.course >= 0 { return fix.course }
        return Geo.bearing(track.point(at: track.position), track.point(at: track.position + 15))
    }

    /// Each step's end along the route, for ``StepSync``.
    nonisolated static func stepEnds(_ route: Route) -> [Double] {
        StepSync.ends(of: route.steps.map { $0.geometry.map { LatLon(lat: $0.lat, lon: $0.lng) } })
    }

    /// What the S4 screen shows now.
    func screen(chevron: Bool, now: Date = Date()) -> RideScreenState {
        var turn = RideTurn(navigationState)
        if let n = navigationState?.remainingSteps?.count, stepEnds.indices.contains(stepEnds.count - n) {
            turn?.along = stepEnds[stepEnds.count - n]
        }
        return RideScreenState(.init(turn: turn, option: option, track: track, next: nextHazard, gps: gps,
                              rerouting: isRerouting, cannotFindRoute: policy.cannotFindRoute, arriving: isArriving,
                              destination: destination, avoided: avoided, rider: here.map { track.rider($0) },
                              heading: course, chevron: chevron, now: now))
    }

    /// At the door: close to the destination after most of the route, or at the end of the route line.
    nonisolated static func hasArrived(remaining: Double, position: Double, length: Double, toDestination: Double) -> Bool {
        guard length > 0 else { return toDestination <= arrivedWithin }
        return position >= arrivedAfterShare * length && (toDestination <= arrivedWithin || remaining <= 5)
    }

    private func stateChanged(_ state: NavigationState?) {
        navigationState = state
        if case let .navigating(_, _, _, remaining, _, _, _, deviation, _, _, _) = state?.tripState {
            let off: Bool = if case .deviation(.completelyOffRoute) = deviation { true } else { false }
            policy.fix(offRoute: off, at: Date())
            // On a later step of the route (no reroute): bring Ferrostar's step to the rider, one step per update.
            if case .deviation(.offStepOnRoute) = deviation, let core {
                let current = stepEnds.count - remaining.count
                if StepSync.shouldAdvance(position: track.position, offset: track.offset, ends: stepEnds, current: current) {
                    log?.event(.reroute("step", meters: track.position, at: here))
                    core.advanceToNextStep()
                }
            }
        }
        if case .complete = state?.tripState { arrive() }
    }

    // MARK: Rerouting (``RideCoordinator``)

    /// Ferrostar asks whether to reroute (on the main thread, every off-route fix).
    func rerouteRequested() -> Bool {
        let now = Date()
        guard policy.shouldReroute(at: now) else {
            if now.timeIntervalSince(lastHeldLogged) >= 60 {
                lastHeldLogged = now
                log?.event(.reroute("held", at: here))
            }
            return false
        }
        policy.requested(at: now)
        log?.event(.reroute("requested", ms: rerouteAsked.map { now.timeIntervalSince($0) * 1000 }, at: here))
        rerouteAsked = now
        return true
    }

    /// New routes from ``PlannedRouteProvider``: ride the first, with the option's analysis for hazards and the map.
    func rerouted(_ routes: [Route]) {
        guard let route = routes.first, let core, let planned = provider.lastOption else {
            rerouteFailed(routes.isEmpty ? "no route" : "no option")
            return
        }
        do {
            try core.startNavigation(route: route)
            stepEnds = Self.stepEnds(route)
            option = planned
            avoided = provider.lastAvoided
            track = RouteTrack(shape: planned.analysis.shape)
            if let here { track.update(here) }
            prefetch?.cancel()
            prefetch = MapPrefetch.warm(planned.analysis.shape)
            tracker = HazardTracker(hazards: planned.analysis.hazards, alerted: tracker.alerted)
            policy.succeeded(at: Date())
            log?.event(.reroute("accepted", ms: rerouteAsked.map { Date().timeIntervalSince($0) * 1000 }, meters: planned.meters))
            logRoute(steps: route.steps.count)
            lastActivityKey = ""
            updateActivity()
        } catch {
            rerouteFailed("start failed: \(error)")
        }
    }

    private func rerouteFailed(_ reason: String = "engine") {
        policy.failed(at: Date())
        log?.event(.reroute("failed", ms: rerouteAsked.map { Date().timeIntervalSince($0) * 1000 }, reason: reason, at: here))
    }

    // MARK: The ride log for the M7 review

    /// The setting at the start: app build, simulated or not, voice, battery.
    static func context(voice: VoiceMode) -> RideLog.Context {
        let info = Bundle.main.infoDictionary
        UIDevice.current.isBatteryMonitoringEnabled = true
        let state = UIDevice.current.batteryState
        return RideLog.Context(app: "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
                               simulated: isSimulated, voice: voice.rawValue, view: "2D",
                               battery: Double(UIDevice.current.batteryLevel), charging: state == .charging || state == .full,
                               lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// A simulated ride (debug: `-simulate-ride`, `-fake-location`): kept out of the history and the M7 review.
    static var isSimulated: Bool {
        #if DEBUG
        RideLocationProvider.simulates || LocationService.fakeLocation != nil
        #else
        false
        #endif
    }

    /// The route from here and the hazards on it that alert (`HazardType.onRoute`: none since 29 Oct).
    private func logRoute(steps: Int?) {
        let planned = tracker.hazards.filter { $0.distanceAlong >= track.position }
            .map { RideLog.Planned(type: $0.type.rawValue, along: $0.distanceAlong, at: track.point(at: $0.distanceAlong)) }
        log?.event(.route(meters: option.meters, maneuvers: steps ?? -1, hazards: planned))
    }

    /// The view changed (RidingView: 2D, 3D, north).
    func noteView(_ name: String) { view = name; log?.event(.app("view \(name)")) }
    /// The riding view for the health line (RideCamera starts in 2D follow).
    private var view = "twoD"

    private func logVoice(_ phase: String, _ text: String) {
        let app = UIApplication.shared
        log?.event(.voice(phase, text: text, locked: !app.isProtectedDataAvailable, background: app.applicationState != .active))
    }

    /// The app's lifecycle and, once a minute, battery, heat, memory, fixes and Live Activity updates.
    private func startHealthLog() {
        let nc = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "active"), (UIApplication.didEnterBackgroundNotification, "background"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "locked"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "unlocked"),
            (UIApplication.willTerminateNotification, "terminate"), (UIApplication.didReceiveMemoryWarningNotification, "memoryWarning"),
        ]
        observers = events.map { name, label in
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.log?.event(.app(label))
                    if label == "terminate" { self?.log?.close() }
                }
            }
        }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.logHealth() } }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
        logHealth()
    }

    private func stopHealthLog() {
        logHealth()
        healthTimer?.invalidate()
        healthTimer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func logHealth() {
        let d = UIDevice.current, state = d.batteryState
        let thermal = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        let frames = MapFrames.take()
        let cpuNow = Self.cpuSeconds(), now = CACurrentMediaTime()
        let cpu = now > lastCPU.at ? (cpuNow - lastCPU.cpu) / (now - lastCPU.at) * 100 : -1
        lastCPU = (cpuNow, now)
        log?.event(.health(battery: Double(d.batteryLevel), charging: state == .charging || state == .full, thermal: thermal,
                           memoryMB: Self.memoryMB(), fixes: fixesThisMinute, fps: frames.fps, slowFrames: frames.slow, cpu: cpu,
                           brightness: Self.brightness(), view: view))
        if activity != nil { log?.event(.activity("updates", count: activityUpdates)) }
        fixesThisMinute = 0
        activityUpdates = 0
    }

    /// The screen's brightness (0–1), -1 without a window scene.
    private static func brightness() -> Double {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene.map { Double($0.screen.brightness) } ?? -1
    }

    /// The app's memory footprint (what iOS counts against it).
    /// User and system CPU seconds of the whole process, all threads (MapLibre's render thread included).
    nonisolated static func cpuSeconds() -> Double {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    nonisolated static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    // MARK: Live Activity (P5 L1–L2, D1–D5; M7c redesigns it)

    private func startActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { log?.event(.activity("unavailable")); return }
        let state = Self.content(nil, destination: destination, fallbackMeters: option.meters)
        do {
            activity = try Activity.request(attributes: RideActivityAttributes(), content: .init(state: state, staleDate: nil))
            log?.event(.activity("started"))
        } catch {
            log?.event(.activity("failed: \(error.localizedDescription)"))
        }
    }

    /// Every `activityStep` metres, or at once when the maneuver, the street or the hazard changes.
    func updateActivity() {
        guard activity != nil else { return }
        if betweenLegs {
            var state = Self.content(nil, destination: destination, fallbackMeters: 0)
            decorateActivity?(&state)
            let key = "train|\(state.train?.minutes ?? "")|\(state.notice?.title ?? "")"
            guard key != lastActivityKey else { return }
            lastActivityKey = key
            activityUpdates += 1
            Task { for a in Activity<RideActivityAttributes>.activities { await a.update(.init(state: state, staleDate: nil)) } }
            return
        }
        guard let nav = navigationState else { return }
        var state = Self.content(nav, destination: destination, fallbackMeters: 0)
        decorateActivity?(&state)
        if let n = nextHazard {
            Self.addHazard(n, to: &state)
        }
        // With the phone locked the screen goes dark after a few seconds: light it up for a close hazard and a turn
        // coming (the alert carries a silent sound; the voice and the haptic already speak).
        let wake = UIApplication.shared.applicationState == .active ? nil
            : Self.wake(state, hazard: nextHazard, toTurn: nav.currentProgress?.distanceToNextManeuver, step: nav.remainingSteps?.count)
        let alert = wake.flatMap { alertedWakes.contains($0.key) ? nil : $0 }
        if let alert { alertedWakes.insert(alert.key) }
        let key = "\(state.maneuver)|\(state.street)|\(state.hazard?.title ?? "")|\(state.nextHazard?.glyph.rawValue ?? "")|\(state.notice?.title ?? "")|\(state.spare ?? "")"
        guard alert != nil || key != lastActivityKey || abs(track.position - lastActivityPosition) >= Self.activityStep else { return }
        lastActivityKey = key
        lastActivityPosition = track.position
        let config = alert.map {
            AlertConfiguration(title: LocalizedStringResource(stringLiteral: $0.title), body: LocalizedStringResource(stringLiteral: $0.body),
                               sound: .named(Self.silentSound))
        }
        activityUpdates += 1
        Task {
            for a in Activity<RideActivityAttributes>.activities {
                await a.update(.init(state: state, staleDate: nil), alertConfiguration: config)
            }
        }
    }

    /// A reason to light up the locked screen, once each.
    struct Wake: Equatable {
        var key: String
        var title: String
        var body: String
    }

    static let silentSound = "velix-silent.caf"
    /// A turn wakes the screen this far before it (P8: turns re-announced at 100 m).
    static let wakeBeforeTurn = 100.0

    /// A hazard under 50 m (P5 L2), else a turn within 100 m; not "straight on".
    static func wake(_ state: RideActivityAttributes.ContentState, hazard: HazardTracker.Next?, toTurn: Double?, step: Int?) -> Wake? {
        if let h = state.hazard, let n = hazard {
            return Wake(key: "hazard-\(HazardTracker.key(n.hazard))", title: h.title, body: "\(h.advice) · \(h.distance)")
        }
        guard let d = toTurn, d <= wakeBeforeTurn, state.maneuver != .straight, let step else { return nil }
        let title = state.maneuver == .arrive ? "Arriving" : "\(state.maneuver.spoken) in \(state.distance)"
        return Wake(key: "turn-\(step)-\(state.street)", title: title, body: state.street)
    }

    /// Close: the hazard leads (L2, D2, D5). Further: the footer line (L1, D4 "Tram rails in 160 m").
    static func addHazard(_ n: HazardTracker.Next, to state: inout RideActivityAttributes.ContentState) {
        let title = HazardPrompt.title(n.hazard), distance = Self.distance(n.distance)
        if n.approaching {
            state.hazard = .init(glyph: n.hazard.type.glyph, title: title, advice: HazardPrompt.short(n.hazard),
                                 longAdvice: HazardPrompt.advice(n.hazard), distance: distance)
        }
        state.nextHazard = .init(glyph: n.hazard.type.glyph, text: "\(title) in \(distance)")
    }

    static func content(_ nav: NavigationState?, destination: Place, fallbackMeters: Double) -> RideActivityAttributes.ContentState {
        let progress = nav?.currentProgress
        let instruction = nav?.currentVisualInstruction?.primaryContent
        let remaining = progress?.durationRemaining ?? fallbackMeters / 4.2
        let arrival = Date().addingTimeInterval(remaining)
        let clock = arrival.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let maneuver = Maneuver(type: instruction?.maneuverType, modifier: instruction?.maneuverModifier)
        // An unnamed way reads as the turn, like the riding banner.
        let street = instruction.map { RideTurn.street($0.text) ?? maneuver.spoken } ?? destination.name
        return .init(maneuver: maneuver,
                     distance: distance(progress?.distanceToNextManeuver ?? fallbackMeters),
                     street: street, arrival: clock,
                     minutesLeft: "\(max(1, Int((remaining / 60).rounded()))) min",
                     distanceLeft: Format.km(progress?.distanceRemaining ?? fallbackMeters))
    }

    /// "200 m", "1.2 km" (rounded like the P5 ManeuverBanner).
    nonisolated static func distance(_ m: Double) -> String {
        m >= 1000 ? Format.km(m) : "\(Int((m / 10).rounded()) * 10) m"
    }
}

extension Maneuver {
    init(type: ManeuverType?, modifier: ManeuverModifier?) {
        switch type {
        case .arrive?: self = .arrive
        case .merge?: self = .merge
        case .roundabout?, .rotary?, .roundaboutTurn?, .exitRoundabout?, .exitRotary?: self = .roundabout
        default:
            switch modifier {
            case .uTurn?: self = .uTurn
            case .sharpRight?: self = .sharpRight
            case .right?: self = .right
            case .slightRight?: self = .slightRight
            case .slightLeft?: self = .slightLeft
            case .left?: self = .left
            case .sharpLeft?: self = .sharpLeft
            default: self = .straight
            }
        }
    }
}
