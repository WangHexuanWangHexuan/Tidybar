#!/bin/bash
# Compile Tidybar, remplace l'app dans Applications et la lance.
#   bash install.sh                          signature simple, autorisations à redonner à chaque version
#   bash install.sh --garder-autorisations   certificat local créé une fois, autorisations conservées
# Si l'app installée porte déjà ce certificat et que la nouvelle ne peut pas l'avoir, rien n'est changé.
#   bash install.sh --signature-simple       installer quand même, en perdant les autorisations
set -euo pipefail
cd "$(dirname "$0")"
CERT="Tidybar Local"
INSTALLED="/Applications/Tidybar.app"
export TIDY_IDENTITY="-"

create_certificate() {
  local dir pass status=0
  dir=$(mktemp -d) || return 1
  pass=$(/usr/bin/openssl rand -hex 16) &&
  cat > "$dir/cert.cnf" <<CNF &&
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CERT
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 -config "$dir/cert.cnf" \
    -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null &&
  /usr/bin/openssl pkcs12 -export -name "$CERT" -inkey "$dir/key.pem" -in "$dir/cert.pem" \
    -out "$dir/id.p12" -passout "pass:$pass" &&
  security import "$dir/id.p12" -P "$pass" -T /usr/bin/codesign >/dev/null || status=1
  rm -rf "$dir"   # la clé ne reste que dans le trousseau
  return $status
}

# Identité que macOS retient pour les autorisations.
identity() { codesign -d -r- "$1" 2>/dev/null | grep designated || true; }

if security find-certificate -c "$CERT" >/dev/null 2>&1; then
  TIDY_IDENTITY="$CERT"
elif [ "${1:-}" = "--garder-autorisations" ]; then
  if create_certificate; then
    TIDY_IDENTITY="$CERT"
    echo "Certificat « $CERT » créé. Si macOS demande ton mot de passe, choisis « Toujours autoriser »."
  else
    echo "Le certificat n'a pas pu être créé : signature simple."
  fi
fi

if ! bash build.sh; then
  [ "$TIDY_IDENTITY" != "-" ] || exit 1
  echo "Nouvel essai avec la signature simple."
  TIDY_IDENTITY="-"
  bash build.sh
fi

old=$(identity "$INSTALLED")
new=$(identity Tidybar.app)
if [[ "$old" == *"certificate leaf"* && "$old" != "$new" && "${1:-}" != "--signature-simple" ]]; then
  echo "La nouvelle version n'a pas la même signature : rien n'est installé, et tes autorisations sont conservées."
  echo "Pour l'installer quand même, puis redonner les autorisations : bash install.sh --signature-simple"
  exit 1
fi
if [ -n "$old" ] && [ "$old" = "$new" ]; then
  kept=1
else
  kept=0
  # Les autorisations de l'ancienne version ne valent plus : on les efface AVANT de
  # remplacer l'app, tant que macOS la connaît encore.
  for service in Accessibility ScreenCapture; do
    tccutil reset "$service" com.local.tidybar || true
  done
fi
killall Tidybar 2>/dev/null || true
sleep 1
rm -rf "$INSTALLED"
mv Tidybar.app /Applications/
open "$INSTALLED"
if [ "$kept" = 1 ]; then
  echo "Tidybar est installée. Tes autorisations sont conservées."
else
  echo "Tidybar est installée. Autorise l'Accessibilité, puis l'Enregistrement de l'écran."
fi
