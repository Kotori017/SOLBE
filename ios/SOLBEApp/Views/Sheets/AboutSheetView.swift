import SwiftUI

struct AboutSheetView: View {
    @Environment(\.dismiss) private var dismiss

    private func license(_ title: String, _ filename: String) -> some View {
        DisclosureGroup {
            if let url = Bundle.main.url(forResource: filename, withExtension: nil),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                Text(verbatim: text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Text(verbatim: "⚠ " + filename)
            }
        } label: {
            Text(verbatim: title)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("About & Licenses").fontWeight(.semibold)
                Spacer()
                Button("Done") { dismiss() }
                    .frame(minHeight: 44)
            }
            .font(.system(size: 14))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: "SOLBE · Simulated Optics, Lens Bokeh & Emulsion")
                        .fontWeight(.semibold)
                    Text("SOLBE is an unofficial GPLv3 app based on spektrafilm by Andrea Volpato. His film and paper profiles and derived LUTs are licensed under CC BY-SA 4.0. The profiles are unchanged.")
                    Link("github.com/andreavolpato/spektrafilm", destination: URL(string: "https://github.com/andreavolpato/spektrafilm")!)
                    Link("CC BY-SA 4.0 · SPEKTRAFILM_LICENSE.txt", destination: URL(string: "https://github.com/andreavolpato/spektrafilm/blob/main/SPEKTRAFILM_LICENSE.txt")!)
                    Text("SOLBE converted Hanatos spectral data from spektrafilm to FP16. Filter data also comes from spektrafilm. Colour provided color tables including CIE, Stockman–Sharpe and Mallett–Yuksel data.")
                    Text("Optional models are separate. LaMa by advimman/lama and the Core ML conversion by john-rocky (Daisuke Majima) are under Apache 2.0. SOLBE converted the model to FP16, retaining 63 FP32 tensors, and packaged the compiled model as an Apple Archive. Apple Depth Pro 2 weights, including converted versions, are for non-commercial research only under the Apple Machine Learning Research Model license.")
                    Link("LaMa · Core ML", destination: URL(string: "https://huggingface.co/mlboydaisuke/LaMa-CoreML")!)
                    license("Third-party notices · Colour BSD 3-Clause", "THIRD_PARTY_NOTICES.md")
                    license("GPLv3", "LICENSE")
                    license("CC BY-SA 4.0", "SPEKTRAFILM_LICENSE.txt")
                    license("Apache 2.0", "APACHE-2.0.txt")
                    Text("Trademarks belong to their owners. SOLBE is independent and has no affiliation with them.")
                }
                .font(.system(size: 12))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
            }
        }
        .padding(.horizontal, 16)
        .tint(DarkroomTheme.accent)
    }
}
