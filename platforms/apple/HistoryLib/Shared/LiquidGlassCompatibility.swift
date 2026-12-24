import SwiftUI

private struct ExportProgressSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }
}

private struct SearchFieldSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .clipShape(Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .clipShape(Capsule())
        }
    }
}

private struct FloatingFeedbackSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.regularMaterial, in: Capsule())
        }
    }
}

extension View {
    func exportProgressSurface() -> some View {
        modifier(ExportProgressSurfaceModifier())
    }

    func searchFieldSurface() -> some View {
        modifier(SearchFieldSurfaceModifier())
    }

    func floatingFeedbackSurface() -> some View {
        modifier(FloatingFeedbackSurfaceModifier())
    }
}
