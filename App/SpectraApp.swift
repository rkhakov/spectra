import SwiftUI

@main
struct SpectraApp: App {
    @State private var model = GameModel(audio: Audio())

    var body: some Scene {
        #if os(macOS)
        Window("Spectra", id: "game") {
            ContentView(model: model)
                .frame(minWidth: 460, minHeight: 620)
                .toolbar(removing: .title)
        }
        .defaultSize(width: 580, height: 780)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…", action: model.toggleSettings).keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button("New Game", action: model.newGame).keyboardShortcut("n")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Move", action: model.undo).keyboardShortcut("z").disabled(!model.canUndo)
            }
        }
        #else
        WindowGroup {
            ContentView(model: model)
        }
        #endif
    }
}
