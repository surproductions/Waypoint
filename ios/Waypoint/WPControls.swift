import SwiftUI

// Waypoint's own menus and controls (Dec 2026, from the user's screenshots). iOS 26 draws its menus, context
// menus, confirmation dialogs, alerts, switches and steppers in Liquid Glass; these replace them with the app's
// look: a bottom sheet on the card colour with grouped rows (like the website's askActions / askConfirm), a
// flat switch, and stepper tiles.

/// One choice in a Waypoint menu sheet. Dividers split the rows into groups; a header starts a labelled group.
struct WPAction: Identifiable {
    enum Kind { case action, divider, header }
    let id = UUID()
    var title: String
    var icon: String?
    var destructive = false
    var checked = false
    var kind: Kind = .action
    var run: () -> Void

    init(_ title: String, icon: String? = nil, destructive: Bool = false, checked: Bool = false, run: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.destructive = destructive; self.checked = checked; self.run = run
    }
    static var divider: WPAction { var a = WPAction("") {}; a.kind = .divider; return a }
    static func header(_ text: String) -> WPAction { var a = WPAction(text) {}; a.kind = .header; return a }
}

/// The sheet: optional title and message, the grouped rows, then Cancel.
struct WPActionSheet: View {
    let title: String?
    let message: String?
    let actions: [WPAction]
    let close: (WPAction?) -> Void
    @State private var height: CGFloat = 320

    private struct Group: Identifiable { let id = UUID(); var header: String?; var items: [WPAction] }
    private var groups: [Group] {
        var out: [Group] = [Group(header: nil, items: [])]
        for a in actions {
            switch a.kind {
            case .divider: out.append(Group(header: nil, items: []))
            case .header: out.append(Group(header: a.title, items: []))
            case .action: out[out.count - 1].items.append(a)
            }
        }
        return out.filter { !$0.items.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if title?.isEmpty == false || message?.isEmpty == false {
                    VStack(alignment: .leading, spacing: 5) {
                        if let title, !title.isEmpty { Text(title).font(.system(size: 19, weight: .semibold)) }
                        if let message, !message.isEmpty { Text(message).font(.subheadline).foregroundStyle(Theme.ink2) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.bottom, 2)
                }
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 6) {
                        if let h = g.header {
                            Text(h.uppercased()).font(.system(size: 11.5, weight: .bold)).tracking(1.1).foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 4).padding(.top, 4)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(g.items.enumerated()), id: \.element.id) { i, a in
                                if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, a.icon == nil ? 16 : 52) }
                                Button { close(a) } label: { row(a) }.buttonStyle(RowPress())
                            }
                        }
                        .background(Theme.sunken, in: .rect(cornerRadius: 16, style: .continuous))
                    }
                }
                Button { close(nil) } label: {
                    Text("Cancel").font(.body.weight(.semibold)).foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: 50)
                        .background(Theme.sunken, in: .rect(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .padding(.top, 2)
            }
            .padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height + 6)])
        .presentationBackground(Theme.card)
        .presentationCornerRadius(28)
        .presentationDragIndicator(.visible)
    }

    private func row(_ a: WPAction) -> some View {
        // Colorful: each choice's icon in its own colour (IconPaint), as in Settings.
        let tint = a.destructive ? Theme.bad : a.icon.flatMap(IconPaint.tint) ?? Color.accentColor
        return HStack(spacing: 14) {
            if let icon = a.icon {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(tint).frame(width: 24)
            }
            Text(a.title).font(.body).foregroundStyle(a.destructive ? Theme.bad : .primary)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if a.checked { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor) }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }

    private struct RowPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(configuration.isPressed ? Theme.line : Color.clear)
        }
    }
}

private struct WPActionsModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String?
    let message: String?
    let actions: () -> [WPAction]
    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            WPActionSheet(title: title, message: message, actions: actions()) { picked in
                isPresented = false
                // After the sheet has gone, so an action can open another sheet.
                if let picked { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { picked.run() } }
            }
        }
    }
}

private struct WPItemActionsModifier<T>: ViewModifier {
    @Binding var item: T?
    let title: (T) -> String?
    let message: (T) -> String?
    let actions: (T) -> [WPAction]
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } })) {
            if let v = item {
                WPActionSheet(title: title(v), message: message(v), actions: actions(v)) { picked in
                    item = nil
                    if let picked { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { picked.run() } }
                }
            }
        }
    }
}

/// Press and hold for a menu, tap for the main action (replaces Button + .contextMenu).
private struct WPTapHold: ViewModifier {
    let title: String?
    let tap: (() -> Void)?
    let actions: () -> [WPAction]
    @State private var open = false
    @State private var pressed = false
    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .scaleEffect(pressed ? 0.98 : 1)
            .animation(.wpSpring, value: pressed)
            .onTapGesture { tap?() }
            .onLongPressGesture(minimumDuration: 0.45, perform: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                open = true
            }, onPressingChanged: { pressed = $0 })
            .accessibilityAddTraits(tap == nil ? [] : .isButton)
            .accessibilityAction(named: "More options") { open = true }
            .wpActions(title, isPresented: $open, actions: actions)
    }
}

extension View {
    /// Waypoint's menu sheet (in place of Menu, confirmationDialog and alert).
    func wpActions(_ title: String? = nil, message: String? = nil, isPresented: Binding<Bool>, actions: @escaping () -> [WPAction]) -> some View {
        modifier(WPActionsModifier(isPresented: isPresented, title: title, message: message, actions: actions))
    }
    /// The same, shown while `item` is set (in place of confirmationDialog(presenting:)).
    func wpActions<T>(item: Binding<T?>, title: @escaping (T) -> String?, message: @escaping (T) -> String? = { _ in nil },
                      actions: @escaping (T) -> [WPAction]) -> some View {
        modifier(WPItemActionsModifier(item: item, title: title, message: message, actions: actions))
    }
    /// Tap runs `tap`; press and hold opens the menu (in place of a Button with .contextMenu).
    func wpTapHold(_ title: String? = nil, tap: (() -> Void)?, actions: @escaping () -> [WPAction]) -> some View {
        modifier(WPTapHold(title: title, tap: tap, actions: actions))
    }
}

/// A button that opens a Waypoint menu sheet (replaces SwiftUI's Menu).
struct WPMenu<Label: View>: View {
    var title: String? = nil
    var message: String? = nil
    let actions: () -> [WPAction]
    @ViewBuilder let label: () -> Label
    @State private var open = false

    init(_ title: String? = nil, message: String? = nil, actions: @escaping () -> [WPAction], @ViewBuilder label: @escaping () -> Label) {
        self.title = title; self.message = message; self.actions = actions; self.label = label
    }

    var body: some View {
        Button { open = true } label: { label() }
            .wpActions(title, message: message, isPresented: $open, actions: actions)
    }
}

/// A choice from a short list: a box with the current value that opens a menu sheet with ticks (replaces Picker).
struct WPPicker<T: Hashable>: View {
    let title: String
    @Binding var selection: T
    let items: [(T, String)]
    var compact = false

    var body: some View {
        WPMenu(title, actions: {
            items.map { v, name in WPAction(name, checked: v == selection) { withAnimation(.wpSpring) { selection = v } } }
        }) {
            HStack(spacing: 8) {
                if !compact { Text(title).foregroundStyle(.primary); Spacer(minLength: 8) }
                Text(items.first { $0.0 == selection }?.1 ?? "").foregroundStyle(compact ? Color.primary : Color.accentColor)
                    .fontWeight(compact ? .semibold : .regular).lineLimit(1)
                if compact { Spacer(minLength: 4) }
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink2)
            }
            .padding(.horizontal, 14).frame(minHeight: 46)
            .background(Theme.sunken, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
        }
        .buttonStyle(PressStyle(scale: 0.98))
    }
}

/// A flat on/off switch in the app's colours (replaces the system switch). Set once on the app's root view.
struct WPToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.wpSpring) { configuration.isOn.toggle() } } label: {
            HStack(spacing: 12) {
                configuration.label.foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Theme.line))
                        .frame(width: 50, height: 30)
                    Circle().fill(.white).frame(width: 24, height: 24).padding(3)
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A number with − and + tiles (replaces the system Stepper).
struct WPStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.title = title; _value = value; self.range = range; self.step = step
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                tile("minus", enabled: value > range.lowerBound) { value = max(range.lowerBound, value - step) }
                tile("plus", enabled: value < range.upperBound) { value = min(range.upperBound, value + step) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAdjustableAction { d in
            if d == .increment { value = min(range.upperBound, value + step) } else { value = max(range.lowerBound, value - step) }
        }
    }

    private func tile(_ icon: String, enabled: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
                .frame(width: 44, height: 36)
                .background(Theme.sunken, in: .rect(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .disabled(!enabled)
    }
}

/// A search box in the app's style (replaces .searchable, whose bar is Liquid Glass).
struct WPSearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink2)
            TextField(prompt, text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink2) }
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(height: 46)
        .background(Theme.sunken, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
}

/// A short question with one text box (replaces an alert with a TextField).
struct WPPromptSheet: View {
    let title: String
    let message: String
    let placeholder: String
    @Binding var text: String
    var saveTitle = "Save"
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 19, weight: .semibold))
            Text(message).font(.subheadline).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .focused($focused)
                .padding(.horizontal, 14).frame(height: 48)
                .background(Theme.sunken, in: .rect(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            HStack(spacing: 10) {
                Button { dismiss() } label: { Text("Cancel").frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(.wp)
                Button { dismiss(); save() } label: { Text(saveTitle).frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(.wpProminent)
            }
        }
        .padding(20)
        .presentationDetents([.height(270)])
        .presentationBackground(Theme.card)
        .presentationCornerRadius(28)
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }
}

// MARK: - A day

/// A day as a box that says "Today", "Tomorrow" or "Wed, Dec 23"; tap it for a calendar that closes itself once a day is
/// picked (Dec 2026: the system's compact picker always wrote "Dec 23, 2026", and opened in Liquid Glass).
struct WPDateBox: View {
    enum Style {
        /// "Date ........ [Tomorrow]", in a card or a form.
        case row
        /// An outlined box as tall as the text boxes beside it.
        case box
        /// The words alone, in a tight spot (Flights' search box).
        case chip
    }
    let title: String
    @Binding var date: Date
    var range: ClosedRange<Date> = WPDateBox.anyDay
    var style: Style = .row
    @State private var open = false

    /// Two years either way.
    static var anyDay: ClosedRange<Date> { Date().addingTimeInterval(-731 * 86400)...Date().addingTimeInterval(731 * 86400) }
    /// Today or later.
    static var upcoming: ClosedRange<Date> { from(Date()) }
    /// That day or later.
    static func from(_ d: Date) -> ClosedRange<Date> {
        let start = Calendar.current.startOfDay(for: d)
        return start...max(start, Date()).addingTimeInterval(731 * 86400)
    }

    private var words: String { Day.label(Day.iso.string(from: date)) }

    var body: some View {
        HStack(spacing: 10) {
            if style == .row {
                Text(title)
                Spacer(minLength: 8)
            }
            Button { hideKeyboard(); open = true } label: { face }
                .buttonStyle(PressStyle(scale: 0.97))
                .accessibilityLabel("\(title), \(words)")
                .accessibilityHint("Opens a calendar")
        }
        .sheet(isPresented: $open) { WPDateSheet(title: title, date: $date, range: range) }
    }

    @ViewBuilder private var face: some View {
        switch style {
        case .box:
            HStack(spacing: 9) {
                Image(systemName: "calendar").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.ink2)
                Text(words).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(Theme.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
            .contentShape(.rect)
        case .row, .chip:
            Text(words).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor).lineLimit(1)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(Theme.sunken, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
    }
}

/// The calendar behind WPDateBox: Today and Tomorrow as buttons, then the month.
private struct WPDateSheet: View {
    let title: String
    @Binding var date: Date
    let range: ClosedRange<Date>
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Date
    @State private var height: CGFloat = 470

    init(title: String, date: Binding<Date>, range: ClosedRange<Date>) {
        self.title = title
        _date = date
        self.range = range
        _picked = State(initialValue: min(range.upperBound, max(range.lowerBound, date.wrappedValue)))
    }

    private struct Quick: Identifiable { let name: String; let day: Date; var id: String { name } }
    private var quick: [Quick] {
        let cal = Calendar.current
        return [("Yesterday", -1), ("Today", 0), ("Tomorrow", 1)].compactMap { name, n in
            guard let d = cal.date(byAdding: .day, value: n, to: Date()) else { return nil }
            // Yesterday only where the days ahead don't count (a flight you took).
            if n < 0, range.upperBound > Date().addingTimeInterval(3 * 86400) { return nil }
            let start = cal.startOfDay(for: d)
            return start > range.upperBound || start.addingTimeInterval(86399) < range.lowerBound ? nil : Quick(name: name, day: d)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.system(size: 19, weight: .semibold))
                    Spacer()
                    Button { dismiss() } label: { CloseCircle() }.buttonStyle(PressStyle(scale: 0.9)).accessibilityLabel("Close")
                }
                HStack(spacing: 8) {
                    ForEach(quick) { q in
                        let on = Calendar.current.isDate(q.day, inSameDayAs: picked)
                        Button { choose(q.day) } label: {
                            Text(q.name).font(.subheadline.weight(.semibold))
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity).frame(height: 42)
                                .background(on ? Color.accentColor : Theme.sunken, in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(PressStyle(scale: 0.97))
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                DatePicker(title, selection: $picked, in: range, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .tint(Color.accentColor)
            }
            .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height + 6)])
        .presentationBackground(Theme.card)
        .presentationCornerRadius(28)
        .presentationDragIndicator(.hidden)
        .onChange(of: picked) { old, new in
            date = new
            // A tap on a day closes it; the month and year wheels keep the day's number, so they don't.
            let cal = Calendar.current
            if cal.component(.day, from: old) != cal.component(.day, from: new) { close() }
        }
    }

    private func choose(_ day: Date) {
        // The day changes, the time of day stays (Arriving by has one).
        let cal = Calendar.current, t = cal.dateComponents([.hour, .minute], from: picked)
        let d = cal.date(bySettingHour: t.hour ?? 12, minute: t.minute ?? 0, second: 0, of: day) ?? day
        date = min(range.upperBound, max(range.lowerBound, d))
        dismiss()
    }

    private func close() {
        Haptic.select()
        Task { try? await Task.sleep(for: .milliseconds(180)); dismiss() }
    }
}
