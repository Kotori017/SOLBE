import SwiftUI

struct RGBHistogramData: Equatable, Sendable {
    let red: [Float]
    let green: [Float]
    let blue: [Float]

    static let empty = RGBHistogramData(
        red: Array(repeating: 0, count: 256),
        green: Array(repeating: 0, count: 256),
        blue: Array(repeating: 0, count: 256)
    )
}

struct HistogramView: View {
    let data: RGBHistogramData
    /// Fills the available width instead of the small canvas overlay.
    var isExpanded = false

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height

            // Subtle quarter gridlines
            var grid = Path()
            for frac in [0.25, 0.5, 0.75] {
                let x = w * frac
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: h))
            }
            context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)

            drawChannel(data.red, color: Color(red: 0.95, green: 0.28, blue: 0.25), in: context, size: size)
            drawChannel(data.green, color: Color(red: 0.25, green: 0.90, blue: 0.42), in: context, size: size)
            drawChannel(data.blue, color: Color(red: 0.28, green: 0.58, blue: 0.98), in: context, size: size)
        }
        .frame(width: isExpanded ? nil : 144, height: isExpanded ? 84 : 50)
        .padding(7)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
    }

    private func drawChannel(_ bins: [Float], color: Color, in context: GraphicsContext, size: CGSize) {
        guard bins.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        let count = bins.count
        for (i, val) in bins.enumerated() {
            let x = CGFloat(i) / CGFloat(count - 1) * size.width
            let y = size.height - CGFloat(min(max(val, 0), 1)) * (size.height - 2)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()

        context.fill(path, with: .color(color.opacity(0.28)))
        context.stroke(path, with: .color(color.opacity(0.75)), lineWidth: 0.9)
    }
}
