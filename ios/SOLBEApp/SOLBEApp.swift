import SwiftUI

@main
struct SOLBEApp: App {
    @State private var viewModel = EditorViewModel()

    var body: some Scene {
        WindowGroup {
            DarkroomRootView(viewModel: viewModel)
                .preferredColorScheme(.dark)
                .tint(DarkroomTheme.accent)
        }
    }
}
