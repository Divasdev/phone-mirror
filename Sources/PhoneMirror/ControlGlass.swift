import SwiftUI

/// The system compositor supplies refraction and pointer response. Keep separate
/// modules outside each other's merge distance, as in the Mac's Control Center.
struct ControlGlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 6) { content() }
        } else {
            content()
        }
    }
}

extension View {
    func controlGlass<S: InsettableShape>(_ shape: S, interactive: Bool = true) -> some View {
        modifier(ControlSurface(shape: shape, interactive: interactive))
    }
}

private struct ControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let highlight = LinearGradient(colors: [
            .white.opacity(dark ? 0.38 : 0.9), .white.opacity(0.05),
            .black.opacity(dark ? 0.12 : 0.09), .white.opacity(dark ? 0.24 : 0.65)
        ], startPoint: .top, endPoint: .bottom)
        content
            .background {
                material.shadow(color: .black.opacity(dark ? 0.17 : 0.08), radius: 3, y: 2)
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.primary.opacity(0.6), lineWidth: 1)
                } else if !solid {
                    shape.strokeBorder(highlight, lineWidth: 0.7)
                }
            }
            .contentShape(shape)
    }

    // Keep glyphs above the glass, including when macOS renders the panel offscreen.
    @ViewBuilder private var material: some View {
        let dark = scheme == .dark
        if solid {
            shape.fill(dark ? Color(white: 0.24) : .white)
        } else {
            let frost = LinearGradient(colors: [
                .white.opacity(dark ? 0.14 : 0.65),
                .white.opacity(dark ? 0.085 : 0.36),
                .white.opacity(dark ? 0.105 : 0.48)
            ], startPoint: .top, endPoint: .bottom)
            .shadow(.inner(color: .white.opacity(dark ? 0.11 : 0.35), radius: 1.6, y: 1))
            if #available(macOS 26, *) {
                shape.fill(frost)
                    .background {
                        Color.clear.glassEffect(.clear.interactive(interactive && enabled), in: shape)
                    }
            } else {
                shape.fill(frost).background(.regularMaterial, in: shape)
            }
        }
    }
}

/// A pressed state for the entire hit area, including on older systems.
struct ControlPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.55 : configuration.isPressed ? 0.77 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.86),
                       value: configuration.isPressed)
    }
}
