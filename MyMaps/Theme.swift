import SwiftUI

/// The dash's Phantom look: near-black ground, dark grey cards, white accents, orange route.
enum MM {
    static let ground = Color(red: 12 / 255, green: 12 / 255, blue: 13 / 255)
    static let card   = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    static let card2  = Color(red: 36 / 255, green: 36 / 255, blue: 39 / 255)
    static let line   = Color(red: 44 / 255, green: 44 / 255, blue: 47 / 255)
    static let text   = Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255)
    static let dim    = Color(red: 170 / 255, green: 170 / 255, blue: 175 / 255)
    static let accent = Color(red: 240 / 255, green: 240 / 255, blue: 240 / 255)
    static let route  = Color(red: 1, green: 120 / 255, blue: 0)
    static let danger = Color(red: 1, green: 107 / 255, blue: 94 / 255)

    /// Orbitron for the MyMaps name (falls back to the system font if the font file is missing).
    static func brand(_ size: CGFloat) -> Font { .custom("Orbitron-Bold", size: size) }
}

/// The MyMaps pin: drop, dark inner circle, white navigation arrow (same shape as the app icon).
struct PinLogo: View {
    var inner: Color = MM.ground
    var body: some View {
        Canvas { ctx, size in
            // the icon is drawn in a 1024 box; the pin uses x 287...737, y 195...800
            let s = min(size.width / 450, size.height / 605)
            let ox = (size.width - 450 * s) / 2 - 287 * s, oy = (size.height - 605 * s) / 2 - 195 * s
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
            var drop = Path()
            drop.move(to: p(512, 800))
            drop.addLine(to: p(365.9, 553.2))
            drop.addArc(center: p(512, 420), radius: 225 * s, startAngle: .degrees(137.64), endAngle: .degrees(42.36), clockwise: false)
            drop.closeSubpath()
            ctx.fill(drop, with: .color(Color(white: 0.925)))
            ctx.fill(Path(ellipseIn: CGRect(x: ox + 360 * s, y: oy + 268 * s, width: 304 * s, height: 304 * s)), with: .color(inner))
            var arrow = Path()
            arrow.move(to: p(556.2, 315.6)); arrow.addLine(to: p(548.0, 531.2))
            arrow.addLine(to: p(495.2, 466.6)); arrow.addLine(to: p(412.3, 476.4)); arrow.closeSubpath()
            ctx.fill(arrow, with: .color(Color(white: 0.957)))
        }
        .aspectRatio(450 / 605, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Shown for about a second when the app opens: the pin drops in, then MyMaps.
struct LaunchView: View {
    @State private var pinIn = false
    @State private var nameIn = false
    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 27 / 255, green: 28 / 255, blue: 32 / 255), Color(red: 8 / 255, green: 8 / 255, blue: 9 / 255)],
                           center: UnitPoint(x: 0.5, y: 0.42), startRadius: 0, endRadius: 520)
                .ignoresSafeArea()
            VStack(spacing: 26) {
                PinLogo().frame(width: 120)
                    .shadow(color: .black.opacity(0.6), radius: 16, y: 12)
                    .offset(y: pinIn ? 0 : -40).scaleEffect(pinIn ? 1 : 0.8).opacity(pinIn ? 1 : 0)
                Text("MyMaps").font(MM.brand(38)).tracking(nameIn ? 3 : 14)
                    .foregroundColor(MM.accent).opacity(nameIn ? 1 : 0)
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.7)) { pinIn = true }
            withAnimation(.easeOut(duration: 0.6).delay(0.35)) { nameIn = true }
        }
    }
}

/// A rounded dark card.
struct CardBG: ViewModifier {
    var radius: CGFloat = 16
    func body(content: Content) -> some View {
        content.background(MM.card).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
extension View { func card(_ r: CGFloat = 16) -> some View { modifier(CardBG(radius: r)) } }

/// White pill button (main action) and outlined pill button.
struct PillButton: ButtonStyle {
    var filled = true
    var color: Color = MM.accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: filled ? .bold : .semibold))
            .frame(maxWidth: .infinity).frame(height: 48)
            .foregroundStyle(filled ? MM.ground : color)
            .background(Capsule().fill(filled ? color : Color.clear))
            .overlay(Capsule().stroke(filled ? Color.clear : Color(white: 0.29), lineWidth: 1))
            .opacity(!enabled ? 0.4 : (configuration.isPressed ? 0.7 : 1))
    }
}
