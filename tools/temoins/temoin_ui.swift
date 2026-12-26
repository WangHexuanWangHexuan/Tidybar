// Mêmes essais avec une icône fabriquée en SwiftUI (MenuBarExtra), la façon moderne.
import SwiftUI
let kind = Bundle.main.object(forInfoDictionaryKey: "TemoinType") as? String ?? ""
func note(_ s: String) {
    let c = DateFormatter(); c.dateFormat = "HH:mm:ss.SSS"
    if let h = FileHandle(forWritingAtPath: Bundle.main.object(forInfoDictionaryKey: "TemoinLog") as? String ?? "/dev/null") { h.seekToEndOfFile(); h.write("\(c.string(from: Date())) [\(kind)] \(s)\n".data(using: .utf8)!); h.closeFile() }
}
struct Content: View {
    var body: some View { Text("Témoin").frame(width: 200, height: 100).onAppear { note("fenêtre SwiftUI ouverte") }.onDisappear { note("fenêtre SwiftUI fermée") } }
}
struct MenuApp: App { var body: some Scene { MenuBarExtra("m", systemImage: "u.circle") { Text("Un"); Button("Deux") {} } } }
struct WindowApp: App { var body: some Scene { MenuBarExtra("w", systemImage: "w.circle") { Content() }.menuBarExtraStyle(.window) } }
@main struct Main { static func main() { note("prête"); kind == "ui-menu" ? MenuApp.main() : WindowApp.main() } }
