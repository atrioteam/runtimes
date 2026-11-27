#!/bin/bash
#
# Genera il certificato https del proxy con mkcert, valido per tutti gli host *.localhost
# dichiarati nelle label traefik dei container (anche fermi), più traefik.localhost.
#
# Va rieseguito quando si aggiunge un progetto (dopo il primo "docker compose up"):
#   <runtimes>/proxy/cert.sh
#
# Requisiti, una volta sola:
#   sudo apt install mkcert libnss3-tools && mkcert -install
# (mkcert -install registra la CA locale nel sistema e nei browser: chrome, firefox)
#

set -e

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DYNAMIC="$DIR/dynamic"

command -v mkcert >/dev/null || {
    echo "ERRORE: mkcert non installato. Esegui: sudo apt install mkcert libnss3-tools && mkcert -install" >&2
    exit 1
}
[ -f "$(mkcert -CAROOT)/rootCA.pem" ] || {
    echo "ERRORE: CA di mkcert non presente. Esegui: mkcert -install" >&2
    exit 1
}

# host delle regole Host(`...`) nelle label di tutti i container, solo *.localhost
HOSTS=$(docker ps -a --format '{{.Labels}}' \
    | grep -oE 'Host\(`[^`]+`\)' \
    | sed -E 's/^Host\(`(.*)`\)$/\1/' \
    | grep -E '\.localhost$' \
    | sort -u)
HOSTS=$(printf '%s\ntraefik.localhost\n' "$HOSTS" | grep -v '^$' | sort -u)

# shellcheck disable=SC2086
mkcert -cert-file "$DYNAMIC/local.pem" -key-file "$DYNAMIC/local-key.pem" $HOSTS

# traefik ricarica la configurazione dinamica quando cambia un file della cartella:
# tls.yaml viene "toccato" perché rilegga anche i certificati
touch "$DYNAMIC/tls.yaml"

echo
echo "Certificato generato per $(wc -w <<< "$HOSTS") host."
