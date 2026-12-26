#!/bin/bash
# Banc d'essai : de petites apps qui mettent dans la barre chaque sorte d'icône courante. Les ouvre deux fois chacune depuis la
# liste de Tidybar, montre ce qui leur est arrivé, puis les quitte. Rien n'est installé : tout est dans .build/temoins.
#   bash tools/temoins.sh              toutes les sortes, en une minute et demie environ
#   bash tools/temoins.sh menu vue     seulement celles-là
# Il faut le mode essai (voir NOTES.md), et ne pas toucher à la souris pendant ce temps.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/temoins"; journal="$out/journal.txt"; tidybar="$HOME/Library/Logs/Tidybar.log"
[ $# -gt 0 ] || set -- menu bulle panneau fenetre lente evenement enfonce vue bouge deux bascule bascule-clic ui-menu ui-fenetre
mkdir -p "$out"; : > "$journal"
swiftc -O tools/temoins/temoin.swift -o "$out/temoin" &
swiftc -O -parse-as-library tools/temoins/temoin_ui.swift -o "$out/temoin_ui" &
swiftc -O tools/essai.swift -o "$out/essai" &
swiftc -O tools/temoins/oubli.swift -o "$out/oubli" &
wait
apps=()
finish() { for pid in "${apps[@]}"; do kill "$pid" 2>/dev/null || true; done; "$out/oubli"; }
trap finish EXIT
"$out/oubli"
for kind in "$@"; do
  app="$out/$kind.app/Contents"; mkdir -p "$app/MacOS"
  case "$kind" in ui-*) cp "$out/temoin_ui" "$app/MacOS/T";; *) cp "$out/temoin" "$app/MacOS/T";; esac
  cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.temoin.$kind</string><key>CFBundleName</key><string>Témoin $kind</string><key>CFBundleExecutable</key><string>T</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>TemoinType</key><string>$kind</string><key>TemoinLog</key><string>$journal</string></dict></plist>
PLIST
  "$app/MacOS/T" >/dev/null 2>&1 &   # lancée directement : avec « open », macOS demande des autorisations
  apps+=($!); disown; sleep 0.2
done
sleep 1.5; seen=$(wc -l < "$journal"); before=$(wc -l < "$tidybar")
for kind in "$@"; do
  # Tidybar essaie d'abord un ordre direct. Celles qui veulent un vrai clic prennent donc deux secondes, les premières fois.
  case "$kind" in lente) pause=2.7;; menu|bulle|panneau|fenetre|deux|ui-menu) pause=1.9;; *) pause=3.4;; esac
  # Après un interrupteur, la liste revient et reste ouverte : la refermer, sinon l'essai suivant ne ferait rien.
  for _ in 1 2; do "$out/essai" "Témoin $kind" 0.4 rafale; sleep "$pause"; "$out/essai" ferme 0 rafale; sleep 0.3; done
done
{ tail -n +$((seen + 1)) "$journal"; tail -n +$((before + 1)) "$tidybar" | grep -E "Témoin" | grep -v "essai" | sed 's/ /   ··· /'; } | sort
