import SOLBELibrary
import SwiftUI

/// The options of one scope; only those its kind uses.
struct ScopeOptionsView: View {
    @Binding var options: ScopeOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(options.kind.title).font(DarkroomFont.section).foregroundStyle(DarkroomTheme.textPrimary)
            switch options.kind {
            case .histogram:
                DarkroomSegmentedPicker(options: [(.rgb, "RGB"), (.yrgb, "YRGB")], selection: $options.histogramMode)
                references
            case .waveform:
                DarkroomSegmentedPicker(options: [(.y, "Y"), (.rgb, "RGB"), (.cbcr, "CbCr")], selection: $options.waveformMode)
                if options.waveformMode == .rgb {
                    DarkroomToggle(title: "Red Channel", isOn: $options.showsRed)
                    DarkroomToggle(title: "Green Channel", isOn: $options.showsGreen)
                    DarkroomToggle(title: "Blue Channel", isOn: $options.showsBlue)
                }
                levels
            case .parade:
                DarkroomSegmentedPicker(options: [(.rgb, "RGB"), (.yrgb, "YRGB"), (.ycbcr, "YCbCr")],
                                        selection: $options.paradeMode)
                levels
            case .vectorscope:
                DarkroomToggle(title: "2× Saturation Zoom", isOn: $options.zooms2x)
                DarkroomToggle(title: "Skin Tone Line", isOn: $options.showsSkinTone)
                DarkroomPickerRow(title: "Tonal Range", selection: $options.tonalRange) {
                    Text("All Tones").tag(ScopeOptions.TonalRange.all)
                    Text("Shadows").tag(ScopeOptions.TonalRange.low)
                    Text("Midtones").tag(ScopeOptions.TonalRange.mid)
                    Text("Highlights").tag(ScopeOptions.TonalRange.high)
                }
                DarkroomToggle(title: "Colorize", isOn: $options.colorizes)
                DarkroomToggle(title: "Extents", isOn: $options.showsExtents)
            case .chromaticity:
                DarkroomSegmentedPicker(options: [(.xy1931, "1931 xy"), (.uv1976, "1976 u′v′")], selection: $options.diagram)
                DarkroomPickerRow(title: "Gamut", selection: $options.gamut) {
                    ForEach(ScopeGamut.allCases, id: \.self) { Text(verbatim: $0.name).tag($0) }
                }
                DarkroomPickerRow(title: "Second Gamut", selection: $options.secondGamut) {
                    Text("No Second Gamut").tag(ScopeGamut?.none)
                    ForEach(ScopeGamut.allCases, id: \.self) { Text(verbatim: $0.name).tag(ScopeGamut?.some($0)) }
                }
                DarkroomToggle(title: "Colorize", isOn: $options.colorizes)
            }
        }
        .padding(16)
        .frame(width: 290)
        .background(DarkroomTheme.panel)
    }

    @ViewBuilder private var levels: some View {
        DarkroomToggle(title: "Colorize", isOn: $options.colorizes)
        DarkroomToggle(title: "Extents", isOn: $options.showsExtents)
        DarkroomToggle(title: "Low Pass Filter", isOn: $options.usesLowPass)
        DarkroomPickerRow(title: "Scale", selection: $options.scale) {
            Text(verbatim: "10-bit").tag(ScopeOptions.LevelScale.bits10)
            Text(verbatim: "12-bit").tag(ScopeOptions.LevelScale.bits12)
            Text(verbatim: "%").tag(ScopeOptions.LevelScale.percent)
            Text(verbatim: "mV").tag(ScopeOptions.LevelScale.millivolts)
        }
        references
    }

    @ViewBuilder private var references: some View {
        DarkroomToggle(title: "Reference Levels", isOn: $options.showsReferences)
        if options.showsReferences {
            DarkroomSlider(title: "Low Level", value: Binding(
                get: { options.lowReference * 100 }, set: { options.lowReference = min($0 / 100, options.highReference) }
            ), range: 0...100, defaultValue: 0, format: "%.0f", unit: "%")
            DarkroomSlider(title: "High Level", value: Binding(
                get: { options.highReference * 100 }, set: { options.highReference = max($0 / 100, options.lowReference) }
            ), range: 0...100, defaultValue: 100, format: "%.0f", unit: "%")
        }
    }
}

extension ScopeGamut {
    var name: String {
        switch self {
        case .rec709: return "sRGB / Rec.709"
        case .displayP3: return "Display P3"
        case .adobeRGB: return "Adobe RGB"
        case .rec2020: return "Rec.2020"
        case .proPhoto: return "ProPhoto RGB"
        }
    }
}
