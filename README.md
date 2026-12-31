# Tidybar

![Tidybar : la liste s'ouvre sous « … », et un clic vide puis remplit la tasse de Caffeine](Ressources/demo.gif)

**English.** On macOS 27, menu bar icons that no longer fit are hidden behind an arrow. Tidybar replaces that arrow with a clean "…" and lists the hidden
apps. Pick one and its menu or panel usually opens in 0.1 to 0.3 seconds. The menu bar does not jump and the pointer does not move.

- Native Swift/AppKit app, no dependencies, about 6,200 lines, 75 unit tests.
- Works in full screen, across several desktops and with an external display.
- Apple does not document most of what this needs. How macOS behaves was measured on a real Mac, frame by frame: see [NOTES.md](NOTES.md) (in French).
- I decided what it should do, directed the work and tested it on my own Mac. The code was written with Claude Code, Anthropic's AI coding tool.

**Français.** Sur macOS 27, la barre des menus range derrière une flèche (» ou «) les icônes qui n'ont plus de place. Tidybar remplace
cette flèche par « … ». Un clic affiche la liste des apps cachées. Choisir une app ouvre son menu ou son panneau, sans que la
barre ni le curseur bougent.

- App native en Swift/AppKit, sans dépendance, environ 6 200 lignes et 75 tests.
- Marche en plein écran, avec plusieurs bureaux et avec un écran externe.
- Apple ne documente presque rien de ce qu'il faut pour y arriver. Tout a été mesuré sur un vrai Mac, image par image : voir [NOTES.md](NOTES.md).
- J'ai décidé de ce que l'app doit faire, dirigé le travail et fait les essais sur mon Mac. Le code a été écrit avec Claude Code, l'outil de programmation d'Anthropic.

## Installation
Il faut macOS 27, et Xcode ou ses « Command Line Tools ».
```bash
bash install.sh --garder-autorisations
```
Compile l'app, la met dans Applications et la lance. Elle est signée avec un certificat local, « Tidybar Local », créé une seule fois
dans ton trousseau : macOS reconnaît alors les versions suivantes, et les autorisations sont conservées. Le certificat ne sort pas du
Mac ; pour l'enlever, supprime « Tidybar Local » dans l'app Trousseaux d'accès.

Ensuite, `bash install.sh` suffit. Si la signature ne peut pas être la même, il s'arrête sans rien changer.

Sans certificat (`bash install.sh` dès la première fois), macOS voit chaque version comme une autre app, et les autorisations sont à
redonner à chaque fois.

## Autorisations
- **Accessibilité** (sur macOS 27 : « Contournement des protections système et des apps ») : lire la barre et ouvrir les icônes.
- **Enregistrement de l'écran** : dessiner les « … » sur la flèche, et figer la barre pendant une ouverture. Sans elle, on voit les
  icônes sortir et rentrer.

macOS montre alors un point à côté de l'heure, environ 3 secondes, quand Tidybar photographie la barre : à son lancement, à l'ouverture
de certaines apps, ou pour mettre à jour l'icône de celles qui s'allument et s'éteignent. Ces images restent en mémoire et ne sont
envoyées nulle part.

## Utilisation
- Clic sur « … », ou ⌥⌘B : la liste des apps cachées, par ordre alphabétique. Clic sur une app : son menu ou son panneau s'ouvre.
- Une app qui s'allume et s'éteint d'un clic, comme Caffeine, montre son icône de la barre. La liste reste à l'écran, et l'icône
  change : un clic remplit la tasse, un autre la vide. Clique ailleurs pour fermer la liste.
- ⌥ clic sur « … », ou « Montrer les icônes cachées dans la barre » : sort les icônes, comme la flèche de macOS. Le même geste les range.
- Réglages > « Remettre la flèche de macOS » : la flèche revient, et Tidybar se place à côté d'elle. La même ligne permet ensuite de la
  remplacer de nouveau.
- Réglages > « Lancer à l'ouverture de session » : Tidybar démarre avec le Mac.

Avec un écran externe sans encoche, toutes les icônes y restent visibles, comme sans Tidybar : les « … » ne se montrent que sur l'écran du Mac.
⌥⌘B ouvre la liste sur l'écran dont tu te sers.

En plein écran, ⌥⌘B marche aussi quand la barre est cachée : elle revient toute seule pour que l'app choisie s'ouvre.

Toutes les icônes à gauche de « … » sont cachées, même quand il y aurait la place de les montrer. Pour en garder une visible : sors les
icônes avec ⌥ clic, puis, en tenant ⌘, glisse-la parmi celles qui sont à droite des « … ». Pour la cacher de nouveau, glisse-la à gauche.

## Comment ça marche
Les « … » sont une petite fenêtre posée sur la flèche. macOS la recalcule à chaque image, comme ses effets de verre : elle suit donc la
barre quand Mission Control (F3) l'efface, ou quand le fond d'écran change. Avec un écran externe, elle s'élargit jusqu'à l'encoche et efface
aussi les icônes à gauche des « … ».

La plupart des apps répondent à un ordre direct, même cachées. D'autres veulent que leur icône soit dans la barre, ou un vrai clic.
Tidybar fige alors la barre avec une image, sort l'icône derrière, clique avec le curseur caché, puis range tout. La première fois,
Tidybar cherche ce qui marche, ce qui peut prendre deux secondes. Ensuite, elle s'en souvient.

En cas d'échec, les icônes restent visibles 10 secondes. Les durées et les détails sont dans `~/Library/Logs/Tidybar.log` (noms d'apps et
positions), avec une image de la barre, `Tidybar-barre.png`.

## Limites
- Certaines apps n'obéissent qu'à un vrai clic, comme PasteNow. Leur panneau s'ouvre à l'endroit de leur icône, souvent à gauche de
  l'encoche, et non sous les « … ».
- Avec un écran externe, les pastilles de macOS (musique, micro…) ne se voient que sur lui, et pas sur l'écran du Mac.
- En plein écran, quelques apps comme Outlook ouvrent leur panneau sur un autre bureau : c'est leur choix, même avec un vrai clic sur leur icône.
- Avec beaucoup d'icônes cachées (une dizaine ou plus), macOS oublie les plus à gauche. Elles restent dans la liste, et s'ouvrent un peu moins vite
  (environ 0,3 s).
- Tidybar reconnaît une app qui s'allume et s'éteint en la voyant changer. D'ici là, la liste montre son image habituelle.
- Tidybar s'appuie sur des fonctions de macOS qu'Apple ne documente pas : une mise à jour peut demander des corrections.
- Sur un autre Mac, il faut compiler l'app là-bas. Pour la distribuer toute prête, il faudrait un compte développeur Apple.

## Tests
```bash
swift test                # la logique
bash tools/temoins.sh     # l'ouverture de 14 sortes d'icônes, en vrai (demande le mode essai, voir NOTES.md)
```
