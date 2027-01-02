import SwiftUI
import SpektrafilmCore

struct PhotoInfoSheetView: View {
    @Bindable var viewModel: EditorViewModel
    @Environment(\.dismiss) private var dismiss

    private var metadata: ImageMetadata? {
        viewModel.currentMetadata
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Image & Decoding") {
                    infoRow(label: "Source Format", value: sourceFormatLabel)

                    if viewModel.sourceKind.isRAW && viewModel.supportedRAWDecoderVersions.count > 1 {
                        let orderedVersions = Array(viewModel.supportedRAWDecoderVersions.reversed())
                        DarkroomPickerRow(
                            title: "RAW Decoder",
                            selection: Binding(
                                get: { viewModel.proRAWParams.decoderVersion ?? "" },
                                set: { viewModel.selectRAWDecoderVersion($0.isEmpty ? nil : $0) }
                            ),
                            showsProgress: viewModel.isDownloadingRAWResources || viewModel.isDecodingRAW
                        ) {
                            Text("Auto").tag("")
                            Divider()
                            ForEach(orderedVersions, id: \.self) { version in
                                Text(ProRAWDecoder.displayName(forDecoderVersion: version))
                                    .tag(version)
                            }
                        }
                        .disabled(viewModel.isExporting)

                        if viewModel.proRAWParams.decoderVersion == nil,
                           let previewVer = viewModel.rawDecoderVersion {
                            let previewName = ProRAWDecoder.displayName(forDecoderVersion: previewVer)
                            if viewModel.isAutoRAW9ExportActive,
                               let exportVer = viewModel.exportRAWDecoderVersion {
                                let exportName = ProRAWDecoder.displayName(forDecoderVersion: exportVer)
                                infoRow(
                                    label: "Preview / Export",
                                    value: "\(previewName) → \(exportName)",
                                    accent: true
                                )
                            } else {
                                infoRow(label: "Preview / Export", value: previewName)
                            }
                        }
                    } else if let decoderName = viewModel.rawDecoderVersionDisplayName {
                        infoRow(
                            label: "RAW Decoder",
                            value: decoderName,
                            accent: true
                        )
                    }

                    if viewModel.supportedRAWDecoderVersions.count > 1 {
                        let supportedText = viewModel.supportedRAWDecoderVersions
                            .reversed()
                            .map { ProRAWDecoder.displayName(forDecoderVersion: $0) }
                            .joined(separator: ", ")
                        infoRow(label: "Supported Decoders", value: supportedText)
                    }

                    if let res = resolutionSummary {
                        infoRow(label: "Resolution", value: res)
                    }

                    if let colorInfo = colorProfileSummary {
                        infoRow(label: "Color Profile", value: colorInfo)
                    }

                    if viewModel.sourceKind.isRAW {
                        let wb = String(
                            format: "%.0f K · %+.0f",
                            viewModel.asShotTemperature,
                            viewModel.asShotTint
                        )
                        infoRow(label: "As-Shot WB", value: wb)
                        infoRow(
                            label: "Local Tone Map",
                            value: viewModel.isLocalToneMapSupported
                                ? String(localized: "Supported")
                                : String(localized: "Not Supported")
                        )
                    }
                }

                if hasCameraOrLensInfo {
                    Section("Camera & Lens") {
                        if let camera = cameraSummary {
                            infoRow(label: "Camera", value: camera)
                        }
                        if let lens = lensSummary {
                            infoRow(label: "Lens", value: lens)
                        }
                    }
                }

                if hasCaptureEXIF {
                    Section("Capture Settings") {
                        if let focal = focalLengthSummary {
                            infoRow(label: "Focal Length", value: focal)
                        }
                        if let aperture = apertureSummary {
                            infoRow(label: "Aperture", value: aperture)
                        }
                        if let shutter = shutterSummary {
                            infoRow(label: "Shutter Speed", value: shutter)
                        }
                        if let iso = isoSummary {
                            infoRow(label: "ISO", value: iso)
                        }
                        if let bias = exposureBiasSummary {
                            infoRow(label: "Exposure Bias", value: bias)
                        }
                        if let date = dateTakenSummary {
                            infoRow(label: "Date Taken", value: date)
                        }
                    }
                } else {
                    Section {
                        Text("No camera EXIF metadata found in this image.")
                            .font(.caption)
                            .foregroundStyle(DarkroomTheme.textSecondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(DarkroomTheme.background)
            .navigationTitle("Photo Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func infoRow(
        label: LocalizedStringKey,
        value: String,
        accent: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(DarkroomTheme.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(accent ? .semibold : .regular))
                .foregroundStyle(accent ? DarkroomTheme.accent : DarkroomTheme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
    }

    private var sourceFormatLabel: String {
        switch viewModel.sourceKind {
        case .appleProRAW:
            return String(localized: "Apple ProRAW")
        case .bayerRAW:
            return String(localized: "Bayer RAW")
        case .standard:
            return String(localized: "Standard Image")
        case .sample:
            return String(localized: "Test Chart")
        }
    }

    private var resolutionSummary: String? {
        guard viewModel.nativeWidth > 0, viewModel.nativeHeight > 0 else { return nil }
        let mp = Double(viewModel.nativeWidth * viewModel.nativeHeight) / 1_000_000.0
        return String(format: "%d × %d (%.1f MP)", viewModel.nativeWidth, viewModel.nativeHeight, mp)
    }

    private var colorProfileSummary: String? {
        let profile = metadata?.profileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = metadata?.colorModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (profile?.isEmpty == false ? profile : nil, model?.isEmpty == false ? model : nil) {
        case (let p?, let m?):
            return "\(p) (\(m))"
        case (let p?, nil):
            return p
        case (nil, let m?):
            return m
        case (nil, nil):
            return nil
        }
    }

    private var cameraSummary: String? {
        let make = metadata?.cameraMake?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = metadata?.cameraModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMake = (make?.isEmpty == false) ? make : nil
        let cleanModel = (model?.isEmpty == false) ? model : nil
        switch (cleanMake, cleanModel) {
        case (let mk?, let md?):
            if md.localizedCaseInsensitiveContains(mk) {
                return md
            }
            return "\(mk) \(md)"
        case (nil, let md?):
            return md
        case (let mk?, nil):
            return mk
        case (nil, nil):
            return nil
        }
    }

    private var lensSummary: String? {
        let model = metadata?.lensModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model, !model.isEmpty {
            return model
        }
        let make = metadata?.lensMake?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let make, !make.isEmpty {
            return make
        }
        return nil
    }

    private var hasCameraOrLensInfo: Bool {
        cameraSummary != nil || lensSummary != nil
    }

    private var focalLengthSummary: String? {
        guard let fl = metadata?.focalLength, fl.isFinite, fl > 0 else {
            if let eq = metadata?.focalLengthIn35mm, eq.isFinite, eq > 0 {
                return String(format: "%.0f mm (35mm eq.)", eq)
            }
            return nil
        }
        let base: String
        if abs(fl.rounded() - fl) < 0.05 {
            base = String(format: "%.0f mm", fl)
        } else {
            base = String(format: "%.1f mm", fl)
        }
        if let eq = metadata?.focalLengthIn35mm, eq.isFinite, eq > 0, abs(eq - fl) > 1.0 {
            return "\(base) (\(String(format: "%.0f mm eq.", eq)))"
        }
        return base
    }

    private var apertureSummary: String? {
        guard let f = metadata?.fNumber, f.isFinite, f > 0 else { return nil }
        if abs((f * 10).rounded() - f * 10) < 0.05 {
            return String(format: "f/%.1f", f)
        }
        return String(format: "f/%.2f", f)
    }

    private var shutterSummary: String? {
        guard let t = metadata?.exposureTime, t.isFinite, t > 0 else { return nil }
        if t < 0.5 {
            let denom = max(1, Int((1.0 / t).rounded()))
            return "1/\(denom) s"
        }
        if abs(t.rounded() - t) < 0.05 {
            return String(format: "%.0f s", t)
        }
        return String(format: "%.1f s", t)
    }

    private var isoSummary: String? {
        guard let iso = metadata?.isoSpeed, iso.isFinite, iso > 0 else { return nil }
        return "ISO \(Int(iso.rounded()))"
    }

    private var exposureBiasSummary: String? {
        guard let ev = metadata?.exposureBias, ev.isFinite else { return nil }
        if abs(ev) < 0.01 {
            return "0.0 EV"
        }
        return String(format: "%+.1f EV", ev)
    }

    private var dateTakenSummary: String? {
        guard let raw = metadata?.dateTimeOriginal?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        // EXIF standard format is "YYYY:MM:DD HH:MM:SS" -> replace first two colons with dashes.
        if raw.count >= 10 {
            let dateEnd = raw.index(raw.startIndex, offsetBy: 10)
            let datePart = raw[..<dateEnd].replacingOccurrences(of: ":", with: "-")
            return datePart + raw[dateEnd...]
        }
        return raw
    }

    private var hasCaptureEXIF: Bool {
        focalLengthSummary != nil
            || apertureSummary != nil
            || shutterSummary != nil
            || isoSummary != nil
            || exposureBiasSummary != nil
            || dateTakenSummary != nil
    }
}
