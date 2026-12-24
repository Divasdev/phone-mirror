import SwiftUI

/// Keep the window material quiet. Only the primary control uses interactive glass.
extension View {
    func mirrorBackground() -> some View { modifier(WindowSurface()) }

    func mirrorGroup(radius: CGFloat = 15) -> some View {
        modifier(GroupSurface(radius: radius))
    }
}

extension Color {
    /// Orange that stays readable as text: dark on a light background, light on a dark one.
    static let caution = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.72, blue: 0.35, alpha: 1)
                                                              : NSColor(srgbRed: 0.62, green: 0.31, blue: 0, alpha: 1)
    })
}

private struct WindowSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let base = dark ? Color(red: 0.105, green: 0.118, blue: 0.143)
                        : Color(red: 0.937, green: 0.946, blue: 0.966)
        content.background {
            ZStack {
                base.opacity(opaque ? 1 : 0.8)
                LinearGradient(colors: [.blue.opacity(dark ? 0.09 : 0.055), .clear, .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }.ignoresSafeArea()
        }
    }
}

private struct GroupSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(.white.opacity(scheme == .dark ? 0.075 : 0.78), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.45 : 0.08),
                                        lineWidth: 0.8).allowsHitTesting(false))
    }
}

/// Regular controls respond immediately to a click, without bouncing or moving the panel.
struct ControlPress: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        // The whole frame of the label can be clicked, not only its letters and lines.
        configuration.label.contentShape(Rectangle()).opacity(!enabled ? 0.48 : configuration.isPressed ? 0.62 : 1)
    }
}

/// The panel's buttons: a soft highlight under the pointer shows what can be clicked.
/// `spread` lets the highlight of a full-width row reach past its text.
struct PanelPress: ButtonStyle {
    var radius: CGFloat = 10
    var spread: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        Highlight(label: configuration.label, pressed: configuration.isPressed, radius: radius, spread: spread)
    }

    private struct Highlight<Label: View>: View {
        final class Pointer: ObservableObject { @Published var isOver = false }
        let label: Label
        let pressed: Bool, radius: CGFloat, spread: CGFloat
        @StateObject private var pointer = Pointer()
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            label
                .opacity(enabled ? 1 : 0.45)
                .background {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.primary.opacity(!enabled ? 0 : pressed ? 0.15 : pointer.isOver ? 0.08 : 0))
                        .padding(.horizontal, -spread)
                }
                .onHover { pointer.isOver = $0 }
                .animation(still ? nil : .easeOut(duration: 0.12), value: pointer.isOver)
        }
    }
}

struct MirrorButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var stopping = false
    /// Grey instead of red: while recording, red belongs to the recording alone.
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tint = quiet ? Color(red: 0.36, green: 0.39, blue: 0.44) : stopping ? Color(red: 0.75, green: 0.18, blue: 0.22)
                            : Color(red: 0.015, green: 0.37, blue: 0.89)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 39)
            .background {
                if #available(macOS 26, *), !opaque {
                    Color.clear.glassEffect(.clear.interactive(enabled), in: shape)
                }
                shape.fill(tint.gradient).opacity(opaque ? 1 : 0.94)
            }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.55)
    }
}

/// The small square button beside the main one.
struct SideButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(isOn ? Color.white : .primary)
            .frame(width: 44, height: 39)
            .background(isOn ? AnyShapeStyle(Color(red: 0.015, green: 0.42, blue: 0.93).gradient) : AnyShapeStyle(.primary.opacity(0.1)), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.45 : 0.08), lineWidth: 0.8))
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// An on/off choice in the panel: a round button that fills with colour while it is on.
struct SwitchTile: View {
    let title: String, symbol: String, help: String
    @Binding var isOn: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still

    init(_ title: String, _ symbol: String, _ isOn: Binding<Bool>, help: String) {
        self.title = title
        self.symbol = symbol
        self.help = help
        _isOn = isOn
    }

    var body: some View {
        Button { isOn.toggle() } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isOn ? .white : .primary.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background {
                        Circle().fill(isOn ? AnyShapeStyle(Color(red: 0.015, green: 0.42, blue: 0.93).gradient)
                                           : AnyShapeStyle(.primary.opacity(0.1)))
                    }
                    .overlay(Circle().strokeBorder(.primary.opacity(contrast == .increased ? 0.45 : 0), lineWidth: 1))
                Text(title).font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isOn ? .primary : .secondary).lineLimit(1)
            }.frame(maxWidth: .infinity).padding(.vertical, 3).contentShape(Rectangle())
                .animation(still ? nil : .easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(PanelPress())
        .help(help)
        .accessibilityLabel(title).accessibilityValue(isOn ? "On" : "Off").accessibilityHint(help)
        .accessibilityAddTraits(.isToggle)
    }
}

/// A small, scalable device portrait shared by setup and the menu bar panel.
struct PhonePortrait: View {
    var height: CGFloat = 46
    var body: some View {
        let screen = RoundedRectangle(cornerRadius: height * 0.115, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [.mint, .cyan, .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    Ellipse().fill(LinearGradient(colors: [.white.opacity(0.78), .cyan, .blue],
                                                  startPoint: .top, endPoint: .bottom))
                        .rotationEffect(.degrees(36)).offset(x: height * 0.14, y: height * 0.02)
                }
                .overlay {
                    Circle().fill(LinearGradient(colors: [.indigo.opacity(0.75), .blue, .cyan],
                                                 startPoint: .topTrailing, endPoint: .bottomLeading))
                        .offset(x: -height * 0.09, y: height * 0.3)
                }
            Circle().fill(.black).frame(width: height * 0.052).padding(.top, height * 0.066)
        }
        .frame(width: height * 0.51, height: height)
        .clipShape(screen)
        .overlay(screen.strokeBorder(.black.opacity(0.88), lineWidth: height * 0.036))
        .overlay(screen.strokeBorder(.white.opacity(0.48), lineWidth: 0.55))
        .shadow(color: .black.opacity(0.18), radius: 2, y: 2)
        .accessibilityHidden(true)
    }
}

struct GuideStep: View {
    let number: Int
    let text: String
    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.blue).frame(width: 22, height: 22)
                .background(.blue.opacity(0.12), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What to do when the phone asks about USB debugging.
struct PermissionSteps: View {
    var body: some View {
        GuideStep(1, "Unlock your phone.")
        GuideStep(2, "Tick “Always allow” if this is your own Mac.")
        GuideStep(3, "Tap Allow. Phone Mirror notices by itself.")
    }
}
