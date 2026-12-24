import AppKit
import SwiftUI

extension View {
    /// Keeps the menu bar panel exactly as tall as this view.
    ///
    /// `MenuBarExtra` grows its window when the content gets taller but never shrinks it. The shorter content is
    /// then centered in the oversized window, so it drifts down from the menu bar and leaves the window's shadow behind.
    func fitsMenuBarPanelHeight() -> some View {
        modifier(PanelHeightFitter())
    }
}

private struct PanelHeightFitter: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(PanelResizer(height: height))
    }
}

private struct PanelResizer: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let height = height
        // Resizing during SwiftUI's own layout pass isn't allowed, so wait for it to finish.
        DispatchQueue.main.async { [weak view] in
            // The debug preview is an ordinary titled window that sizes itself.
            guard height > 0, let window = view?.window, !window.styleMask.contains(.titled),
                  window.frame.height - height > 0.5 else { return }
            var frame = window.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }
    }
}
