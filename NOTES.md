# Notes techniques

Ce que Tidybar a appris de macOS 27 en le mesurant. Apple ne documente presque rien de tout cela : une mise à jour peut le changer.

## Durées
Du relâchement du bouton de la souris à l'apparition du panneau, sur un MacBook à encoche :

| Cas | Première version | Maintenant |
|---|---|---|
| Un ordre direct suffit (la plupart des apps) | | 49 à 211 ms |
| L'icône doit être sortie (Météo) | 631 ms | 83 à 275 ms |
| Il faut un vrai clic (PasteNow) | 540 à 1 326 ms | 144 à 298 ms |

Causes de la lenteur, par ordre d'importance :
1. Une liste ouverte depuis la file principale (`DispatchQueue.main` ou `Task`) : `NSMenu` la bloque jusqu'à sa fermeture. Toujours passer par
   `showList`, qui utilise la boucle d'événements (`RunLoop.main.perform`).
2. `NSMenu` ne donne le choix que 350 ms après le relâchement, le temps de faire clignoter la ligne. `watchButton` regarde le bouton toutes les 4 ms
   et ferme la liste lui-même.
3. Des attentes inutiles, et des relectures complètes de la barre (35 à 60 ms chacune).

## Mesurer
```bash
defaults write com.local.tidybar trialMode -bool true
killall Tidybar; sleep 1; open /Applications/Tidybar.app
swift tools/essai.swift PasteNow 1.0             # ouvre la vraie liste et y choisit PasteNow après 1 s
swift tools/essai.swift PasteNow 1.0 souris      # pareil, par de vrais clics
swift tools/essai.swift PasteNow 1.0 annule      # survole, puis ferme sans choisir
swift tools/essai.swift ferme                    # ferme la liste restée ouverte
swift tools/essai.swift etat                     # position de chaque icône, écran par écran
bash tools/temoins.sh                            # 14 sortes d'icônes : à refaire après chaque mise à jour de macOS
```
Les durées s'écrivent dans `~/Library/Logs/Tidybar.log`. À la fin : `defaults delete com.local.tidybar trialMode`, puis relancer Tidybar.

## Comment une app s'ouvre
Trois façons (`OpenMethod`), retenues par app dans les réglages (`openMethods2`, `switches`, `needsIcon2`) :
- `press` : ordre direct (`AXPress`) à l'icône, toujours cachée. Rien ne bouge, et le panneau s'ouvre sous les « … ».
- `revealPress` : sortir l'icône derrière le rideau, puis ordre direct. Pour Météo.
- `revealClick` : sortir l'icône, puis vrai clic, curseur caché. Pour PasteNow et les apps qui attendent un événement de souris. Le
  panneau s'ouvre alors à l'endroit de l'icône, souvent à gauche de l'encoche.

Une app inconnue reçoit d'abord un ordre direct, puis un vrai clic si rien ne se passe : 1,6 à 2,7 s, les deux premières fois
seulement.

**Interrupteurs.** Certaines apps s'allument et s'éteignent sans rien ouvrir. Caffeine est connue d'avance (`knownSwitches`), les autres
sont reconnues au changement de leur dessin (`switches`). Il leur faut souvent un vrai clic, qui ferme la liste : `flip` la ferme sous sa
propre image figée (`ListStill`), clique, puis la rouvre à la même place. L'utilisateur ne voit que l'icône changer.

**Un clic simulé pouvait se perdre** (1 sur 8, 1 sur 4 dans des essais très rapides), sans que rien ne le dise : il tombait dans notre propre vitre (`MouseShield`), qui retient la souris pendant
que les icônes glissent. macOS met parfois plus de 20 ms à changer la taille d'une fenêtre, et le passage tout juste rouvert ne l'était pas encore.
Le passage reste donc ouvert depuis la recherche de l'icône jusqu'au clic (`toClick`), et `click` demande à macOS ce qu'il toucherait juste avant.
Vérifié ensuite : 30 bascules de suite, 30 réussies, aucun clic perdu. Par sécurité, `toggle` photographie aussi l'icône jusqu'à la voir changer
(`seesFlip`), et reclique une fois si elle ne change pas alors qu'elle le fait toujours (`flipDelays`). `Glyph.hasFlipped` ignore un glissement d'un
demi-point ; `differs`, non. Seul raté connu : changer de bureau dans la demi-seconde qui suit le choix. Le Dock recouvre alors la barre et prend le clic.

Dès qu'une ligne est survolée 50 ms, la barre est préparée derrière le rideau. Au choix, il ne reste qu'à presser ou cliquer.

## Ce qu'on a mesuré de macOS 27.3
### La barre
- `MenuBarAgent` dessine toutes les icônes dans une seule fenêtre : `CGWindowList`, l'astuce du séparateur de 10 000 points et la
  capture icône par icône ne servent plus à rien. On lit la barre par l'accessibilité de `MenuBarAgent`.
- Il y a **une fenêtre AX par bureau**, et rien n'indique laquelle est à l'écran : agir sur toutes. Une copie peut avoir **plus d'une
  seconde de retard**. Celle où notre icône a la taille attendue est à jour (`windowsUpToDate`) ; pour les autres, se fier à ce que
  Tidybar a fait (`arrowsToFold`). Lire l'icône visée et la nôtre dans la même copie. Leur ordre ne dit rien des bureaux (mesuré avec trois) :
  `BarCopies` apprend laquelle est à chacun, d'après la place de notre icône. Les positions y sont arrondies : ne s'en servir que pour des écarts.
- **La copie d'un bureau où l'utilisateur n'est pas retourné peut rester fausse pendant des heures**, et celle du bureau à l'écran peut ne donner presque
  aucun nom d'app. S'il n'y a qu'un bureau, c'est la seule : cinq apps sur sept manquaient dans la liste le 30 décembre. Le nom vient maintenant du
  système (`nameOf`). Compter les apps ne dit donc pas laquelle croire : prendre celle où notre icône est à sa vraie place (`onScreen`). Sinon,
  `recount` lit la mauvaise, attend 1,5 s à chaque ouverture, et Caffeine prend 650 ms au lieu de 230.
- Écran verrouillé : la barre ne répond plus rien. Tidybar se remet en place toute seule au déverrouillage.
- macOS annonce un changement de bureau (`activeSpaceDidChange`) 40 ms avant d'y mettre notre icône.
- Quand une autre app passe devant, macOS replie parfois la flèche lui-même. La presser à l'aveugle la redéplierait.
- **Plusieurs écrans** : macOS met les mêmes icônes sur chacun, avec la même largeur. Étirée, la nôtre laisserait un trou sur un écran sans
  encoche, où tout tient. Quand il y en a un, elle se réduit donc à 7 points et ne montre rien (`OwnIcon.isShown`), et c'est le cache large
  (`BandCover`) qui efface tout sur l'écran du Mac. macOS ne donne la place de notre icône que sur l'écran dont l'utilisateur se sert.
- **Avec un vrai grand écran** :
  - macOS ouvre le panneau d'une app sur l'écran dont la barre est active, même si l'on a cliqué sur les « … » de l'autre. Seul un vrai clic dans une
    barre change d'écran (`SLSSetActiveMenuBarDisplayIdentifier` répond 0 et ne fait rien) : `BandCover.takeOver` clique dans l'encoche, curseur
    caché, avant d'ouvrir la liste. 76 à 118 ms.
  - Quand on le branche, macOS l'annonce deux fois, jusqu'à cinq secondes d'écart, et notre icône saute aussitôt dessus. Elle est à la même distance du
    bord droit sur les deux écrans : le cache large sait d'avance où finir (`fromRight`), et reste posé d'une annonce à l'autre.
  - En arrivant sur un écran, notre icône est posée en deux ou trois fois, parfois 32 points à côté, et la dernière n'est pas toujours annoncée.
  - **En plein écran, macOS laisse alors la barre du Mac toujours visible.** Tidybar la croyait cachée, et la flèche s'y voyait sans arrêt.
    `fullKeepsBar` retient ce que macOS y fait, et le cache y reste, même quand l'utilisateur est sur un autre bureau.
  - **Au débranchement**, macOS range la barre pendant une seconde, et notre icône la traverse. Le cache large suit son écran, mais plus elle
    (`isLast`), et elle ne montre rien d'ici là (`isBlank`). Avant, les « … » partaient 260 points à droite et cachaient toutes les icônes pendant deux
    secondes : visible avec le vrai câble, jamais en simulation, car il passe par d'autres places.
  - macOS change l'écran du Mac de place 150 ms avant qu'AppKit l'apprenne (`CGDisplayBounds` le sait déjà) : `followScreen` le suit dès l'annonce 1328.
  - **Au branchement**, notre icône reste d'abord 200 points trop à gauche, et si l'utilisateur est sur l'autre écran, la copie de la barre peut rester
    ainsi : ne pas la croire si rien ne la suit de près (`isOwnInPlace`), ni notre icône pendant une demi-seconde (`isArranging`).
  - Toute petite, elle finit 5 points après le cache habituel. Les « … » sont au même endroit dans les deux caches, à 0,05 point près (`dotsAxis`).
  - L'écran du Mac change de place dans l'espace des écrans : retenir la fin des menus depuis son bord gauche (réglage `menus2`).
  - Si l'utilisateur est sur l'autre écran au lancement, rien ne dit quelle copie de la barre croire : une photo tranche (`settleDoubts`).
- **Quand notre icône ne s'étire pas**, ce qui dépasse dépend des menus de l'app de devant. Courts : la flèche est à gauche de notre icône, avec
  quelques icônes entre les deux. Longs : notre icône est elle aussi derrière la flèche. Dans les deux cas, tout ce qu'il faut cacher est à gauche
  du bord droit de notre icône.
- Quand une autre app passe devant, les icônes glissent 0,35 s par-dessus ses menus. `menuBarOwningApplication` retarde parfois : prendre
  `frontmostApplication` si c'est une app normale.
- Flèche : identifiant `menu-bar-overflow-indicator`, suivi de `-expanded` quand elle est dépliée. L'arbre AX annonce l'état final tout
  de suite, mais l'animation dure 350 à 365 ms pour déplier, 280 à 290 ms pour replier, et la flèche ne s'arrête vraiment qu'après 0,76 s (voir le
  ressort, plus bas). Une icône d'app comme Caffeine, tout à gauche, n'est trouvée
  par `AXUIElementCopyElementAtPosition` qu'à la fin : 300 à 390 ms, et 530 à 620 si la liste se ferme au même moment. Elle dépasse alors sa place de
  quelques points, et y revient. Ne pas abandonner avant : tout recommencer coûtait 500 ms à chaque bascule rapide.
- **Notre icône, étirée à 160 points, ne tient plus à côté de l'encoche** : macOS la range derrière sa flèche avec tout ce qui est à sa
  gauche. C'est ce qui garde Météo cachée. Réduite à 1 point, Météo revient dans la barre sans toucher à la flèche. Avec le rideau,
  une icône est sortie en 70 à 150 ms.
- **Place limitée** : au-delà de 505 à 540 points d'icônes cachées, la nôtre comprise, macOS oublie les plus à gauche, jamais la nôtre, la plus à
  droite. Elles reviennent quand la nôtre rétrécit (`recount`). Jusqu'au 30 décembre, Tidybar cessait de s'étirer à cette limite : cacher deux ou
  trois icônes de plus faisait revenir Météo dans la barre. Elle s'étire maintenant toujours. Vérifié avec six icônes témoins de plus : rien ne
  revient, la liste est complète, et une app oubliée s'ouvre en 0,3 s. Dans les 0,3 à 0,7 s qui suivent un changement de taille, une lecture est
  incomplète.
- L'icône d'une app n'est pas toujours un bouton : Downie met un élément sans type, et le groupe de Caffeine n'en montre aucun à trois
  niveaux. Une app ne voit pas sa propre icône cachée (`AXExtrasMenuBar` vide).
- Les éléments se repèrent par leur rang, et l'ordre change dès qu'une icône ou une pastille arrive. Un groupe est à macOS : vérifier à qui
  est ce qu'il contient (`holds`), sinon Tidybar vise la mauvaise icône. C'était la cause des ratés de Caffeine.
- **L'utilisateur modifie sa barre** (un « + » apparaît près du Centre de contrôle) : macOS montre toutes les icônes et enlève sa flèche.
  Tidybar n'y change rien (`isShowingAll`). Avant, notre icône s'étirait et rétrécissait deux fois par seconde. Sécurité : quatre
  changements en 20 s au plus.
- **Pastilles** (musique, « contournement des protections »…) : `AXLiveActivity`, identifiant `live-activity-pill-<app>`. Au moment où macOS
  en pose une, elle passe parfois pour une app : un programme d'Apple n'entre dans la liste que s'il est encore là 0,4 s plus tard.
- **macOS annule tout ⌘-glisser simulé** dans la barre, 40 ms après son début, même si le bouton et ⌘ sont bien enfoncés pour lui (six façons
  essayées le 30 décembre). Pour essayer une icône de plus à cacher, lancer une app témoin : son icône arrive tout à gauche.
- L'utilisateur choisit ce qui est caché en glissant une icône avec ⌘, à droite ou à gauche de la nôtre (essayé avec une app témoin). La
  liste suit : une icône devenue visible la quitte (`isVisible`).
- Les notifications de lancement de `NSWorkspace` ignorent les apps sans icône dans le Dock : observer `runningApplications`.

### Ouvrir
- **Un ordre direct peut ne pas trouver son icône** quand toutes viennent d'être rangées : faute de place, macOS a oublié les plus à gauche. `recallIcons` les
  fait revenir, toujours cachées, et l'ordre repart. Et si un ordre ne change rien au dessin d'un interrupteur, `checkOrder` retient qu'il veut un vrai clic.
- **Un panneau qui a besoin de son icône** se ferme dès qu'elle est rangée : regarder une demi-seconde après, pas plus tard. Au-delà, c'est l'utilisateur ou l'app
  qui l'a fermé, et recliquer le rouvrirait.
- Un ordre direct laisse `NSApp.currentEvent` vide : les apps qui regardent l'événement l'ignorent, comme PasteNow.
- Météo ne répond que par l'élément trouvé à sa place (`AXUIElementCopyElementAtPosition`), et son panneau se ferme si son icône est
  rangée (`needsIcon`).
- **Clic sans saut du curseur** (`MenuBarMover.click`) : cacher le curseur, cliquer, attendre 18 ms, mettre
  `CGSetLocalEventsSuppressionInterval` à 0, `CGWarpMouseCursorPosition`, puis un `mouseMoved` au point de départ. Chaque étape compte. Une app
  en arrière-plan ne peut cacher le curseur qu'avec la propriété `SetsCursorInBackground`.
- Avant un clic, demander à macOS ce qu'il toucherait (`MenuBarAX.spot`) : la **pastille d'activité** réagit au-delà de son dessin. La
  saisie rapide de Claude couvre tout l'écran, barre comprise : tant qu'elle est ouverte, aucun clic n'atteint la barre.
- Le panneau d'un dictionnaire (Eudic) referme, 0,3 s après sa fermeture, une liste ouverte au clavier : `openList` la rouvre, si
  l'utilisateur n'a touché à rien (`closedItself`).
- **Toucher le trackpad sans l'enfoncer** donne un clic si bref que `NSEvent.pressedMouseButtons`, lu toutes les 4 ms, ne le voit parfois
  pas. Il en reste l'événement (`hasTapped`). Au début, la liste se rouvrait quand l'utilisateur la fermait ainsi, et un choix
  sur huit prenait 350 ms de plus. Pour l'imiter : enfoncer et relâcher sans attendre entre les deux.
- `CGEventSource.secondsSinceLastEventType` a jusqu'à deux secondes de retard : bon pour attendre que le Mac soit au repos, pas pour savoir
  si l'utilisateur vient de cliquer (`ClickWatch`).

### Le plein écran
Au début, rien ne s'y ouvrait par ⌥⌘B. macOS y cache la barre, et la vitre qu'il met à la place (`MenuBarRevealShield`, couche 25)
reçoit tout : `AXUIElementCopyElementAtPosition` ne trouve plus les icônes, et un clic ne les atteint pas.
- **Faire revenir la barre** (`OwnIcon.callBar`) : ouvrir un menu sur notre propre icône, qui se ferme dans `menuWillOpen`. Rien ne se voit, le
  curseur ne bouge pas, et macOS rend la barre en 25 à 65 ms ; elle finit d'apparaître 0,16 s plus tard. Sans effet : un ordre direct à notre
  icône, un curseur simulé en haut de l'écran. `SLSSetMenuBarVisibilityOverrideOnDisplay` montre la barre, mais laisse la vitre.
- La barre rappelée repart comme après le menu de n'importe quelle app : parfois toute seule en une ou deux secondes, sinon quand le curseur
  monte puis redescend. Aucun geste imité sur place n'y change rien (cinq essayés).
- La flèche s'y retourne plus tard qu'ailleurs, jusqu'à 780 ms après l'ordre au lieu de 290. Levé trop tôt, le rideau laissait voir les « … »
  brouillés 0,13 s : il attend donc 0,45 s de plus (`untilStill`), sauf si macOS cache la barre entre-temps.
- Un plein écran créé depuis la dernière lecture n'est pas dans `lastBar` : la relire avant de déplier ou de replier.
- **Outlook** y ouvre son panneau sur un autre bureau, même avec un vrai clic : c'est sa limite. Tidybar le voit (`popupsAnywhere`), bipe une fois,
  et n'essaie pas un clic pour rien.
- **La tasse de Caffeine n'y est jamais dessinée** par macOS, sa place reste noire (`Glyph.isBlank`). Le clic marche quand même : la liste montre
  l'autre dessin déjà connu (`IconGallery.turnOver`).
- Ce que Tidybar y observe est trompeur (panneaux ailleurs, dessins absents) : elle n'y apprend ni façon d'ouvrir, ni interrupteur.

### L'écran
- **Pastille d'activité** (bleue, d'`AXVisualSupportAgent`) : elle s'allume quand une app utilise l'accessibilité, et s'éteint 72 à 79 s après la
  dernière fois. Elle devient alors une icône à droite de la flèche (des feuilles empilées et un curseur : « Contournement des protections système et des apps »), et tout glisse de 35 points. Au début, Tidybar relisait
  la barre à ce moment-là, ce qui rallumait la pastille : au repos, la flèche se voyait 1,4 s toutes les 76 s, sans fin. Donc :
  **au repos, ne jamais lire la barre**. macOS annonce le déplacement de notre icône dès le début (`OwnIcon.onMove`) : la flèche bouge
  d'autant, et le cache la suit (`ArrowCover.follow`).
- **Ouvrir la liste après une pause rallume cette pastille**, et tout glisse 60 à 100 ms plus tard. Le rideau photographiait la barre à ce moment-là : la
  pastille à moitié apparue et des restes de flèche restaient à l'écran tant que la liste était ouverte. Maintenant, si des icônes vont sortir
  (`willTakeOut`), Tidybar photographie la barre et pose le rideau **avant** de lire quoi que ce soit : la pastille et les icônes bougent ensemble derrière, et il n'y a
  rien à attendre. Le rideau s'efface alors en fondu, car la barre a changé (`isOld`), et `catchUp` a déjà remis les « … » à leur place. Dans les autres cas,
  `untilNothingSlides` attend la fin du glissement, et si la barre vient de bouger, `raiseCurtain` ne garde une photo que si la suivante est pareille.
- **Afficher la liste occupe Tidybar 30 à 200 ms**, et ce que macOS annonce entre-temps n'est entendu qu'après. Après une pause, la barre n'est donc
  lue qu'une fois la liste affichée : sinon la flèche partait sans que rien ne la suive.
- **Les icônes et la flèche glissent comme un ressort** (`BarSpring`), mesuré image par image : pulsation de 13,25 par seconde, amortissement de 0,85, à
  0,1 point près. Pour s'arrêter à un quart de point de sa place, la flèche met 0,5 s sur 35 points, et 0,76 s sur les 700 points d'un retournement.
  Le rideau se levait 0,4 s après l'ordre de replier : la flèche dépassait encore son cache, qui l'étirait en traits clairs. Rouvrir la liste à
  ce moment-là les figeait. `settledAt` attend maintenant le ressort.
- **Pendant un glissement**, un verre suit la flèche avec le même ressort (`SlideCover`). Il efface tout trait fin : il garde le plus sombre entre
  le fond et ce même fond pris 4,5 points à gauche et à droite (`compositingFilter` « darkenBlendMode », ou « lightenBlendMode » si la flèche est
  foncée, ce que dit `OwnIcon.isOnDark`). Cinq pièges :
  - une couche vivante ne prend rien au-delà de son bord : elle est donc plus large que ce qu'elle efface, avec une carte neutre sur ses deux bords ;
  - posé après le départ de la flèche, il laisse le cache habituel l'étirer pendant une ou deux images. `expectSlide` le pose d'avance quand la
    pastille va s'allumer (lecture après une pause) ou s'éteindre ;
  - macOS part 5 à 30 ms après son annonce, selon les fois. Le verre efface donc 8 points de plus de chaque côté : sans eux, la flèche dépassait derrière les
    « … » pendant 80 ms, trois fois sur cinq ;
  - l'icône de cette pastille paraît, ou s'efface, juste sous la flèche : à 4,5 points d'un trait, on trouvait alors cette icône, et des morceaux de flèche
    restaient. Pendant la première demi-seconde, le verre prend donc ses couleurs en haut et en bas de la barre (`Glass.bands`, comme le cache large) ;
  - le cache habituel ne doit revenir que 0,7 s après le départ. Avant, la pointe de la flèche en dépasse d'une fraction de point.
- **Dessins des icônes** (`IconGallery`), pour les interrupteurs seulement : `Glyph` détache l'icône sortie du fond d'écran. À l'ouverture de
  la liste, Tidybar les sort derrière le rideau si leur dessin manque ou date de plus d'une minute.
- **L'info-bulle qui « revient sans arrêt »** (Snipaste) : quand une icône sort, derrière le rideau, sous le curseur, son app
  apprend qu'il est entré. Tant que la liste est ouverte, elle n'apprend pas qu'il est reparti : son info-bulle le suit et reste à l'écran,
  parfois plus de 30 s. `BarCurtain` retient donc la souris partout où des icônes glissent (`shields`). Mesuré avec une main qui balaie la barre :
  8 ouvertures sur 10 sans cette protection, 0 sur 26 avec.
- Cette protection recouvre parfois les « … » : après une pause, la photo du rideau les montre à leur ancienne place, là où les icônes glissent. Un clic sur eux
  s'y perdait. `curtain.onClick` le leur transmet.
- Cette protection cache aussi les icônes à `AXUIElementCopyElementAtPosition`, qui répond alors « rien ». L'ouvrir sur l'icône visée
  (`BarCurtain.open`) pour la vérification et pour le clic, puis la refermer.
- **Point d'enregistrement** : chaque capture le montre environ 3 s et décale l'heure de 3 points. Ne capturer que si quelque chose a changé.
- **Le cache vivant** (`LensView`) : des `CABackdropLayer`, avec `windowServerAware`, et un filtre `CAFilter` de type
  `displacementMap`. macOS y redessine le fond à chaque image : ni capture, ni autorisation, ni retard. Une carte (`ArrowLens`) dit où
  prendre chaque pixel : à `inputAmount` × (rouge − `inputOffset.x`, vert − `inputOffset.y`) points de là, y vers le haut. Le bleu dit
  quelle part remplacer. Cinq pièges :
  - la carte doit avoir le profil de couleur exact de l'écran, sinon macOS convertit ses nombres, et les points visent à côté du trait ;
  - la photo de la flèche doit être prise quand elle ne glisse plus : il en faut deux de suite pareilles ;
  - mal placé, le cache abîme la flèche au lieu de l'effacer. Ce que macOS dit de la barre peut être à moitié à jour : `isSettled` vérifie que
    la flèche et notre icône rangée finissent au même endroit, et `refreshSoon` relit deux fois ;
  - chaque trait est remplacé par le fond à sa hauteur, à gauche et à droite : pendant F3, un bord horizontal traverse la barre ;
  - les points sont la couche du bas, et chaque couche a son `groupName`. Dans un groupe partagé, ils s'éteignaient d'un bureau à l'autre.
- **Mission Control** efface la barre en 250 ms. Au début, Tidybar retirait ses « … » dès la première image : la flèche se
  voyait 0,25 s à l'ouverture et 0,33 s à la fermeture. Maintenant le cache reste, et s'efface avec les icônes. Le Dock n'envoie plus ses signaux
  d'accessibilité : `BackdropObserver` écoute les annonces 1508, 1325 et 1326 du serveur de fenêtres, puis regarde les fenêtres de
  `WindowManager`. `Spaces Bar` et `ExposeShieldWindow` arrivent les premières ; `Event Shield Window`, là d'habitude, part quand l'ouverture
  est finie et revient 10 ms avant les icônes ; `ShowDesktopOverlay` est pour « Afficher le bureau ». Au trackpad, un geste retenu à mi-course
  ressemble à Mission Control ouvert : ne pas retirer le cache vivant, qui ne change rien à un fond uni. Il laisse seulement passer les clics.
- **En plein écran**, la barre est cachée dans une bande noire. Le cache vivant y est noir aussi, et suit la barre quand elle revient. Tant
  qu'elle est cachée, `MenuBarAgent` a là une fenêtre à la couche 25 ; elle part 17 ms avant que les icônes reviennent (`hidesBar`).
- **Deux caches vivants l'un sur l'autre vident les points.** Quand un plein écran se termine, macOS supprime son bureau et en ramène les fenêtres
  sur l'autre, 17 ms après avoir annoncé le changement. Le cache d'un plein écran s'éteint donc dès qu'on le quitte (`leave`), et part quand son
  bureau disparaît : annonce 1328 du serveur de fenêtres (`onDesktopGone`).
- **Le cache large** (`BandLens`) efface une bande entière de la barre : chaque colonne prend la couleur du haut et du bas de la barre, en fondu.
  - Prendre la couleur du bas à 3,75 points du bord : le bord en verre d'une liste ou d'un panneau ouvert recouvre les 2,5 derniers points. Prise
    plus bas, elle étirait ce bord en un trait clair à travers les « … ».
  - Pendant Mission Control, un bord horizontal traverse la barre : mélanger le haut et le bas y faisait un rectangle clair pendant 0,1 s, à
    l'ouverture et à la fermeture. Un second cache prend alors sa place (`SideLens`) : chaque pixel y prend la couleur du fond à sa hauteur, à gauche
    et à droite du cache. Il est toujours là, à 1 % d'opacité, sinon il mettrait une image de plus à paraître. Rien n'annonce Mission Control avant
    sa première image : 1508 (autre programme au premier plan) vient en même temps, ou pas du tout. Le haut de la barre est donc pris lui aussi à
    3,75 points du bord : cette première image n'y a encore rien changé.
  - En plein écran, garder le cache habituel : Mission Control rétrécit la fenêtre du cache avec tout le bureau, et `SideLens`, qui prend ses couleurs
    loin de là, ne les trouvait plus. La fenêtre `Fullscreen Backdrop` dit, dès la première image, qu'il se referme sur un plein écran : les « … » du
    bureau d'à côté ne doivent pas revenir.
  - Une carte étirée par `contentsCenter` est mélangée à ses colonnes voisines : il en faut trois pareilles au milieu.
  - Il ne sait pas où est la flèche : ses « … » sont dessinés par Tidybar. Ils s'effacent avec la barre pendant Mission Control, et reviennent quand
    `Event Shield Window` revient. `effectiveAppearance` met 0,4 s à suivre un changement de bureau : une couleur de points par bureau.
  - Un cache vivant met une à deux images à apparaître. Quand on débranche l'écran, le cache large reste donc posé 50 ms de plus, sous le petit
    (`dropBandSoon`) : sans cela, la flèche se voyait 25 ms.
  - Il ne doit pas effacer les menus de l'app : leur fin est demandée une fois par version de chaque app, et retenue (réglage `menus`).
- Le compilateur refuse `as? AXUIElement` et `as? AXValue` : passer par `CFGetTypeID`.

## Organisation
- `Sources/TidybarCore` : logique pure, testée. `OverflowModel` lit l'arbre, `BarCopies` sait à quel bureau est chaque copie, `ArrowLens` calcule les cartes du cache vivant, `BandLens` celles
  et `SideLens` celles du cache large, `ArrowEraser` dessine le cache figé, `Glyph` détache un dessin.
- `AppOpener` : prépare la barre, ouvre l'app, range. Tout passe par `session`, et la flèche ne bouge que par `move`, un mouvement à la fois.
- `OwnIcon` : notre icône et ses trois formes (normale, 1 point, étirée). Vide quand un écran sans encoche est branché.
- `IconGallery` : vrais dessins des icônes, pour la liste. `ListStill` : image figée de la liste, pendant une bascule.
- `ArrowCover` : fenêtre posée sur la flèche, qui montre les « … » : cache vivant (`LensView`), vérifié à l'écran par deux photos, ou
  dessin figé si macOS change ces fonctions un jour. `SlideCover` la remplace pendant que la flèche glisse. `BackdropObserver` dit si
  Mission Control est à l'écran, si la barre est cachée, et quand un bureau disparaît.
- `BandCover` : cache large, quand un écran sans encoche est branché. `ArrowCover` choisit entre les deux (`chooseCover`).
- `Desktops` : les bureaux, et comment mettre une fenêtre dans l'un d'eux. Fonctions de macOS non documentées.
- `BarCurtain` : image figée de la barre. `MouseShield` retient la souris, sauf sur l'icône visée. `BarCamera` : captures.
- `MenuBarAX` : accessibilité. `MenuBarMover` : souris simulée. `AppDelegate` : liste, menu, réglages, mode essai.

## Limites connues
- Les apps qui veulent un vrai clic s'ouvrent à l'endroit de leur icône, souvent à gauche de l'encoche.
- Fenêtres d'une app (⌃↓) : si un bord net du fond d'écran passe juste sous les « … », trois points très pâles y restent. Les effacer
  teinterait les « … » le reste du temps.
- Grand écran branché : les pastilles de macOS (musique, micro…) ne se voient alors pas sur l'écran du Mac, et la flèche s'y voit après ⌥ clic, quand
  les icônes sont sorties. Si l'app de devant a de très longs menus, la flèche de macOS peut paraître sur un petit écran sans encoche : Tidybar n'y cache
  rien. Quand F3 s'ouvre, un rectangle un peu plus clair ou plus foncé peut se voir une à deux images (30 à 50 ms) à gauche des « … ».
  Un bord en biais du fond d'écran y devient un léger trait vertical, et les « … » s'effacent un peu avant les icônes si Mission Control est ouvert
  lentement au trackpad.
- Au-delà de 280 points environ d'icônes cachées, macOS oublie les plus à gauche : elles restent dans la liste, et s'ouvrent 0,1 à 0,2 s plus tard.
- En plein écran : Outlook s'ouvre sur un autre bureau, la barre rappelée par ⌥⌘B reste parfois affichée jusqu'au prochain geste vers le haut de
  l'écran, et après ⌥ clic macOS déplie et replie parfois la flèche tout seul.
- AltTab et Xnip n'ont pas mis d'icône dans la barre pendant les essais : non vérifiées.
- L'app repose sur des fonctions de macOS qu'Apple ne documente pas. Si l'une disparaît, le clic et les « … » gardent un repli, mais
  pas la lecture de la barre.
- Sur un autre Mac, l'app doit y être compilée. Pour la donner toute prête, il faudrait un compte développeur Apple (notarisation).

## Sources
Thaw (github.com/thaw-app/Thaw) et Ice résolvent des problèmes proches. Ils ont aidé à comprendre macOS. Leur code, sous GPL-3.0, n'a pas été recopié.
