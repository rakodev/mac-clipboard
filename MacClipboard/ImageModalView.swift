import SwiftUI
import CoreGraphics
import ApplicationServices

struct ImageModalView: View {
    let image: NSImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var lastScale: CGFloat = 1.0
    
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(ClipboardCompactPreviewView.dimensions(of: image))
                    .font(.system(.callout, design: .rounded).weight(.medium))
                Text(verbatim: "\(Int((scale * 100).rounded()))%")
                    .font(.system(.callout, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                Spacer()

                HStack(spacing: 2) {
                    HeaderIconButton(systemName: "minus.magnifyingglass", label: "Zoom Out", help: "Zoom Out") {
                        zoom(to: scale / 1.5)
                    }
                    HeaderIconButton(systemName: "plus.magnifyingglass", label: "Zoom In", help: "Zoom In") {
                        zoom(to: scale * 1.5)
                    }
                    HeaderIconButton(systemName: "arrow.up.left.and.down.right.magnifyingglass", label: "Fit", help: "Fit the image to the window") {
                        fit()
                    }
                    HeaderIconButton(systemName: "xmark", label: "Close", help: "Close") {
                        dismiss()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // Image view with improved zoom
            GeometryReader { geometry in
                ZStack {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .scaleEffect(scale)
                        .offset(offset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle()) // Constrain gesture area to frame bounds
                .background(Color.primary.opacity(0.04))
                .gesture(
                        SimultaneousGesture(
                            // Magnification gesture
                            MagnificationGesture()
                                .onChanged { value in
                                    let newScale = lastScale * value
                                    scale = max(0.1, min(newScale, 10.0))
                                }
                                .onEnded { value in
                                    lastScale = scale
                                },
                            
                            // Drag gesture
                            DragGesture()
                                .onChanged { value in
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                }
                        )
                    )
                    .onTapGesture(count: 2) {
                        if scale > 1.0 {
                            fit()
                        } else {
                            zoom(to: 2.0)
                        }
                    }
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(Color(NSColor.windowBackgroundColor))
    }

    /// Button zooms move the pinch's starting point too, or the next pinch jumps back.
    private func zoom(to newScale: CGFloat) {
        withAnimation(.spring()) {
            scale = min(max(newScale, 0.1), 10.0)
            lastScale = scale
        }
    }

    /// Scale 1 is the fit: the image is laid out to fit before it is scaled.
    private func fit() {
        withAnimation(.spring()) {
            scale = 1.0
            lastScale = 1.0
            offset = .zero
            lastOffset = .zero
        }
    }
}
