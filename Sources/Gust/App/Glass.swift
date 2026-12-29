import SwiftUI

// Liquid Glass needs macOS 26. Earlier versions get the closest material.
extension View {
    @ViewBuilder func panelGlass() -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape).overlay(shape.strokeBorder(.white.opacity(0.18)))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
    }

    @ViewBuilder func controlGlass(tint: Color? = nil, in shape: some Shape = Capsule()) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(tint ?? .primary.opacity(0.12), in: shape)
        }
    }

    /// Lets neighbouring controls flow into each other when they appear or go away.
    @ViewBuilder func glassMorph(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26, *) { glassEffectID(id, in: namespace) } else { self }
    }

    @ViewBuilder func softScrollEdges() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .all) } else { self }
    }

    @ViewBuilder func prominentGlassButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}

struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}
