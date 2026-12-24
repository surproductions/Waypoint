import Observation
import SwiftUI
import UIKit

/// Themes (Dec 2026, the user asked for "different themes for the app especially a more colorful version where there
/// are colored icons like in the settings and tabs"). Chosen in Settings → Appearance → Theme or the profile menu, kept
/// on this iPhone (UserDefaults wp.look) like Appearance, and handed to the website pages inside the app. The website
/// has the same four (settings.look → html[data-look]; styles.css "Themes"): keep the colours in step.
///   classic   calm greys and one blue: the premium neutral look
///   colorful  the same pages; every Settings icon on its own coloured tile (like iPhone's Settings), the dock's tabs
///             each in their own colour, coloured icons on Home's shortcuts and the flight screen's actions
///   midnight  deep navy pages, cards, board and dock; blue icons
///   sand      warm paper pages; warm brown icons; a warm black board and dock
/// Buttons stay blue and the status colours (on time, delayed, cancelled) stay the same in every theme, so they always
/// mean the same thing.
enum Look: String, CaseIterable, Identifiable {
    case classic, colorful, midnight, sand

    var id: String { rawValue }
    static let key = "wp.look"

    /// The chosen theme. Read inside a view, it marks that view as one that wears the theme, so the view is redrawn
    /// when the theme changes (LookWatch), the way Clock.is24 works: nothing is rebuilt, nothing closes.
    static var current: Look { LookWatch.shared.look }

    /// Saves the choice; every screen follows at once (and the website pages inside the app, .wpLook).
    static func set(_ look: Look) {
        UserDefaults.standard.set(look.rawValue, forKey: key)
        LookWatch.shared.sync()
    }

    var name: String {
        switch self {
        case .classic: return "Classic"
        case .colorful: return "Colorful"
        case .midnight: return "Midnight"
        case .sand: return "Sand"
        }
    }

    var blurb: String {
        switch self {
        case .classic: return "Calm greys and one blue"
        case .colorful: return "A color for every icon and tab"
        case .midnight: return "Navy and cool blues"
        case .sand: return "Warm and soft, like paper"
        }
    }

    var palette: Palette {
        switch self {
        case .classic: return .classic
        case .colorful: return .colorful
        case .midnight: return .midnight
        case .sand: return .sand
        }
    }
}

extension Notification.Name {
    /// The theme changed: the website pages inside the app follow (WebTab), object = the theme's name.
    static let wpLook = Notification.Name("wpLook")
}

/// Redraws the views that wear the theme when it changes, and only those. Every writer of the theme (Settings, the
/// profile menu, a website page inside the app) goes through UserDefaults, which is watched here.
@Observable
final class LookWatch {
    static let shared = LookWatch()
    private(set) var look: Look
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        look = Self.stored
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.sync() }
    }

    private static var stored: Look { Look(rawValue: UserDefaults.standard.string(forKey: Look.key) ?? "") ?? .classic }

    /// Picks up a new choice with a short cross-fade of the colours.
    func sync() {
        let now = Self.stored
        guard now != look else { return }
        withAnimation(.easeInOut(duration: 0.3)) { look = now }
        NotificationCenter.default.post(name: .wpLook, object: now.rawValue)
    }
}

// MARK: - Colours

private func uiColor(_ v: UInt32, _ alpha: CGFloat = 1) -> UIColor {
    UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
}
private func dynamic(_ light: UIColor, _ dark: UIColor) -> UIColor {
    UIColor { $0.userInterfaceStyle == .dark ? dark : light }
}
private func pairUI(_ p: (UInt32, UInt32)) -> UIColor { dynamic(uiColor(p.0), uiColor(p.1)) }

/// Increase Contrast (iPhone Settings → Accessibility → Display & Text Size), Dec 2026: greys move most of the way to the
/// ink, lines and edges show. The website does the same with prefers-contrast: more.
private func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> UIColor {
    func c(_ v: UInt32, _ s: UInt32) -> CGFloat { CGFloat((v >> s) & 255) / 255 }
    return UIColor(red: c(a, 16) + (c(b, 16) - c(a, 16)) * t, green: c(a, 8) + (c(b, 8) - c(a, 8)) * t,
                   blue: c(a, 0) + (c(b, 0) - c(a, 0)) * t, alpha: 1)
}
private let inkLight: UInt32 = 0x14161B, inkDark: UInt32 = 0xF2F3F5
/// board: on the board, which is dark in both modes, so it moves towards the light ink in both.
private func strong(_ p: (UInt32, UInt32), _ t: CGFloat, board: Bool = false) -> UIColor {
    let normal = pairUI(p), light = mix(p.0, board ? inkDark : inkLight, t), dark = mix(p.1, inkDark, t)
    return UIColor { tr in
        guard tr.accessibilityContrast == .high else { return normal.resolvedColor(with: tr) }
        return tr.userInterfaceStyle == .dark ? dark : light
    }
}
private func pair(_ p: (UInt32, UInt32)) -> Color { Color(uiColor: pairUI(p)) }

/// One theme's colours, each a light-mode and a dark-mode colour (they follow Appearance by themselves).
struct Palette {
    let page, card, sunken, line, cardLine, ink2, segment: Color
    let board, boardLine, boardDim, shadow: Color
    let tileATop, tileABottom, tileTop, tileBottom: Color
    /// Settings icons in the calm themes: the symbol and its tile (Colorful paints each icon its own colour instead).
    let iconInk, iconTile: Color
    let pageUI, segmentUI, boardUI: UIColor
    let dock: DockStyle

    typealias Pair = (UInt32, UInt32)

    init(page: Pair, card: Pair, sunken: Pair, line: Pair, ink2: Pair, segment: Pair,
         board: Pair, boardLine: Pair, boardDim: UInt32, shadow: UInt32,
         tileA: (top: Pair, bottom: Pair), tile: (top: Pair, bottom: Pair),
         icon: (ink: Pair, tile: Pair)? = nil, dock: DockStyle) {
        let pageUI = pairUI(page), segmentUI = pairUI(segment), boardUI = pairUI(board)
        let ink2Color = Color(uiColor: strong(ink2, 0.5)), sunkenColor = pair(sunken)
        self.pageUI = pageUI
        self.segmentUI = segmentUI
        self.boardUI = boardUI
        self.page = Color(uiColor: pageUI)
        self.card = pair(card)
        self.sunken = sunkenColor
        self.line = Color(uiColor: strong(line, 0.35))
        // Cards have no outline in light mode and a thin one in dark mode (the line colour); with Increase Contrast, both.
        let lineHC = strong(line, 0.35), lineDark = uiColor(line.1)
        cardLine = Color(uiColor: UIColor { t in
            if t.accessibilityContrast == .high { return lineHC.resolvedColor(with: t) }
            return t.userInterfaceStyle == .dark ? lineDark : .clear
        })
        self.ink2 = ink2Color
        self.segment = Color(uiColor: segmentUI)
        self.board = Color(uiColor: boardUI)
        self.boardLine = Color(uiColor: strong(boardLine, 0.3, board: true))
        self.boardDim = Color(uiColor: strong((boardDim, boardDim), 0.45, board: true))
        // Cards float on a soft shadow in light mode; dark mode has none.
        self.shadow = Color(uiColor: dynamic(uiColor(shadow, 0.07), .clear))
        tileATop = pair(tileA.top)
        tileABottom = pair(tileA.bottom)
        tileTop = pair(tile.top)
        tileBottom = pair(tile.bottom)
        if let icon {
            iconInk = pair(icon.ink)
            iconTile = pair(icon.tile)
        } else {
            iconInk = ink2Color
            iconTile = sunkenColor
        }
        self.dock = dock
    }

    /// The premium neutral look (Dec 2026): white cards on a light neutral page, near-black with outlined cards in the
    /// dark. Home's board in the dock's black.
    static let classic = Palette(
        page: (0xF5F5F3, 0x0B0C0F), card: (0xFFFFFF, 0x141519), sunken: (0xEFEFEC, 0x1D1F25), line: (0xE6E6E2, 0x24262C),
        ink2: (0x5F636C, 0xA0A4AD), segment: (0xFFFFFF, 0x2A2D35),
        board: (0x111318, 0x17191E), boardLine: (0x262931, 0x2A2D35), boardDim: 0x8E929A, shadow: 0x14161B,
        tileA: (top: (0x2A2D35, 0xF4F5F7), bottom: (0x14161B, 0xDCDEE2)), tile: (top: (0xF4F4F2, 0x262930), bottom: (0xE8E8E5, 0x1C1E24)),
        dock: .classic)

    /// Classic's pages with colour in the icons and the dock.
    static let colorful = Palette(
        page: (0xF5F5F3, 0x0B0C0F), card: (0xFFFFFF, 0x141519), sunken: (0xEFEFEC, 0x1D1F25), line: (0xE6E6E2, 0x24262C),
        ink2: (0x5F636C, 0xA0A4AD), segment: (0xFFFFFF, 0x2A2D35),
        board: (0x111318, 0x17191E), boardLine: (0x262931, 0x2A2D35), boardDim: 0x8E929A, shadow: 0x14161B,
        tileA: (top: (0x2A2D35, 0xF4F5F7), bottom: (0x14161B, 0xDCDEE2)), tile: (top: (0xF4F4F2, 0x262930), bottom: (0xE8E8E5, 0x1C1E24)),
        dock: .colorful)

    /// Deep navy: a cool blue-grey page by day, a night-sky navy in the dark; the board and dock in navy.
    static let midnight = Palette(
        page: (0xEEF2F9, 0x070B16), card: (0xFFFFFF, 0x101830), sunken: (0xE3E9F4, 0x18223C), line: (0xDAE1EE, 0x1F2A45),
        ink2: (0x55607A, 0x9DA9C4), segment: (0xFFFFFF, 0x26324F),
        board: (0x0E1730, 0x121C38), boardLine: (0x22305A, 0x26345C), boardDim: 0x8E99B5, shadow: 0x0F1E46,
        tileA: (top: (0x23305A, 0xF2F5FB), bottom: (0x0E1730, 0xD9E0EE)), tile: (top: (0xEEF2F9, 0x253153), bottom: (0xE2E8F3, 0x1B2541)),
        icon: (ink: (0x2D5BE3, 0x8CA6F7), tile: (0xE3EAFB, 0x1A2648)),
        dock: .midnight)

    /// Warm paper: cream pages, warm greys, brown icons; a warm black board and dock.
    static let sand = Palette(
        page: (0xF4F0E8, 0x0F0E0C), card: (0xFFFDF9, 0x1A1815), sunken: (0xECE6DB, 0x24211D), line: (0xE3DCCF, 0x2D2924),
        ink2: (0x6B6358, 0xABA398), segment: (0xFFFDF9, 0x34302A),
        board: (0x1C1A17, 0x201E1B), boardLine: (0x34302A, 0x38342D), boardDim: 0x9A9286, shadow: 0x3C2D14,
        tileA: (top: (0x3A362F, 0xF6F1E8), bottom: (0x1C1A17, 0xDDD5C8)), tile: (top: (0xF4EFE6, 0x2E2A24), bottom: (0xE8E1D5, 0x24211D)),
        icon: (ink: (0x8A5A2B, 0xD2A774), tile: (0xF1E6D5, 0x2E2619)),
        dock: .sand)
}

/// The dock's colours in a theme, one per tab (Home, Routes, Flights, Map, Requests): the board, the icons of the tabs
/// not chosen, and the chosen tab's tile with its icon and name ("ink").
struct DockStyle {
    let board: UIColor
    let dim: [UIColor]
    let tile: [UIColor]
    let ink: [UIColor]

    private static func same(_ c: UIColor) -> [UIColor] { Array(repeating: c, count: 5) }

    static let classic = DockStyle(board: pairUI((0x111318, 0x17191E)), dim: same(UIColor(white: 0.6, alpha: 1)),
                                   tile: same(uiColor(0xF2F3F5)), ink: same(uiColor(0x111318)))
    /// Each tab its own colour: bright on the black board, and the chosen one on a deeper tile of its colour with white
    /// words (every tile keeps white text at 5:1 or better).
    static let colorful = DockStyle(
        board: pairUI((0x111318, 0x17191E)),
        dim: ([0x4F94FF, 0x34C759, 0xFF9F0A, 0x40C8E0, 0xBF5AF2] as [UInt32]).map { uiColor($0) },
        tile: ([0x2D5BE3, 0x1A7F45, 0xB95000, 0x0E7490, 0x8B3FD9] as [UInt32]).map { uiColor($0) },
        ink: same(.white))
    static let midnight = DockStyle(board: pairUI((0x0E1730, 0x121C38)), dim: same(uiColor(0x8E99B5)),
                                    tile: same(uiColor(0x2D5BE3)), ink: same(.white))
    static let sand = DockStyle(board: pairUI((0x1C1A17, 0x201E1B)), dim: same(uiColor(0x9A9286)),
                                tile: same(uiColor(0xF6F1E8)), ink: same(uiColor(0x1C1A17)))
}

/// Colorful's icons, like iPhone's Settings: a white symbol on a tile of its own colour. The same colour for the same
/// kind of thing everywhere (notifications red, help blue, feedback green…), also for the coloured icons on Home's
/// shortcuts and the flight screen's actions.
enum IconPaint {
    static let red: UInt32 = 0xE5483D, orange: UInt32 = 0xF08A00, green: UInt32 = 0x2FA84F, teal: UInt32 = 0x1E9BB0,
               blue: UInt32 = 0x2F7BF5, indigo: UInt32 = 0x5B57D6, purple: UInt32 = 0xA452D6, pink: UInt32 = 0xE8466E,
               gray: UInt32 = 0x8A8E96

    /// symbol → the symbol drawn in white on the tile (filled where there is one) and the tile's colour.
    private static let map: [String: (String, UInt32)] = [
        "moon": ("moon.fill", indigo),
        "paintpalette": ("paintpalette.fill", pink),
        "bell": ("bell.fill", red),
        "bell.fill": ("bell.fill", red),
        "airplane": ("airplane", orange),
        "clock": ("clock.fill", blue),
        "globe": ("globe", teal),
        "chart.bar": ("chart.bar.fill", green),
        "questionmark.circle": ("questionmark", blue),
        "shield": ("hand.raised.fill", blue),
        "ticket": ("ticket.fill", pink),
        "ellipsis.circle": ("ellipsis", gray),
        "ellipsis": ("ellipsis", gray),
        "envelope": ("envelope.fill", blue),
        "text.bubble": ("text.bubble.fill", green),
        "checklist": ("checklist", orange),
        "tray.full": ("tray.full.fill", teal),
        "slider.horizontal.3": ("gearshape.fill", gray),
        "rectangle.portrait.and.arrow.right": ("rectangle.portrait.and.arrow.right", red),
        // Home's shortcuts and the flight screen's actions (coloured symbols, no tile).
        "plus": ("plus", blue),
        "house.fill": ("house.fill", blue),
        "point.topleft.down.to.point.bottomright.curvepath.fill": ("point.topleft.down.to.point.bottomright.curvepath.fill", green),
        "bubble.left.and.bubble.right.fill": ("bubble.left.and.bubble.right.fill", purple),
        "iphone.badge.play": ("iphone.badge.play", indigo),
        "iphone.badge.checkmark": ("iphone.badge.checkmark", indigo),
        "calendar.badge.plus": ("calendar.badge.plus", orange),
        "checkmark.seal": ("checkmark.seal", green),
        "checkmark.seal.fill": ("checkmark.seal.fill", green),
        // The choices in WPActionSheet menus.
        "trash": ("trash.fill", red),
        "square.grid.3x3": ("square.grid.3x3.fill", indigo),
        "sparkles": ("sparkles", purple),
        "person.2.fill": ("person.2.fill", teal),
        "map": ("map.fill", green),
        "info.circle": ("info", blue),
        "envelope.open": ("envelope.open.fill", blue),
        "dollarsign.circle": ("dollarsign", green),
        "doc.richtext": ("doc.richtext.fill", orange),
        "checkmark.circle": ("checkmark", green),
        "calendar": ("calendar", red),
        "bookmark": ("bookmark.fill", orange),
        "arrow.up.to.line": ("arrow.up.to.line", green),
        "arrow.up": ("arrow.up", gray),
        "arrow.down": ("arrow.down", gray),
        "arrow.clockwise": ("arrow.clockwise", teal),
        "arrow.up.right": ("arrow.up.right", blue),
        "square.and.arrow.up": ("square.and.arrow.up", blue),
        "xmark.circle": ("xmark", gray),
        "iphone.slash": ("iphone.slash", indigo),
        // Profile picture → Notifications.
        "clock.badge.exclamationmark": ("clock.badge.exclamationmark.fill", red),
        "arrow.triangle.branch": ("arrow.triangle.branch", purple),
        "airplane.departure": ("airplane.departure", orange),
        "person.2": ("person.2.fill", teal),
        "megaphone": ("megaphone.fill", indigo),
        "bubble.left.and.bubble.right": ("bubble.left.and.bubble.right.fill", purple),
        "app.badge": ("app.badge.fill", red),
        "car": ("car.fill", blue),
    ]

    /// The white symbol and the tile colour for a Settings icon.
    static func tile(_ symbol: String, danger: Bool = false) -> (symbol: String, color: Color) {
        let m = map[symbol]
        let color = danger ? red : m?.1 ?? blue
        return (m?.0 ?? symbol, Color(uiColor: uiColor(color)))
    }

    /// A symbol's colour when it stands on its own (no tile), or nil outside Colorful (the symbol keeps its colour).
    static func tint(_ symbol: String) -> Color? {
        guard Look.current == .colorful, let c = map[symbol]?.1 else { return nil }
        return Color(uiColor: uiColor(c))
    }
}

/// A Settings icon on its tile, in a theme: Classic's thin grey symbol on a soft grey tile, Midnight's and Sand's in
/// their own colours, Colorful's white symbol on a coloured tile. RowIcon draws it at 30 pt; the theme previews draw
/// small ones in each theme.
struct IconTile: View {
    let symbol: String
    var danger = false
    var look: Look
    var size: CGFloat = 30

    var body: some View {
        if look == .colorful {
            let t = IconPaint.tile(symbol, danger: danger)
            Image(systemName: t.symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(t.color, in: .rect(cornerRadius: size * 0.27, style: .continuous))
        } else {
            let p = look.palette
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .regular))
                .foregroundStyle(danger ? Theme.bad : p.iconInk)
                .frame(width: size, height: size)
                .background(danger ? AnyShapeStyle(Theme.bad.opacity(0.12)) : AnyShapeStyle(p.iconTile),
                            in: .rect(cornerRadius: size * 0.27, style: .continuous))
        }
    }
}

// MARK: - Choosing a theme

/// Settings → Appearance → Theme: a small picture of each theme (a card with two Settings rows and the dock), its name
/// and what it's like. Tapping one wears it at once.
struct ThemePicker: View {
    var body: some View {
        let chosen = Look.current
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), spacing: 10, alignment: .top)],
                  spacing: 10) {
            ForEach(Look.allCases) { look in
                Button {
                    guard look != chosen else { return }
                    Haptic.select()
                    Look.set(look)
                    Usage.track("theme:\(look.rawValue)")
                } label: {
                    ThemeCard(look: look, chosen: look == chosen)
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .accessibilityLabel("\(look.name) theme: \(look.blurb)")
                .accessibilityAddTraits(look == chosen ? [.isSelected] : [])
            }
        }
    }
}

private struct ThemeCard: View {
    let look: Look
    let chosen: Bool

    var body: some View {
        let p = look.palette
        VStack(alignment: .leading, spacing: 8) {
            // The theme in miniature: two rows of a Settings card, then the dock with Home chosen.
            VStack(spacing: 7) {
                VStack(spacing: 0) {
                    row("bell", p)
                    Rectangle().fill(p.line).frame(height: 1).padding(.leading, 30)
                    row("airplane", p)
                }
                .background(p.card, in: .rect(cornerRadius: 9, style: .continuous))
                .shadow(color: p.shadow, radius: 3, y: 1)
                dock
            }
            .padding(8)
            .background(p.page, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(look.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.wp(17, weight: chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? Color.accentColor : Theme.line)
                }
                Text(look.blurb).font(.caption).foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(chosen ? Color.accentColor : Theme.line, lineWidth: chosen ? 2 : 1))
        .contentShape(.rect)
    }

    private func row(_ symbol: String, _ p: Palette) -> some View {
        HStack(spacing: 6) {
            IconTile(symbol: symbol, look: look, size: 18)
            VStack(alignment: .leading, spacing: 3) {
                Capsule().fill(p.ink2.opacity(0.55)).frame(width: 44, height: 4)
                Capsule().fill(p.ink2.opacity(0.25)).frame(width: 28, height: 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
    }

    /// The dock: Home chosen on its tile, the other four tabs as dots in their colours.
    private var dock: some View {
        let d = look.palette.dock
        return HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(uiColor: d.tile[0]))
                .frame(width: 26, height: 12)
                .overlay(Circle().fill(Color(uiColor: d.ink[0])).frame(width: 5, height: 5).offset(x: -6))
            ForEach(1..<5, id: \.self) { i in
                Spacer(minLength: 2)
                Circle().fill(Color(uiColor: d.dim[i])).frame(width: 6, height: 6)
            }
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 4).frame(height: 20)
        .background(Color(uiColor: d.board), in: .rect(cornerRadius: 7, style: .continuous))
    }
}
