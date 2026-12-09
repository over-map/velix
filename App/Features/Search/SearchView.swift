import SwiftUI

/// Why Search opened: a destination, or picking Home / Work (S1c "Set Home").
enum SearchPurpose: String, Identifiable {
    case destination, setHome, setWork
    /// S3 "From": where the route starts.
    case origin
    /// Routes tab (S7e): a place to look at routes around.
    case area
    var id: String { rawValue }
}

/// S2 Search (P4 §03): Home, Work and recents; Photon results as you type; first use; no results; offline.
struct SearchView: View {
    let app: AppModel
    let purpose: SearchPurpose
    /// The picked place, or nil on Cancel.
    var onDone: (Place?) -> Void
    @State private var query: String
    @State private var results: [Place]
    @State private var searched: Bool
    /// The query Photon last answered, so "No match" never shows for words it hasn't looked up yet.
    @State private var answered: String
    /// A Photon request is on its way (P4 has no loading state: a "Searching…" row, Filippo 9 Dec).
    @State private var pending = false
    @State private var offline: Bool
    @State private var setting: SearchPurpose?
    /// Snapshot tests: show these results without searching.
    private let preset: Bool

    init(app: AppModel, purpose: SearchPurpose, query: String = "", results: [Place]? = nil, offline: Bool = false,
         onDone: @escaping (Place?) -> Void) {
        self.app = app
        self.purpose = purpose
        self.onDone = onDone
        _query = State(initialValue: query)
        _results = State(initialValue: results ?? [])
        _searched = State(initialValue: results != nil)
        _answered = State(initialValue: results != nil ? query.trimmingCharacters(in: .whitespacesAndNewlines) : "")
        _offline = State(initialValue: offline)
        preset = results != nil || offline
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $query, prompt: purpose == .origin ? "Start from" : "Where to?", onCancel: { onDone(nil) })
                .padding(.horizontal, CGFloat.velix.m).padding(.top, CGFloat.velix.xs).padding(.bottom, CGFloat.velix.s)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.horizontal, CGFloat.velix.m)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.velix.canvas)
        .task(id: query) { await run() }
        .fullScreenCover(item: $setting) { p in
            SearchView(app: app, purpose: p) { place in
                setting = nil
                guard let place else { return }
                if p == .setHome { app.state.home = place } else { app.state.work = place }
            }
        }
    }

    // MARK: States

    @ViewBuilder private var content: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let typing = q.count >= 2
        if offline {
            offlineBox
            saved(recentSubtitle: "Recent")
        } else if typing {
            let local = savedMatching(q)
            let found = results.filter { r in
                !local.contains { $0.place.id == r.id || ($0.place.name == r.name && Geo.distance($0.place.location, r.location) < 100) }
            }
            ForEach(Array(local.enumerated()), id: \.element.place.id) { i, m in
                row(m.place, title: m.title, subtitle: m.subtitle, icon: m.icon, divider: i > 0)
            }
            if pending { searchingRow(divider: !local.isEmpty) }
            ForEach(Array(found.enumerated()), id: \.element.id) { i, p in row(p, divider: i > 0 || !local.isEmpty || pending) }
            if !pending, searched, answered == q, local.isEmpty, found.isEmpty { noMatch }
        } else if purpose == .destination, app.state.home == nil, app.state.work == nil, app.state.recents.isEmpty {
            firstUse
        } else {
            saved(recentSubtitle: nil)
        }
    }

    /// Home and Work first, then RECENT (up to 5).
    @ViewBuilder private func saved(recentSubtitle: String?) -> some View {
        if purpose == .origin {
            let here = Place.yourLocation
            row(here, title: here.name, subtitle: "", icon: .tile(.locate), divider: false)
        }
        if purpose == .destination || purpose == .origin {
            if let home = app.state.home { row(home, title: "Home", subtitle: home.name, icon: .tile(.house), divider: purpose == .origin) }
            if let work = app.state.work {
                row(work, title: "Work", subtitle: work.name, icon: .tile(.briefcase), divider: app.state.home != nil || purpose == .origin)
            }
        }
        let recents = Array(app.state.recents.prefix(AppState.recentsShown))
        if !recents.isEmpty {
            if recentSubtitle == nil { SectionLabel("Recent").padding(.top, CGFloat.velix.m).padding(.bottom, 4) }
            ForEach(Array(recents.enumerated()), id: \.element.id) { i, p in
                row(p, subtitle: recentSubtitle ?? p.subtitle, divider: recentSubtitle != nil || i > 0)
            }
        }
    }

    /// Your location (picking a start), Home, Work and recents whose name or address holds the words typed:
    /// shown at once, above Photon's answer.
    private func savedMatching(_ q: String) -> [(place: Place, title: String, subtitle: String, icon: ListRow<Text>.Leading?)] {
        func hit(_ s: String) -> Bool { s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var out: [(place: Place, title: String, subtitle: String, icon: ListRow<Text>.Leading?)] = []
        if purpose == .origin, hit(Place.yourLocation.name) { out.append((Place.yourLocation, Place.yourLocation.name, "", .tile(.locate))) }
        if purpose == .destination || purpose == .origin {
            if let h = app.state.home, hit("Home") || hit(h.name) { out.append((h, "Home", h.name, .tile(.house))) }
            if let w = app.state.work, hit("Work") || hit(w.name) { out.append((w, "Work", w.name, .tile(.briefcase))) }
        }
        for p in app.state.recents.prefix(AppState.recentsShown) where hit(p.name) || hit(p.subtitle) {
            if !out.contains(where: { $0.place.id == p.id }) { out.append((p, p.name, p.subtitle, nil)) }
        }
        return out
    }

    private func searchingRow(divider: Bool) -> some View {
        HStack(spacing: CGFloat.velix.s) {
            ProgressView().tint(Color.velix.ink2).frame(width: 40, height: 40)
            Text("Searching…").velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2)
            Spacer()
        }
        .frame(minHeight: 56)
        .overlay(alignment: .top) { if divider { Rectangle().fill(Color.velix.line).frame(height: 1) } }
        .accessibilityElement(children: .combine)
    }

    private var firstUse: some View {
        VStack(spacing: 0) {
            Button { setting = .setHome } label: { setRow("Set Home") }.buttonStyle(.plain)
            Button { setting = .setWork } label: { setRow("Set Work", divider: true) }.buttonStyle(.plain)
            Text("Search for an address, a place or a station.").velixType(.callout).foregroundStyle(Color.velix.ink2)
                .frame(maxWidth: .infinity).padding(.top, CGFloat.velix.l)
        }
    }

    private func setRow(_ title: String, divider: Bool = false) -> some View {
        ListRow(leading: .tile(.plus), title: title, divider: divider) {
            VelixIconView(.chevronRight, size: 18).foregroundStyle(Color.velix.ink)
        }
        .contentShape(Rectangle())
    }

    private var noMatch: some View {
        VStack(spacing: CGFloat.velix.xs) {
            VelixIconView(.searchX, size: 32).foregroundStyle(Color.velix.ink2)
            Text("No match for “\(query.trimmingCharacters(in: .whitespaces))”").velixType(.rowTitle).foregroundStyle(Color.velix.ink)
            Text("Check the spelling, or try a nearby street or landmark.").velixType(.callout).foregroundStyle(Color.velix.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, CGFloat.velix.xl)
    }

    private var offlineBox: some View {
        HStack(alignment: .top, spacing: CGFloat.velix.xs) {
            VelixIconView(.wifiOff, size: 20)
            (Text("You’re offline. ").bold() + Text("Search needs a connection. Home, Work and recent places still work, and routes are computed on the phone."))
                .velixType(VelixType.body.sized(14, lineHeight: 19))
        }
        .foregroundStyle(Color.velix.ink)
        .padding(CGFloat.velix.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.velix.surface2, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, CGFloat.velix.xs)
    }

    // MARK: Rows

    private func row(_ place: Place, title: String? = nil, subtitle: String? = nil, icon: ListRow<Text>.Leading? = nil,
                     divider: Bool) -> some View {
        Button { onDone(place) } label: {
            HStack(spacing: CGFloat.velix.s) {
                leading(place, icon)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title ?? place.name).velixType(.rowTitle).foregroundStyle(Color.velix.ink).lineLimit(2)
                    Text(subtitle ?? place.subtitle).velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2).lineLimit(2)
                }
                Spacer(minLength: CGFloat.velix.xs)
                if let d = distance(to: place) {
                    Text(d).velixType(VelixType.bodyBold.sized(14, lineHeight: 18)).foregroundStyle(Color.velix.ink3)
                }
            }
            .padding(.vertical, CGFloat.velix.xs)
            .frame(minHeight: 56)
            .overlay(alignment: .top) { if divider { Rectangle().fill(Color.velix.line).frame(height: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func leading(_ place: Place, _ icon: ListRow<Text>.Leading?) -> some View {
        if case let .tile(i)? = icon {
            VelixIconView(i, size: 22).foregroundStyle(Color.velix.ink).frame(width: 40, height: 40)
                .background(Color.velix.surface2, in: RoundedRectangle(cornerRadius: 10))
        } else {
            PlaceKindTile(place: place)
        }
    }

    private func distance(to place: Place) -> String? {
        guard place.id != Place.yourLocation.id else { return nil }
        return app.location.coordinate.map { Format.km(Geo.distance($0, place.location)) }
    }

    // MARK: Photon, debounced

    private func run() async {
        guard !preset else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { results = []; searched = false; pending = false; return }
        if let hit = Self.cache[q] { results = hit; answered = q; searched = true; pending = false; return }
        pending = true
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let found = try await app.search.search(q, near: app.location.coordinate)
            guard !Task.isCancelled else { return }
            results = found
            Self.cache[q] = found
            offline = false
        } catch is CancellationError {
            return
        } catch PlaceSearchError.offline {
            offline = true
        } catch {
            guard !Task.isCancelled else { return }
            results = []
        }
        answered = q
        searched = true
        pending = false
    }

    /// Photon's answers this session, so deleting a letter shows the earlier answer at once.
    @MainActor private static var cache: [String: [Place]] = [:]
}
