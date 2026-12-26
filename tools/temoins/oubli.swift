// Fait oublier à Tidybar ce qu'elle a appris des apps témoins : chaque banc d'essai part de zéro, et ne laisse rien.
import Foundation
let settings = UserDefaults(suiteName: "com.local.tidybar")!
for key in ["openMethods2", "switches"] {
    settings.set((settings.dictionary(forKey: key) ?? [:]).filter { $0.key.hasPrefix("local.temoin.") == false }, forKey: key)
}
settings.set((settings.stringArray(forKey: "needsIcon2") ?? []).filter { $0.hasPrefix("local.temoin.") == false }, forKey: "needsIcon2")
