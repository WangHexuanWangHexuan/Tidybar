// Mesure l'ouverture d'une app cachée, sans toucher la souris.
//   defaults write com.local.tidybar trialMode -bool true   (une fois, puis relancer Tidybar)
//   swift tools/essai.swift PasteNow 1.0             ouvre la vraie liste, y choisit PasteNow après 1 s
//   swift tools/essai.swift PasteNow 1.0 raccourci   pareil, en ouvrant la liste comme ⌥⌘B
//   swift tools/essai.swift PasteNow 1.0 souris      pareil, par de vrais clics sur « … » puis sur la ligne
//   swift tools/essai.swift PasteNow 1.0 annule      survole PasteNow, puis ferme la liste sans choisir
//   swift tools/essai.swift rien 0.1 rafale          ouvre et ferme la liste sans choisir, sans attendre la suite
//   swift tools/essai.swift Caffeine 1.0 souris      si la liste est déjà ouverte : clique dans celle-ci
//   swift tools/essai.swift ferme                    ferme la liste restée ouverte
//   swift tools/essai.swift icones                   sort ou range les icônes, comme ⌥ clic
//   swift tools/essai.swift etat                     note la position de chaque icône
//   swift tools/essai.swift photo                    photographie la barre dans ~/Library/Logs/Tidybar-barre.png
//   swift tools/essai.swift largeur 60               élargit Tidybar, pour cacher Météo ; 1 pour revenir
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard let app = arguments.first else {
    print("usage : swift tools/essai.swift <app|etat|icones|photo|largeur|ferme> [secondes] [raccourci|souris|annule|rafale]")
    exit(1)
}
let delay = arguments.count > 1 ? arguments[1] : "1.0"
let way = arguments.count > 2 ? arguments[2] : ""
let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tidybar.log")
let before = (try? Data(contentsOf: log))?.count ?? 0
DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.local.tidybar.trial"), object: nil,
                                                            userInfo: ["app": app, "delay": delay, "way": way], deliverImmediately: true)
let short = ["etat", "icones", "photo", "largeur", "ferme"].contains(app)
if way == "rafale" { exit(0) }   // sans attendre la fin : pour enchaîner des clics très rapides
Thread.sleep(forTimeInterval: short ? 0.6 : 1.8 + (Double(delay) ?? 1))
let after = (try? Data(contentsOf: log)) ?? Data()
print(String(decoding: after.dropFirst(before), as: UTF8.self))
