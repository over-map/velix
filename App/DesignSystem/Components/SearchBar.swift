import SwiftUI

/// SearchBar (P2 §08, S1/S2): idle with Home / Work, unset Home or Work, focused with Cancel.
struct SearchBar: View {
    var homeSet = true
    var workSet = true
    /// Read aloud for the set shortcuts (P8: "Home, 0.3 kilometres", "Work, Politecnico, 5.4 kilometres").
    var homeLabel: String?
    var workLabel: String?
    var onHome: () -> Void = {}
    var onWork: () -> Void = {}
    var onTap: () -> Void = {}

    var body: some View {
        HStack(spacing: homeSet && workSet ? CGFloat.velix.xs : 6) {
            Button(action: onTap) {
                HStack(spacing: CGFloat.velix.xs) {
                    VelixIconView(.search, size: 20).foregroundStyle(Color.velix.ink)
                    Text("Where to?").velixType(.body).foregroundStyle(Color.velix.ink2).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Where to?")
            .accessibilityAddTraits(.isSearchField)
            .accessibilityHint("Double-tap to search for a place.")
            shortcut(set: homeSet, title: "Home", setTitle: "Set Home", icon: .house, label: homeLabel,
                     hint: homeSet ? "Double-tap for route options." : "Double-tap to pick your home address.", action: onHome)
            shortcut(set: workSet, title: "Work", setTitle: "Set Work", icon: .briefcase, label: workLabel,
                     hint: workSet ? "Double-tap for route options." : "Double-tap to pick your work address.", action: onWork)
        }
        .padding(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 6))
        .frame(minHeight: 56)
        .fixedSize(horizontal: false, vertical: true)   // grows with large text, never taller than its content
        .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.card))
        .velixElevation(VelixElevations.e1)
    }

    private func shortcut(set: Bool, title: String, setTitle: String, icon: VelixIcon, label: String?, hint: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                VelixIconView(set ? icon : .plus, size: 18)
                Text(set ? title : setTitle).velixType(.label).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, set ? CGFloat.velix.s : 9)
            .frame(minHeight: CGFloat.velix.touch.min)
            .foregroundStyle(Color.velix.ink)
            .background(set ? Color.velix.surface2 : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if !set { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.velix.line, lineWidth: 1.5) }
            }
        }
        .buttonStyle(VelixPressStyle())
        .accessibilityLabel(set ? (label ?? title) : setTitle)
        .accessibilityHint(hint)
    }
}

/// Focused search field (S2): ink ring, clear button, Cancel. A destination search adds the start's row above or
/// below it (``SearchView``), in the same column, left of Cancel.
struct SearchField<Above: View, Below: View>: View {
    @Binding var text: String
    /// "Start from" when picking where a route starts.
    var prompt = "Where to?"
    var icon: VelixIcon = .search
    var onCancel: () -> Void = {}
    @ViewBuilder var above: () -> Above
    @ViewBuilder var below: () -> Below
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: CGFloat.velix.s) {
            VStack(spacing: CGFloat.velix.xs) {
                above()
                field
                below()
            }
            Button("Cancel", action: onCancel)
                .velixType(.bodyBold)
                .foregroundStyle(Color.velix.ink)
                .frame(minHeight: CGFloat.velix.touch.min)
                .padding(.bottom, 4)
        }
        .onAppear { focused = true }
    }

    private var field: some View {
        HStack(spacing: 10) {
            VelixIconView(icon, size: 20).foregroundStyle(Color.velix.ink)
            TextField(prompt, text: $text)
                .velixType(.body)
                .foregroundStyle(Color.velix.ink)
                .tint(Color.velix.ink)
                .focused($focused)
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { VelixIconView(.circleX, size: 20).foregroundStyle(Color.velix.ink3) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, CGFloat.velix.s)
        .frame(minHeight: 52)
        .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.velix.ink, lineWidth: 2))
    }
}

extension SearchField where Above == EmptyView, Below == EmptyView {
    init(text: Binding<String>, prompt: String = "Where to?", icon: VelixIcon = .search, onCancel: @escaping () -> Void = {}) {
        self.init(text: text, prompt: prompt, icon: icon, onCancel: onCancel, above: { EmptyView() }, below: { EmptyView() })
    }
}

#Preview {
    VStack(spacing: 20) {
        SearchBar()
        SearchBar(homeSet: false)
        SearchField(text: .constant("Polit"))
    }
    .padding().background(Color.velix.canvas)
}
