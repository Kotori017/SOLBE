import SwiftUI
import SpektrafilmCore

// MARK: - Film Stock Visual Metadata

enum StockVisualStyle {
    static func stripeColor(for stock: String, category: StockCategory) -> Color {
        switch stock {
        case "kodak_portra_160":
            return Color(red: 0.90, green: 0.72, blue: 0.32)
        case "kodak_portra_400":
            return Color(red: 0.93, green: 0.67, blue: 0.16)
        case "kodak_portra_800", "kodak_portra_800_push1", "kodak_portra_800_push2":
            return Color(red: 0.90, green: 0.56, blue: 0.14)
        case "kodak_gold_200":
            return Color(red: 0.95, green: 0.68, blue: 0.12)
        case "kodak_ultramax_400":
            return Color(red: 0.92, green: 0.48, blue: 0.14)
        case "kodak_ektar_100":
            return Color(red: 0.86, green: 0.24, blue: 0.19)
        case "kodak_verita_200d":
            return Color(red: 0.85, green: 0.43, blue: 0.24)
        case "kodak_ektachrome_100":
            return Color(red: 0.24, green: 0.58, blue: 0.88)
        case "kodak_kodachrome_64":
            return Color(red: 0.82, green: 0.22, blue: 0.20)
        case "fujifilm_pro_400h":
            return Color(red: 0.16, green: 0.67, blue: 0.44)
        case "fujifilm_c200":
            return Color(red: 0.22, green: 0.62, blue: 0.34)
        case "fujifilm_xtra_400":
            return Color(red: 0.18, green: 0.58, blue: 0.48)
        case "fujifilm_velvia_100":
            return Color(red: 0.56, green: 0.33, blue: 0.84)
        case "fujifilm_provia_100f":
            return Color(red: 0.18, green: 0.64, blue: 0.66)
        case "kodak_vision3_50d", "kodak_vision3_250d":
            return Color(red: 0.78, green: 0.28, blue: 0.24)
        case "kodak_vision3_200t", "kodak_vision3_500t":
            return Color(red: 0.70, green: 0.20, blue: 0.28)
        case "kodak_2383", "kodak_2393":
            return Color(red: 0.72, green: 0.24, blue: 0.28)
        case "fujifilm_crystal_archive_typeii":
            return Color(red: 0.20, green: 0.62, blue: 0.46)
        default:
            switch category {
            case .negative: return Color(red: 0.90, green: 0.65, blue: 0.18)
            case .positive: return Color(red: 0.45, green: 0.52, blue: 0.85)
            case .cine:     return Color(red: 0.76, green: 0.25, blue: 0.26)
            case .print:    return Color(red: 0.76, green: 0.62, blue: 0.40)
            }
        }
    }

    static func brandAndShortName(for summary: ProfileSummary) -> (brand: String, shortName: String) {
        let full = summary.name
        if full.hasPrefix("Kodak ") {
            return ("KODAK", String(full.dropFirst(6)).uppercased())
        }
        if full.hasPrefix("Fujifilm ") {
            return ("FUJIFILM", String(full.dropFirst(9)).uppercased())
        }
        if full.hasPrefix("Fuji ") {
            return ("FUJI", String(full.dropFirst(5)).uppercased())
        }
        return (summary.category == .print ? "PAPER" : "FILM", full.uppercased())
    }

    static func microTag(for summary: ProfileSummary) -> String {
        switch summary.category {
        case .negative:
            return "NEG"
        case .positive:
            return "POS"
        case .cine:
            return "CINE"
        case .print:
            return summary.support == "film" ? "CINE PRINT" : "PAPER"
        }
    }
}

// MARK: - Arrangement of the stock tiles

private struct StockTileSize: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        #if os(macOS)
        content.frame(maxWidth: .infinity).frame(height: 68)
        #else
        content.frame(width: width, height: 68)
        #endif
    }
}

#if os(macOS)
/// The film or paper in use; pressing it opens the list.
struct StockChoice: View {
    enum Kind { case film, paper }

    let kind: Kind
    @Binding var selectedStock: String

    private var summary: ProfileSummary? {
        let all = kind == .film ? ProfileRepository.shared.filmSummaries : ProfileRepository.shared.printSummaries
        return all.first { $0.stock == selectedStock }
    }

    var body: some View {
        PaletteChoice(selection: selectedStock) { open in
            if let summary {
                StockCartridgeTile(summary: summary, isSelected: true, action: open)
            } else {
                BypassFilmCartridgeTile(isSelected: true, action: open)
            }
        } cards: {
            switch kind {
            case .film: FilmStockStripView(selectedStock: $selectedStock)
            case .paper: PrintPaperStripView(selectedStock: $selectedStock)
            }
        }
    }
}
#endif

// MARK: - Horizontal Analog Film Stock Cartridge Strip

struct FilmStockStripView: View {
    @Binding var selectedStock: String

    @State private var categoryFilter: StockCategory? = nil

    private var filteredSummaries: [ProfileSummary] {
        let all = ProfileRepository.shared.filmSummaries
        guard let categoryFilter else { return all }
        return all.filter { $0.category == categoryFilter }
    }

    private let filterItems: [(category: StockCategory?, label: LocalizedStringKey)] = [
        (nil, "ALL"),
        (.negative, "NEG"),
        (.positive, "SLIDE"),
        (.cine, "CINE"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Film Stock")
                    .font(DarkroomFont.section)
                    .textCase(.uppercase)
                    .tracking(1.1)
                    .foregroundStyle(DarkroomTheme.textSecondary)

                Spacer()

                HStack(spacing: 2) {
                    ForEach(Array(filterItems.enumerated()), id: \.offset) { _, item in
                        let active = categoryFilter == item.category
                        Button {
                            DarkroomHaptics.tick()
                            withAnimation(.easeOut(duration: 0.14)) {
                                categoryFilter = item.category
                            }
                        } label: {
                            Text(item.label)
                                .font(.system(size: 10.5, weight: active ? .semibold : .regular, design: .monospaced))
                                .tracking(0.5)
                                .foregroundStyle(active ? DarkroomTheme.textPrimary : DarkroomTheme.textMuted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    active ? DarkroomTheme.elevated : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ScrollViewReader { proxy in
                CardStrip(minimum: 112) {
                    BypassFilmCartridgeTile(
                        isSelected: selectedStock == EditorViewModel.bypassFilmStockID
                    ) {
                        guard selectedStock != EditorViewModel.bypassFilmStockID else { return }
                        DarkroomHaptics.detent()
                        selectedStock = EditorViewModel.bypassFilmStockID
                    }
                    .id(EditorViewModel.bypassFilmStockID)

                    ForEach(filteredSummaries) { summary in
                        StockCartridgeTile(
                            summary: summary,
                            isSelected: summary.stock == selectedStock
                        ) {
                            guard selectedStock != summary.stock else { return }
                            DarkroomHaptics.detent()
                            selectedStock = summary.stock
                        }
                        .id(summary.stock)
                    }
                }
                .onAppear {
                    proxy.scrollTo(selectedStock, anchor: .center)
                }
                .onChange(of: selectedStock) { _, newStock in
                    withAnimation(.easeInOut(duration: 0.24)) {
                        proxy.scrollTo(newStock, anchor: .center)
                    }
                }
            }
        }
    }
}

struct PrintPaperStripView: View {
    @Binding var selectedStock: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Print Paper")
                .font(DarkroomFont.section)
                .textCase(.uppercase)
                .tracking(1.1)
                .foregroundStyle(DarkroomTheme.textSecondary)

            ScrollViewReader { proxy in
                CardStrip(minimum: 130) {
                    ForEach(ProfileRepository.shared.printSummaries) { summary in
                        StockCartridgeTile(
                            summary: summary,
                            isSelected: summary.stock == selectedStock
                        ) {
                            guard selectedStock != summary.stock else { return }
                            DarkroomHaptics.detent()
                            selectedStock = summary.stock
                        }
                        .id(summary.stock)
                    }
                }
                .onAppear {
                    proxy.scrollTo(selectedStock, anchor: .center)
                }
                .onChange(of: selectedStock) { _, newStock in
                    withAnimation(.easeInOut(duration: 0.24)) {
                        proxy.scrollTo(newStock, anchor: .center)
                    }
                }
            }
        }
    }
}

struct InstrumentStrip<ID: Hashable>: View {
    struct Option {
        let id: ID
        let title: LocalizedStringKey
        let tag: String
        let stripe: Color
    }

    let options: [Option]
    let bypassTag: String
    var bypassDisabled = false
    let selected: ID?
    let select: (ID?) -> Void
    @Environment(\.paletteColumns) private var paletteColumns

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if paletteColumns {
                    // Not lazy, so that all cards are there at once.
                    Grid(horizontalSpacing: 7, verticalSpacing: 7) {
                        ForEach(Array(stride(from: 0, to: options.count + 1, by: 2)), id: \.self) { first in
                            GridRow {
                                cell(first)
                                if first < options.count { cell(first + 1) } else { Color.clear.frame(height: 1) }
                            }
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) { cards }
                    }
                }
            }
            .onChange(of: selected, initial: true) { _, value in
                proxy.scrollTo(value)
            }
        }
        .paletteRow(CGFloat((options.count + 2) / 2) * 55 + 3)
    }

    /// The card at a place of the grid; the first one is None.
    @ViewBuilder private func cell(_ index: Int) -> some View {
        if index == 0 {
            card(nil).disabled(bypassDisabled).opacity(bypassDisabled ? 0.4 : 1)
        } else {
            card(options[index - 1])
        }
    }

    @ViewBuilder private var cards: some View {
        card(nil)
            .disabled(bypassDisabled)
            .opacity(bypassDisabled ? 0.4 : 1)
        ForEach(options, id: \.id) { option in
            card(option)
        }
    }

    private func card(_ option: Option?) -> some View {
        let active = selected == option?.id
        let stripe = option?.stripe ?? DarkroomTheme.textSecondary
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            if !active { select(option?.id) }
        } label: {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(stripe.opacity(active ? 1 : 0.65))
                    .frame(width: active ? 4.5 : 3.5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: option?.tag ?? bypassTag)
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(active ? stripe : DarkroomTheme.textSecondary)
                    Text(option?.title ?? "None")
                        .font(.system(size: option == nil ? 12 : 11.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(DarkroomTheme.textPrimary.opacity(active ? 1 : 0.8))
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.trailing, 10)
            }
            .frame(minWidth: option == nil ? 78 : 96, maxWidth: paletteColumns ? .infinity : nil, minHeight: paletteColumns ? 48 : 52, alignment: .leading)
            .background(active ? DarkroomTheme.elevated : DarkroomTheme.card)
            .clipShape(shape)
            .overlay(shape.strokeBorder(active ? Color.white.opacity(0.35) : DarkroomTheme.border,
                                        lineWidth: active ? 1 : 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .id(option?.id)
    }
}

private struct BypassFilmCartridgeTile: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let stripe = isSelected ? DarkroomTheme.textSecondary : DarkroomTheme.textMuted

        Button(action: action) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(stripe.opacity(isSelected ? 0.95 : 0.55))
                    .frame(width: isSelected ? 4.5 : 3.5)

                VStack(alignment: .leading, spacing: 2) {
                    Text("BYPASS")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(isSelected ? DarkroomTheme.textSecondary : DarkroomTheme.textMuted)
                        .lineLimit(1)

                    Text("None")
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? DarkroomTheme.textPrimary : DarkroomTheme.textPrimary.opacity(0.75))
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    Text(verbatim: "NO FILM")
                        .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                        .tracking(0.5)
                        .foregroundStyle(isSelected ? DarkroomTheme.accent : DarkroomTheme.textMuted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(StockTileSize(width: isSelected ? 118 : 106))
            .background(isSelected ? DarkroomTheme.elevated : DarkroomTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.white.opacity(0.32) : DarkroomTheme.border,
                        lineWidth: isSelected ? 1.0 : 0.5
                    )
            )
            .animation(.easeOut(duration: 0.16), value: isSelected)
        }
        .buttonStyle(.plain)
    }
}

private struct StockCartridgeTile: View {
    let summary: ProfileSummary
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let (brand, shortName) = StockVisualStyle.brandAndShortName(for: summary)
        let stripe = StockVisualStyle.stripeColor(for: summary.stock, category: summary.category)
        Button(action: action) {
            CartridgeCard(
                brand: brand, title: shortName, tag: StockVisualStyle.microTag(for: summary),
                stripes: [stripe], tagColor: stripe, traceStock: summary.stock,
                isSingleLine: summary.category == .print,
                width: summary.category == .print ? 168 : (isSelected ? 118 : 106), isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
    }
}

/// The look of a film or paper tile, also used for the Mac's stills.
struct CartridgeCard: View {
    let brand: String
    let title: String
    let tag: String
    /// From top to bottom; one for a film or paper.
    let stripes: [Color]
    /// The tag's color while selected.
    let tagColor: Color
    /// The film or paper whose curves are drawn behind the text.
    let traceStock: String
    let isSingleLine: Bool
    var width: CGFloat = 118
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(stripes.indices, id: \.self) { Rectangle().fill(stripes[$0]) }
            }
            .opacity(isSelected ? 1.0 : 0.72)
            .frame(width: isSelected ? 4.5 : 3.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: brand)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(isSelected ? DarkroomTheme.textSecondary : DarkroomTheme.textMuted)
                    .lineLimit(1)

                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? DarkroomTheme.textPrimary : DarkroomTheme.textPrimary.opacity(0.75))
                    .lineLimit(isSingleLine ? 1 : 2)
                    .minimumScaleFactor(isSingleLine ? 0.65 : 1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                Text(verbatim: tag)
                    .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(isSelected ? tagColor : DarkroomTheme.textMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(StockTileSize(width: width))
        .background {
            DensityTraces.stocks[traceStock]
                .padding(.leading, 26)
                .padding(.trailing, 5)
                .padding(.vertical, 9)
                .mask(LinearGradient(colors: [.clear, .white.opacity(0.28), .white],
                                     startPoint: .leading, endPoint: .trailing))
                .opacity(isSelected ? 0.68 : 0.44)
        }
        .background(isSelected ? DarkroomTheme.elevated : DarkroomTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.white.opacity(0.32) : DarkroomTheme.border,
                    lineWidth: isSelected ? 1.0 : 0.5
                )
        )
        .animation(.easeOut(duration: 0.16), value: isSelected)
    }
}
