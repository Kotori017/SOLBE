import CoreGraphics
import SwiftUI
import SpektrafilmCore

// MARK: - D-logE traces

internal struct DensityTraces: View {
    static let stocks = ProfileRepository.shared.profilesByStock.mapValues { profile in
        DensityTraces(exposure: profile.data.logExposure, density: profile.data.densityCurves, samples: 41)
    }

    private static let inks = [
        Color(red: 1, green: 0.36, blue: 0.32),
        Color(red: 0.38, green: 0.86, blue: 0.58),
        Color(red: 0.35, green: 0.66, blue: 1)
    ]
    private let paths: [Path]

    init(exposure: [Double], density: [[Double]], samples: Int) {
        let count = min(exposure.count, density.count)
        var low = Double.infinity
        var high = -Double.infinity
        for row in density.prefix(count) {
            for d in row.prefix(3) where d.isFinite {
                low = min(low, d)
                high = max(high, d)
            }
        }
        guard count > 1, high > low, exposure[count - 1] > exposure[0] else {
            paths = []
            return
        }
        let steps = min(samples, count) - 1
        let span = exposure[count - 1] - exposure[0]
        paths = (0..<3).map { channel in
            var path = Path()
            for step in 0...steps {
                let i = step * (count - 1) / steps
                guard density[i].indices.contains(channel), density[i][channel].isFinite,
                      exposure[i].isFinite else { continue }
                let point = CGPoint(x: (exposure[i] - exposure[0]) / span,
                                    y: (high - density[i][channel]) / (high - low))
                if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }

    var body: some View {
        Canvas { context, size in
            let scale = CGAffineTransform(scaleX: size.width, y: size.height)
            context.blendMode = .plusLighter
            for (path, ink) in zip(paths, Self.inks) {
                context.stroke(path.applying(scale), with: .color(ink.opacity(0.75)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}
