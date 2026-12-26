import SkydiveCore
import SwiftUI

/// Fullscreen transparent guidance layer rendering Skydive's pointers, highlight boxes, arrows,
/// and color-coded dismissible notes on top of macOS windows.
struct AnnotationOverlayView: View {
    @ObservedObject var coordinator: SkydiveCoordinator

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(coordinator.session.annotations) { annotation in
                    annotationView(annotation, size: geo.size)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func annotationView(_ annotation: ScreenAnnotation, size: CGSize) -> some View {
        let accent = Color(hex: annotation.colorHex)

        switch annotation.kind {
        case .pointer(let point, let label):
            let pos = CGPoint(x: point.x * size.width, y: point.y * size.height)
            PointerMarkerView(label: label, color: accent)
                .position(pos)

        case .highlightBox(let x, let y, let w, let h, let label):
            let rectWidth = max(36, w * size.width)
            let rectHeight = max(28, h * size.height)
            let center = CGPoint(x: (x + w / 2) * size.width, y: (y + h / 2) * size.height)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(accent.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(accent, lineWidth: 2.5)
                    )
                    .shadow(color: accent.opacity(0.45), radius: 10)

                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent, in: Capsule())
                        .offset(x: 8, y: -14)
                }
            }
            .frame(width: rectWidth, height: rectHeight)
            .position(center)

        case .arrow(let from, let to, let label):
            let start = CGPoint(x: from.x * size.width, y: from.y * size.height)
            let end = CGPoint(x: to.x * size.width, y: to.y * size.height)
            ArrowOverlayShape(start: start, end: end)
                .stroke(accent, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .shadow(color: accent.opacity(0.55), radius: 8)
                .overlay {
                    if let label, !label.isEmpty {
                        Text(label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.8), in: Capsule())
                            .overlay(Capsule().strokeBorder(accent, lineWidth: 1.2))
                            .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 16)
                    }
                }

        case .note(let point, let text):
            let pos = CGPoint(
                x: min(max(point.x * size.width, 140), max(140, size.width - 140)),
                y: min(max(point.y * size.height, 80), max(80, size.height - 80))
            )
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: 4)

                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)

                Button {
                    coordinator.dismissAnnotation(id: annotation.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss note")
            }
            .padding(12)
            .frame(maxWidth: 280, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.black.opacity(0.84))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.85), lineWidth: 1.4))
            )
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .position(pos)
        }
    }
}

private struct PointerMarkerView: View {
    let label: String?
    let color: Color
    @State private var pulsing = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(color.opacity(pulsing ? 0.1 : 0.85), lineWidth: 3)
                    .frame(width: pulsing ? 44 : 20, height: pulsing ? 44 : 20)
                Circle()
                    .fill(color)
                    .frame(width: 12, height: 12)
                    .shadow(color: color, radius: 6)
            }
            if let label, !label.isEmpty {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.84), in: Capsule())
                    .overlay(Capsule().strokeBorder(color, lineWidth: 1.2))
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulsing = true
            }
        }
    }
}

private struct ArrowOverlayShape: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)

        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength: CGFloat = 15
        let spread: CGFloat = .pi / 6

        let p1 = CGPoint(
            x: end.x - headLength * cos(angle - spread),
            y: end.y - headLength * sin(angle - spread)
        )
        let p2 = CGPoint(
            x: end.x - headLength * cos(angle + spread),
            y: end.y - headLength * sin(angle + spread)
        )

        path.move(to: end)
        path.addLine(to: p1)
        path.move(to: end)
        path.addLine(to: p2)
        return path
    }
}

private extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.22; g = 0.74; b = 0.97
        }
        self.init(red: r, green: g, blue: b)
    }
}
