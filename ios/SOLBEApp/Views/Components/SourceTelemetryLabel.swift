import SpektrafilmCore
import SwiftUI

/// Source type and RAW decoder of the open photo.
struct SourceTelemetryLabel: View {
    var viewModel: EditorViewModel

    var body: some View {
        let baseTitle: LocalizedStringKey = {
            switch viewModel.sourceKind {
            case .appleProRAW: return "ProRAW"
            case .bayerRAW: return "RAW"
            case .standard, .sample: return "Standard"
            }
        }()
        let shortDecoder: String? = {
            guard viewModel.sourceKind.isRAW, let raw = viewModel.rawDecoderVersion else { return nil }
            let clean = raw.replacingOccurrences(of: ".dng", with: "", options: .caseInsensitive)
            guard !clean.isEmpty else { return nil }
            if viewModel.isAutoRAW9ExportActive, let exp = viewModel.exportRAWDecoderVersion {
                let expClean = exp.replacingOccurrences(of: ".dng", with: "", options: .caseInsensitive)
                if !expClean.isEmpty && expClean != clean {
                    return "RAW \(clean)→\(expClean)"
                }
            }
            return "RAW \(clean)"
        }()

        return HStack(spacing: 4) {
            Text(baseTitle)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(0.3)
            if let shortDecoder {
                Text("·")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(DarkroomTheme.textMuted)
                Text(shortDecoder)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            Image(systemName: "info.circle")
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(DarkroomTheme.textMuted)
        }
        .foregroundStyle(DarkroomTheme.textSecondary)
        .padding(.vertical, 4)
    }
}
