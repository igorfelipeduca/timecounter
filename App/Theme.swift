import SwiftUI

/// Text, icon and layout scale from Visualizar › Aumentar texto / Diminuir texto (⌘+ / ⌘−).
/// SwiftUI on macOS ignores Dynamic Type, so the app scales sizes itself. Every view whose body
/// reads `scale` redraws when it changes.
@Observable
final class Zoom {
    static let shared = Zoom()
    static let range = 0.8...1.5

    var scale: Double = UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(scale, forKey: "zoom") }
    }

    /// Moves in 10% steps, inside `range`.
    func step(_ steps: Int) {
        scale = min(Self.range.upperBound, max(Self.range.lowerBound, ((scale * 10).rounded() + Double(steps)) / 10))
    }

    static func size(_ points: CGFloat) -> CGFloat {
        points * shared.scale
    }
}

extension Font {
    /// A text style at the current zoom, from macOS's default size for that style.
    static func zoomed(_ style: TextStyle, scale: Double = Zoom.shared.scale) -> Font {
        let size: CGFloat = switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        default: 10
        }
        let font = Font.system(size: size * scale)
        return style == .headline ? font.weight(.bold) : font
    }
}

extension View {
    /// Default text size for a window or popover at the current zoom, and its control size unless `controls`
    /// is false. The main window passes false and sizes its content with `zoomedControls()` instead, because
    /// its toolbar keeps the same height at every zoom and large controls come out taller than round in it.
    func zoomedRoot(controls: Bool = true) -> some View {
        font(.zoomed(.body))
            .controlSize(controls && Zoom.shared.scale >= 1.3 ? .large : .regular)
    }

    /// A toolbar button with only an icon: its own glass circle. The toolbar's shared glass draws a lone icon
    /// taller than wide, so the item that holds it hides that background with `.sharedBackgroundVisibility(.hidden)`.
    func toolbarCircle() -> some View {
        buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
    }

    /// The same circle for a toolbar menu, which ignores button styles. Goes on the menu's label.
    func toolbarMenuCircle() -> some View {
        labelStyle(.iconOnly)
            .frame(width: Theme.toolbarCircle, height: Theme.toolbarCircle)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    /// Control size for content at the current zoom. Goes before a screen's `.toolbar`, so the toolbar stays regular.
    func zoomedControls() -> some View {
        controlSize(Zoom.shared.scale >= 1.3 ? .large : .regular)
    }
}

/// Design tokens from docs/design-system.md. Views use these roles, never raw values.
enum Theme {
    static let popoverWidth: CGFloat = 300
    /// Diameter of an `.extraLarge` glass circle, which toolbar menus copy.
    static let toolbarCircle: CGFloat = 36
    static let rowRadius: CGFloat = 10
    static let cardRadius: CGFloat = 16
    /// Behind the popover's player, so it reads as its own band.
    static let bandFill = Color.primary.opacity(0.06)
    /// Fill of a group of rows drawn as one rounded card: each day's entries, recent tasks, the popover totals.
    static let cardFill = Color.primary.opacity(0.045)
    /// Hairlines between entries and around the timeline grid.
    static let hairline = Color.primary.opacity(0.08)
    /// Bars that compare amounts inside a card, like each AI's share of the tokens.
    static let shareFill = Color.accentColor.opacity(0.5)
    /// The chosen option of a toolbar segmented picker.
    static let selectedFill = Color.primary.opacity(0.12)
    /// Width of the coloured bar beside an entry or timeline block.
    static let barWidth: CGFloat = 2.5

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    static let projectColors = ["red", "orange", "yellow", "green", "mint", "teal", "cyan", "blue", "indigo", "purple", "pink", "brown"]

    static func projectColor(_ name: String) -> Color {
        switch name {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "mint": .mint
        case "teal": .teal
        case "cyan": .cyan
        case "indigo": .indigo
        case "purple": .purple
        case "pink": .pink
        case "brown": .brown
        default: .blue
        }
    }
}

let ptBR = Locale(identifier: "pt_BR")

extension TimeInterval {
    /// "45min", "1h 25min", "12h".
    var short: String {
        let minutes = Int(self) / 60
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)min" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)min"
    }

    /// Totals in lists: "3:37", "336:53".
    var hm: String {
        let minutes = Int(self) / 60
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// Running clock: "1:25:07".
    var clock: String {
        let s = Int(self)
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}

extension Decimal {
    var brl: String { formatted(.currency(code: "BRL").locale(ptBR)) }
}

extension Date {
    /// "sáb, 12/12".
    var dayLabel: String {
        formatted(.dateTime.weekday(.abbreviated).day(.twoDigits).month(.twoDigits).locale(ptBR))
            .replacingOccurrences(of: ".", with: "")
    }

    var timeLabel: String { formatted(.dateTime.hour().minute().locale(ptBR)) }

    /// "Quinta-feira".
    var weekdayTitle: String {
        let name = formatted(.dateTime.weekday(.wide).locale(ptBR))
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// "10 de dezembro".
    var dayMonth: String { formatted(.dateTime.day().month(.wide).locale(ptBR)) }
}

struct ProjectDot: View {
    let colorName: String
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(Theme.projectColor(colorName))
            .frame(width: Zoom.size(size), height: Zoom.size(size))
            .accessibilityHidden(true)
    }
}
