import SwiftUI

/// Keep the window material quiet. Only the primary control uses interactive glass.
extension View {
    func mirrorBackground() -> some View { modifier(WindowSurface()) }

    func mirrorGroup(radius: CGFloat = 15) -> some View {
        modifier(GroupSurface(radius: radius))
    }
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
        configuration.label.opacity(!enabled ? 0.48 : configuration.isPressed ? 0.62 : 1)
    }
}

struct MirrorButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var stopping = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tint = stopping ? Color(red: 0.75, green: 0.18, blue: 0.22)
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
