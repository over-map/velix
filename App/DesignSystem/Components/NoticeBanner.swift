import SwiftUI

/// NoticeBanner (P2 §08, S1/S3/S5): lit streets, late, missed, weak GPS, and the S1 region and location notices.
struct NoticeBanner: View {
    enum Tone { case warning, info }

    let title: String
    let message: String
    var icon: VelixIconView
    var tone: Tone = .warning
    var onDismiss: (() -> Void)?
    /// An underlined action under the message (S1f "Open Settings").
    var link: (title: String, action: () -> Void)?
    @Environment(\.ridingChrome) private var riding

    /// On the riding screen, the riding panels' shape and padding (9 Dec).
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: riding ? RidingChrome.radius : CGFloat.velix.radius.card, style: riding ? .continuous : .circular)
    }

    var body: some View {
        Group {
            if link == nil {
                // P8: one element read as static text, "title. message"; Close is an action, not a separate stop.
                banner
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(title). \(message)")
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityActions { if let onDismiss { Button("Close", action: onDismiss) } }
            } else {
                banner.accessibilityElement(children: .contain)
            }
        }
        // Warnings (late, missed, weak GPS) are alerts: announced when they appear.
        .onAppear { if tone == .warning { AccessibilityNotification.Announcement("\(title). \(message)").post() } }
    }

    private var banner: some View {
        HStack(alignment: .top, spacing: CGFloat.velix.s) {
            icon.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).velixType(.rowTitle)
                Text(message).velixType(.rowSubtitle).fixedSize(horizontal: false, vertical: true)
                if let link {
                    Button(action: link.action) { Text(link.title).underline().velixType(.label) }
                        .buttonStyle(.plain)
                        .frame(minHeight: CGFloat.velix.touch.min)
                        .accessibilityAddTraits(.isLink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) { VelixIconView(.x, size: 20).frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .padding(-12)
                    .accessibilityLabel("Close")
            }
        }
        .padding(riding ? EdgeInsets(top: RidingChrome.padding, leading: RidingChrome.padding, bottom: RidingChrome.padding, trailing: RidingChrome.padding)
                        : EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .foregroundStyle(tone == .warning ? Color.velix.warningInk : Color.velix.ink)
        .background(tone == .warning ? Color.velix.warningSurface : Color.velix.surface, in: shape)
        .velixElevation(tone == .info ? VelixElevations.e1 : VelixElevations.e0, in: shape)
    }
}

extension NoticeBanner {
    static func litStreets(onDismiss: @escaping () -> Void = {}) -> NoticeBanner {
        NoticeBanner(title: "Lit streets only", message: "On for this ride. Switches off when the ride ends.",
                     icon: VelixIconView(.lamp, size: 22), tone: .info, onDismiss: onDismiss)
    }
    static func late(_ title: String, _ message: String) -> NoticeBanner {
        NoticeBanner(title: title, message: message, icon: VelixIconView(.clock, size: 22))
    }
    /// S4h: the next hazard card steps aside for it.
    static func weakGPS() -> NoticeBanner {
        NoticeBanner(title: "GPS is weak", message: "Showing your last position. Distances may be off.",
                     icon: VelixIconView(.satelliteDish, size: 24))
    }
    static func missed(_ title: String, _ message: String) -> NoticeBanner {
        NoticeBanner(title: title, message: message, icon: VelixIconView(.train, size: 22))
    }
}

#Preview {
    VStack(spacing: 16) {
        NoticeBanner.litStreets()
        NoticeBanner.late("Running late, switched to fastest", "You still make the 08:12. Adds 2 rail crossings.")
        NoticeBanner.missed("Missed the 08:12, now on the 08:27", "Arrival 09:41, 15 min later.")
    }
    .padding().background(Color.velix.canvas)
}
