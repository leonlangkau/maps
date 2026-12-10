import SwiftUI

/// Liquid Glass, with a floor under it.
///
/// On iOS 26 this is the real thing: `glassEffect` samples what is behind the
/// view, refracts it and lights the edge, and `GlassEffectContainer` lets
/// nearby panes blend into one another. Below iOS 26 it falls back to a
/// material with a drawn rim, close enough that layout, contrast and hit
/// targets are unchanged.
///
/// Glass goes on controls and chrome, never on content. The map is content.
enum RadarGlass {
    static let warning = Color(red: 0.92, green: 0.34, blue: 0.34)
    static let caution = Color(red: 0.95, green: 0.72, blue: 0.20)
    static let route = Color(red: 0.29, green: 0.66, blue: 1.0)
    static let affirm = Color(red: 0.15, green: 0.68, blue: 0.38)
}

extension View {
    /// The glass treatment for a panel or control.
    @ViewBuilder
    func radarGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            fallbackGlass(in: shape, tint: tint)
        }
        #else
        fallbackGlass(in: shape, tint: tint)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private static func glass(tint: Color?, interactive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint.opacity(0.55)) }
        if interactive { glass = glass.interactive() }
        return glass
    }
    #endif

    private func fallbackGlass<S: Shape>(in shape: S, tint: Color?) -> some View {
        self
            .background(.regularMaterial, in: shape)
            .background((tint ?? .clear).opacity(0.25), in: shape)
            .overlay {
                shape.stroke(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.45), location: 0.0),
                            .init(color: .white.opacity(0.10), location: 0.4),
                            .init(color: .white.opacity(0.20), location: 1.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
    }

    func radarGlassPanel(cornerRadius: CGFloat = 24, tint: Color? = nil) -> some View {
        radarGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), tint: tint)
    }

    func radarGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        radarGlass(in: Capsule(), tint: tint, interactive: interactive)
    }
}

/// Groups nearby glass panes so they sample the background together. Below
/// iOS 26 it is a plain passthrough.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// A round glass control, sized for a thumb on a phone in a cradle.
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 54
    var tint: Color?
    var foreground: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .radarGlass(in: Circle(), tint: tint, interactive: true)
        .accessibilityLabel(label)
    }
}
