import SwiftUI
import SOLBELibrary

@main
struct SOLBEMacApp: App {
    @State private var viewModel = EditorViewModel()

    var body: some Scene {
        Window("SOLBE", id: "main") {
            ControlsDockView(viewModel: viewModel, selectedTab: .constant(.film))
                .preferredColorScheme(.dark)
                .tint(DarkroomTheme.accent)
        }
    }
}
