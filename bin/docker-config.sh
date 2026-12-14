#!/bin/bash
#
# Configura l'ambiente docker di un progetto PHP:
# - web server (apache | nginx)
# - versione di php
# - database (mysql | mariadb) e relativa versione
# - database di testing (opzionale, nello stesso container db)
#
# Uso, dalla root del progetto e nella shell HOST:
#   <runtimes>/bin/docker-config.sh [--framework=laravel|symfony|none]
# oppure tramite il wrapper del progetto (es. .setup/docker.sh), che scarica questo repo.
#
# Il framework viene rilevato in automatico (artisan -> laravel, bin/console o symfony.lock -> symfony,
# altrimenti none); le parti specifiche (.env dell'applicazione, db di testing, note finali)
# sono in frameworks/<framework>.sh.
#
# I template usati sono quelli della cartella templates/ accanto a questo script.
#
# File rigenerati da zero a partire dai template templates/<web server>/
# (pensato per il bootstrap di un nuovo progetto: eventuali modifiche a questi file vanno perse):
# - docker-compose.yaml
# - docker/provision/web.dockerfile
# - docker/nginx/default.conf     (solo con nginx)
#
# Altri file copiati:
# - docker/provision/*.sh         (da templates/provision/, sovrascritti se diversi)
# - docker/php/php.ini            (da templates/php/, solo se manca)
#
# Aggiorna inoltre il file .env (creandolo da .env.example se manca). Al bootstrap (.env mancante
# o senza COMPOSE_PROJECT_NAME) chiede il nome del progetto e imposta COMPOSE_PROJECT_NAME,
# COMPOSE_LABELS, COMPOSE_PMA_LABELS, DB_DATABASE, DB_USERNAME (e GH_AUTH_TOKEN, se il .env non è versionato).
# Aggiunge le variabili usate da docker-compose.yaml che mancano, copiandole da .env.example
# o da templates/env/docker.env. Le variabili usate più in alto come ${...} vengono spostate prima del
# primo utilizzo (docker compose e Laravel leggono il .env dall'alto).
#

# exit on error
set -e

# root del progetto: la cartella corrente
ROOT="$(pwd)"
COMPOSE_FILE="$ROOT/docker-compose.yaml"
DOCKERFILE="$ROOT/docker/provision/web.dockerfile"
NGINX_CONF="$ROOT/docker/nginx/default.conf"
ENV_FILE="$ROOT/.env"
ENV_EXAMPLE="$ROOT/.env.example"
PHP_INI="$ROOT/docker/php/php.ini"

# repo runtimes: la cartella che contiene bin/ (questo script), templates/ e frameworks/
RUNTIMES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMPLATES_DIR="$RUNTIMES_DIR/templates"
FRAMEWORKS_DIR="$RUNTIMES_DIR/frameworks"
# provenienza dei template, indicata nei file generati (il wrapper passa repo@commit)
# (valorizzata dal wrapper quando runtimes è una copia temporanea scaricata da github)
RUNTIMES_SOURCE_SET="$RUNTIMES_SOURCE"
RUNTIMES_SOURCE="${RUNTIMES_SOURCE:-copia locale $RUNTIMES_DIR}"

# versioni proposte
PHP_VERSIONS=(8.5 8.4 8.3 8.2 8.1 8.0 7.4)
MYSQL_VERSIONS=(8.4 8.0 5.7)
# (versioni LTS)
MARIADB_VERSIONS=(11.8 11.4 10.11 10.6)

# tag disponibili per l'immagine dev-php (fallback se il registry non risponde)
DEV_PHP_FALLBACK_APACHE="5.6 7.2 7.3 7.4 8.0 8.1 8.2 8.3 8.4 8.5"
DEV_PHP_FALLBACK_FPM="7.4 8.0 8.1 8.2 8.3 8.4 8.5"


###################################################################
# argomenti
###################################################################

FRAMEWORK=
for arg in "$@"; do
    case "$arg" in
        --framework=*) FRAMEWORK="${arg#*=}" ;;
        -h|--help) sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "ERRORE: argomento non riconosciuto: $arg" >&2; exit 1 ;;
    esac
done


###################################################################
# helpers
###################################################################

die() {
    echo "ERRORE: $*" >&2
    exit 1
}

# ask_choice "domanda" default opzione1 opzione2 ...
# stampa su stdout l'opzione scelta
ask_choice() {
    local question="$1" default="$2"
    shift 2
    local options=("$@") i answer

    {
        echo
        echo "$question"
        for i in "${!options[@]}"; do
            if [ "${options[$i]}" = "$default" ]; then
                echo "  $((i + 1))) ${options[$i]} (default)"
            else
                echo "  $((i + 1))) ${options[$i]}"
            fi
        done
    } >&2

    while true; do
        read -r -p "Scelta [invio = $default]: " answer
        answer="${answer:-$default}"

        # numero di menu
        if [[ "$answer" =~ ^[0-9]+$ ]] && [ "$answer" -ge 1 ] && [ "$answer" -le "${#options[@]}" ]; then
            echo "${options[$((answer - 1))]}"
            return
        fi

        # valore digitato direttamente (es. "8.2" o "nginx")
        for i in "${options[@]}"; do
            if [ "$i" = "$answer" ]; then
                echo "$answer"
                return
            fi
        done

        # versione non in lista ma con formato valido (es. 8.1 per mysql)
        if [[ "$answer" =~ ^[0-9]+\.[0-9]+$ ]] && [[ ! "${options[0]}" =~ ^[a-z] ]]; then
            echo "$answer"
            return
        fi

        echo "Valore non valido." >&2
    done
}

confirm() {
    local answer
    read -r -p "$1 [s/N]: " answer
    [[ "$answer" =~ ^[sSyY]$ ]]
}

# stampa un template sostituendo i segnaposto, con in testa la provenienza
render() {
    [ -f "$1" ] || die "template non trovato: $1"
    echo "# generato da docker-config.sh ($RUNTIMES_SOURCE)"
    sed -e "s/{{PHP_VERSION}}/$PHP/g" -e "s/{{DB_ENGINE}}/$DB_ENGINE/g" -e "s/{{DB_VERSION}}/$DB_VERSION/g" "$1"
}

# modifiche al file .env e agli altri file, per il riepilogo finale
ENV_CHANGES=()
FILE_CHANGES=()

# valore di una variabile nel file .env (senza virgolette)
env_get() {
    grep -m1 -E "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2- | sed -E 's/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/'
}

# nasconde i valori sensibili nel riepilogo
env_display() {
    if [[ "$1" =~ (TOKEN|PASSWORD|SECRET|_KEY) ]] && [ -n "$2" ]; then
        echo "***"
    else
        echo "${2:-(vuoto)}"
    fi
}

# env_set CHIAVE valore: sostituisce la variabile (o la aggiunge in fondo) e registra la modifica
env_set() {
    local key="$1" value="$2" old tmp
    # valore senza le virgolette esterne, per confronto e riepilogo
    local plain="$(sed -E 's/^"(.*)"$/\1/' <<< "$value")"

    if grep -qE "^$key=" "$ENV_FILE"; then
        old=$(env_get "$key")
        [ "$old" = "$plain" ] && return 0
        tmp=$(mktemp)
        K="$key" V="$value" awk '!done && index($0, ENVIRON["K"] "=") == 1 { print ENVIRON["K"] "=" ENVIRON["V"]; done = 1; next } { print }' "$ENV_FILE" > "$tmp"
        cat "$tmp" > "$ENV_FILE"
        rm -f "$tmp"
        ENV_CHANGES+=("$key: $(env_display "$key" "$old") -> $(env_display "$key" "$plain")")
    else
        env_append "$key=$value"
        ENV_CHANGES+=("$key: aggiunta = $(env_display "$key" "$plain")")
    fi
}

# aggiunge una riga in fondo al .env, sotto un'intestazione comune
# (l'intestazione usata dalle versioni precedenti, in .setup/docker.sh, vale come esistente)
ENV_APPEND_HEADER="# aggiunte da docker-config.sh (atrioteam/runtimes)"
env_append() {
    if ! grep -qF "$ENV_APPEND_HEADER" "$ENV_FILE" && ! grep -qF "# aggiunte da .setup/docker.sh" "$ENV_FILE"; then
        # garantisce l'a capo finale prima di accodare
        [ -s "$ENV_FILE" ] && [ -n "$(tail -c1 "$ENV_FILE")" ] && echo >> "$ENV_FILE"
        printf '\n%s\n' "$ENV_APPEND_HEADER" >> "$ENV_FILE"
    fi
    echo "$1" >> "$ENV_FILE"
}

# sposta le variabili definite dopo una riga che le usa (es. COMPOSE_PROJECT_NAME aggiunta in fondo
# e DB_HOST=${COMPOSE_PROJECT_NAME}_db più in alto) subito prima del primo utilizzo:
# docker compose e Laravel leggono il .env dall'alto e non risolverebbero il riferimento
env_hoist() {
    local key def ref tmp
    for key in $(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$ENV_FILE" | tr -d '=' | sort -u); do
        def=$(grep -n -m1 -E "^$key=" "$ENV_FILE" | cut -d: -f1)
        # primo utilizzo come ${KEY}, escluse le righe di commento
        ref=$(grep -n -m1 -E "^[^#]*\\\$\{$key\}" "$ENV_FILE" | cut -d: -f1)
        [ -n "$ref" ] && [ "$ref" -lt "$def" ] || continue
        tmp=$(mktemp)
        D="$def" R="$ref" L="$(sed -n "${def}p" "$ENV_FILE")" \
            awk 'NR == ENVIRON["D"] { next } NR == ENVIRON["R"] { print ENVIRON["L"] } { print }' "$ENV_FILE" > "$tmp"
        cat "$tmp" > "$ENV_FILE"
        rm -f "$tmp"
        ENV_CHANGES+=("$key: spostata prima della riga che la usa")
    done
}

# versioni php disponibili per l'immagine dev-php nella variante indicata (apache | fpm),
# lette dal registry (es. ghcr.io) con un token anonimo
dev_php_versions() {
    local variant="$1" registry="${DEV_PHP_IMAGE%%/*}" repo="${DEV_PHP_IMAGE#*/}" token tags fallback
    token=$(curl -fsS --max-time 5 "https://$registry/token?scope=repository:$repo:pull" 2>/dev/null \
        | grep -oE '"token": *"[^"]+"' | cut -d'"' -f4) || true
    tags=$(curl -fsS --max-time 5 -H "Authorization: Bearer $token" "https://$registry/v2/$repo/tags/list?n=1000" 2>/dev/null \
        | grep -oE "\"[0-9]+\.[0-9]+-$variant\"" \
        | grep -oE '[0-9]+\.[0-9]+' | sort -uV | tr '\n' ' ') || true
    if [ "$variant" = fpm ]; then
        fallback="$DEV_PHP_FALLBACK_FPM"
    else
        fallback="$DEV_PHP_FALLBACK_APACHE"
    fi
    echo "${tags:-$fallback}"
}


###################################################################
# template e framework
###################################################################

for f in apache/docker-compose.yaml apache/web.dockerfile nginx/docker-compose.yaml nginx/web.dockerfile nginx/default.conf php/php.ini env/docker.env; do
    [ -f "$TEMPLATES_DIR/$f" ] || die "template non trovato: templates/$f ($RUNTIMES_SOURCE)"
done

[ -f "$ROOT/composer.json" ] || {
    echo "La cartella corrente ($ROOT) non sembra la root di un progetto PHP (manca composer.json)."
    confirm "Continuo comunque?" || exit 0
}

if [ -z "$FRAMEWORK" ]; then
    if [ -f "$ROOT/artisan" ]; then
        FRAMEWORK=laravel
    elif [ -f "$ROOT/bin/console" ] || [ -f "$ROOT/symfony.lock" ]; then
        FRAMEWORK=symfony
    else
        FRAMEWORK=none
    fi
fi
[ -f "$FRAMEWORKS_DIR/$FRAMEWORK.sh" ] || die "framework non supportato: $FRAMEWORK (v. $FRAMEWORKS_DIR)"

# interfaccia degli adattatori (frameworks/<framework>.sh), che possono ridefinire:
# - FW_ENV_VERSIONED=1         il .env è versionato: GH_AUTH_TOKEN non viene chiesto (va esportato nella shell)
# - fw_env_project PROGETTO    bootstrap: variabili dell'applicazione legate al nome del progetto
# - fw_env_db                  connessione al db (motore e versione in $DB_ENGINE, $DB_VERSION)
# - fw_testing_env             valori di TESTING_DB_* (solo con db di testing abilitato)
# - fw_files                   altri file dell'applicazione (es. phpunit.xml), con $TESTING = si | no
# - fw_notes                   note finali
# per le modifiche: env_set CHIAVE valore, env_get CHIAVE, FILE_CHANGES+=("file (descrizione)")
FW_ENV_VERSIONED=
fw_env_project() { :; }
fw_env_db() { :; }
fw_testing_env() {
    [ -n "$(env_get TESTING_DB_DATABASE)" ] || env_set TESTING_DB_DATABASE "$(env_get DB_DATABASE)_test"
    [ -n "$(env_get TESTING_DB_USERNAME)" ] || env_set TESTING_DB_USERNAME "$(env_get DB_USERNAME)"
    [ -n "$(env_get TESTING_DB_PASSWORD)" ] || env_set TESTING_DB_PASSWORD "$(env_get DB_PASSWORD)"
}
fw_files() { :; }
fw_notes() { :; }

# shellcheck source=/dev/null
source "$FRAMEWORKS_DIR/$FRAMEWORK.sh"


###################################################################
# rilevamento configurazione attuale
###################################################################

# immagine dev-php (es. ghcr.io/atrioteam/dev-php), letta dal template apache
DEV_PHP_IMAGE=$(sed -nE 's/^FROM ([^:]+):.*/\1/p' "$TEMPLATES_DIR/apache/web.dockerfile" | head -1)

# (se docker-compose.yaml non esiste vengono proposti i default)

if grep -qE '^  nginx:' "$COMPOSE_FILE" 2>/dev/null; then
    CURRENT_SERVER=nginx
else
    CURRENT_SERVER=apache
fi

CURRENT_PHP=$(grep -oE '^FROM [^:]+:[0-9]+\.[0-9]+' "$DOCKERFILE" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+$' || true)
CURRENT_PHP="${CURRENT_PHP:-8.4}"

CURRENT_DB=$(grep -oE 'image: *(mysql|mariadb):[0-9.]+' "$COMPOSE_FILE" 2>/dev/null | head -1 | sed -E 's/image: *//' || true)
CURRENT_DB_ENGINE="${CURRENT_DB%%:*}"
CURRENT_DB_ENGINE="${CURRENT_DB_ENGINE:-mysql}"
CURRENT_DB_VERSION="${CURRENT_DB##*:}"
CURRENT_DB_VERSION="${CURRENT_DB_VERSION:-8.0}"

# bootstrap: .env mancante o senza COMPOSE_PROJECT_NAME (es. .env versionato di symfony)
BOOTSTRAP=
if [ ! -f "$ENV_FILE" ] || [ -z "$(env_get COMPOSE_PROJECT_NAME)" ]; then
    BOOTSTRAP=1
fi

# database di testing: attivo se TESTING_DB_DATABASE è valorizzata (al bootstrap proposto di default)
if [ -n "$BOOTSTRAP" ] || [ -n "$(env_get TESTING_DB_DATABASE)" ]; then
    CURRENT_TESTING=si
else
    CURRENT_TESTING=no
fi

echo "Framework: $FRAMEWORK (template di $RUNTIMES_SOURCE)"
echo "Configurazione attuale: $CURRENT_SERVER, php $CURRENT_PHP, $CURRENT_DB_ENGINE $CURRENT_DB_VERSION, db di testing: $CURRENT_TESTING"


###################################################################
# domande
###################################################################

SERVER=$(ask_choice "Web server?" "$CURRENT_SERVER" apache nginx)

# variante dell'immagine dev-php: apache, oppure php-fpm dietro nginx
if [ "$SERVER" = nginx ]; then
    VARIANT=fpm
else
    VARIANT=apache
fi
AVAILABLE=$(dev_php_versions "$VARIANT")

while true; do
    PHP=$(ask_choice "Versione di PHP? (puoi anche digitarla, es. 8.2)" "$CURRENT_PHP" "${PHP_VERSIONS[@]}")

    if [[ " $AVAILABLE " != *" $PHP "* ]]; then
        echo "L'immagine $DEV_PHP_IMAGE non ha il tag $PHP-$VARIANT (disponibili: $AVAILABLE)." >&2
        echo "Scegli un'altra versione." >&2
        continue
    fi
    break
done

DB_ENGINE=$(ask_choice "Database?" "$CURRENT_DB_ENGINE" mysql mariadb)

if [ "$DB_ENGINE" = mariadb ]; then
    DB_VERSIONS=("${MARIADB_VERSIONS[@]}")
else
    DB_VERSIONS=("${MYSQL_VERSIONS[@]}")
fi

# se si cambia motore, la versione attuale non ha senso come default
if [ "$DB_ENGINE" = "$CURRENT_DB_ENGINE" ]; then
    DB_DEFAULT="$CURRENT_DB_VERSION"
else
    DB_DEFAULT="${DB_VERSIONS[0]}"
fi

DB_VERSION=$(ask_choice "Versione di $DB_ENGINE?" "$DB_DEFAULT" "${DB_VERSIONS[@]}")

TESTING=$(ask_choice "Database di testing (nello stesso container db)?" "$CURRENT_TESTING" si no)

# bootstrap: chiede i dati specifici del progetto
PROJECT=
GH_TOKEN=
if [ -n "$BOOTSTRAP" ]; then
    # default: nome della cartella senza dominio (es. "mareno.it" -> "mareno")
    PROJECT_DEFAULT=$(basename "$ROOT" | cut -d. -f1 | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g')

    echo
    echo "Nuovo progetto (.env mancante o senza COMPOSE_PROJECT_NAME)."
    while true; do
        read -r -p "Nome del progetto (minuscole, numeri, - e _) [invio = $PROJECT_DEFAULT]: " PROJECT
        PROJECT="${PROJECT:-$PROJECT_DEFAULT}"
        [[ "$PROJECT" =~ ^[a-z0-9][a-z0-9_-]*$ ]] && break
        echo "Valore non valido." >&2
    done

    if [ -z "$FW_ENV_VERSIONED" ]; then
        read -r -s -p "GH_AUTH_TOKEN (input nascosto, invio = da compilare dopo): " GH_TOKEN
        echo
    fi
fi


###################################################################
# controlli
###################################################################

# vincolo php in composer.json (es. "^8.4" -> 8.4)
COMPOSER_PHP=$(grep -oE '"php": *"[^"]+"' "$ROOT/composer.json" 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)
if [ -n "$COMPOSER_PHP" ] && [ "$(printf '%s\n%s\n' "$COMPOSER_PHP" "$PHP" | sort -V | head -1)" != "$COMPOSER_PHP" ]; then
    echo
    echo "ATTENZIONE: composer.json richiede php >= $COMPOSER_PHP, hai scelto $PHP."
    echo "Ricordati di adeguare il vincolo \"php\" in composer.json e di rieseguire composer update."
fi

# cambio database/versione con dati esistenti
if [ "$DB_ENGINE:$DB_VERSION" != "$CURRENT_DB_ENGINE:$CURRENT_DB_VERSION" ] && [ -n "$(ls -A "$ROOT/docker/data/mysql" 2>/dev/null)" ]; then
    echo
    echo "ATTENZIONE: docker/data/mysql contiene già dati creati con $CURRENT_DB_ENGINE $CURRENT_DB_VERSION."
    if [ "$DB_ENGINE" != "$CURRENT_DB_ENGINE" ]; then
        echo "I file di dati di mysql e mariadb NON sono compatibili: il container non si avvierà."
    else
        echo "Il downgrade (e i salti di più versioni, es. 5.7 -> 8.4) NON sono supportati: il container potrebbe non avviarsi."
    fi
    echo "In quel caso esporta il db, svuota docker/data/mysql e reimporta."
fi

# il provisioning del db gira solo al primo avvio (cartella dati vuota)
TESTING_MANUAL=
if [ "$TESTING" = si ] && [ "$CURRENT_TESTING" = no ] && [ -n "$(ls -A "$ROOT/docker/data/mysql" 2>/dev/null)" ]; then
    TESTING_MANUAL=1
fi

echo
echo "Nuova configurazione: $SERVER, php $PHP, $DB_ENGINE $DB_VERSION, db di testing: $TESTING"
[ -n "$PROJECT" ] && echo "Progetto: $PROJECT"
echo "docker-compose.yaml, web.dockerfile e (con nginx) default.conf verranno rigenerati da zero"
echo "con i template di $RUNTIMES_SOURCE; i file docker/provision/*.sh diversi da quelli di runtimes verranno sovrascritti."
if [ -f "$ENV_FILE" ]; then
    echo "Il file .env verrà aggiornato (riepilogo delle modifiche al termine)."
elif [ -f "$ENV_EXAMPLE" ]; then
    echo "Il file .env non esiste: verrà creato da .env.example."
else
    echo "Il file .env non esiste: verrà creato."
fi
confirm "Procedo?" || { echo "Annullato."; exit 0; }


###################################################################
# docker/provision/web.dockerfile e docker/nginx/default.conf
###################################################################

mkdir -p "$(dirname "$DOCKERFILE")"
render "$TEMPLATES_DIR/$SERVER/web.dockerfile" > "$DOCKERFILE"

if [ "$SERVER" = nginx ]; then
    mkdir -p "$(dirname "$NGINX_CONF")"
    render "$TEMPLATES_DIR/nginx/default.conf" > "$NGINX_CONF"
fi


###################################################################
# docker/provision/*.sh e docker/php/php.ini
###################################################################

# script di provisioning: allineati alla versione di runtimes
PROVISION_CHANGES=()
for src in "$TEMPLATES_DIR"/provision/*; do
    dst="$ROOT/docker/provision/$(basename "$src")"
    cmp -s "$src" "$dst" && continue
    cp "$src" "$dst"
    PROVISION_CHANGES+=("docker/provision/$(basename "$src")")
done

# php.ini è personale (di solito ignorato da git): creato solo se manca
# (senza il file, docker al primo avvio crea una cartella vuota al suo posto)
PHP_INI_CREATED=
if [ -d "$PHP_INI" ]; then
    rmdir "$PHP_INI" 2>/dev/null || true
fi
if [ ! -e "$PHP_INI" ]; then
    mkdir -p "$(dirname "$PHP_INI")"
    cp "$TEMPLATES_DIR/php/php.ini" "$PHP_INI"
    PHP_INI_CREATED=1
fi

# dati del db e php.ini personale fuori da git: le regole che mancano vengono aggiunte a docker/.gitignore
# (quelle già presenti altrove, es. nel .gitignore della root, restano valide)
DOCKER_GITIGNORE="$ROOT/docker/.gitignore"
DOCKER_GITIGNORE_ADDED=()
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    for rule in "/data:docker/data/mysql" "/php/php.ini:docker/php/php.ini"; do
        git -C "$ROOT" check-ignore -q "${rule#*:}" && continue
        mkdir -p "$(dirname "$DOCKER_GITIGNORE")"
        [ -s "$DOCKER_GITIGNORE" ] && [ -n "$(tail -c1 "$DOCKER_GITIGNORE")" ] && echo >> "$DOCKER_GITIGNORE"
        echo "${rule%%:*}" >> "$DOCKER_GITIGNORE"
        DOCKER_GITIGNORE_ADDED+=("${rule%%:*}")
    done
fi


###################################################################
# docker-compose.yaml
###################################################################

render "$TEMPLATES_DIR/$SERVER/docker-compose.yaml" > "$COMPOSE_FILE"

# rimuove la config nginx se si torna ad apache
if [ "$SERVER" = apache ] && [ -f "$NGINX_CONF" ]; then
    rm -f "$NGINX_CONF"
    rmdir "$(dirname "$NGINX_CONF")" 2>/dev/null || true
fi


###################################################################
# .env
###################################################################

ENV_CREATED=
if [ ! -f "$ENV_FILE" ]; then
    if [ -f "$ENV_EXAMPLE" ]; then
        cp "$ENV_EXAMPLE" "$ENV_FILE"
    else
        : > "$ENV_FILE"
    fi
    ENV_CREATED=1
fi

# dati del progetto (solo al bootstrap)
if [ -n "$BOOTSTRAP" ]; then
    DB_NAME="${PROJECT//-/_}"
    env_set COMPOSE_PROJECT_NAME "$PROJECT"
    env_set COMPOSE_LABELS "\"traefik.http.routers.${PROJECT}_web.rule=Host(\`$PROJECT.localhost\`)\""
    env_set COMPOSE_PMA_LABELS "\"traefik.http.routers.${PROJECT}_pma.rule=Host(\`db.$PROJECT.localhost\`)\""
    env_set DB_DATABASE "$DB_NAME"
    env_set DB_USERNAME "${DB_NAME}_usr"
    [ -n "$GH_TOKEN" ] && env_set GH_AUTH_TOKEN "$GH_TOKEN"
    fw_env_project "$PROJECT"
fi

# variabili usate da docker-compose.yaml senza valore di default (es. ${COMPOSE_WEB_PORT}),
# copiate da .env.example o, in mancanza, da templates/env/docker.env
ENV_MISSING=()
for key in $(grep -oE '\$\{[A-Z0-9_]+\}' "$COMPOSE_FILE" | tr -d '${}' | sort -u); do
    grep -qE "^$key=" "$ENV_FILE" && continue
    line=$(grep -m1 -E "^$key=" "$ENV_EXAMPLE" 2>/dev/null || true)
    from=.env.example
    if [ -z "$line" ]; then
        line=$(grep -m1 -E "^$key=" "$TEMPLATES_DIR/env/docker.env" || true)
        from=runtimes
    fi
    if [ -n "$line" ]; then
        env_append "$line"
        ENV_CHANGES+=("$key: aggiunta da $from = $(env_display "$key" "${line#*=}")")
    else
        ENV_MISSING+=("$key")
    fi
done

# connessione al db dell'applicazione
fw_env_db

# database di testing (creato da docker/provision/mysql.sh se TESTING_DB_DATABASE è valorizzata)
if [ "$TESTING" = si ]; then
    fw_testing_env
else
    [ -z "$(env_get TESTING_DB_DATABASE)" ] || env_set TESTING_DB_DATABASE ""
fi

# riferimenti ${...} a variabili definite più in basso
env_hoist

# altri file dell'applicazione
fw_files


###################################################################
# fine
###################################################################

echo
echo "Fatto (template di $RUNTIMES_SOURCE). File aggiornati:"
echo "  - docker-compose.yaml"
echo "  - docker/provision/web.dockerfile"
[ "$SERVER" = nginx ] && echo "  - docker/nginx/default.conf"
[ ${#PROVISION_CHANGES[@]} -gt 0 ] && printf '  - %s (allineato a runtimes)\n' "${PROVISION_CHANGES[@]}"
[ -n "$PHP_INI_CREATED" ] && echo "  - docker/php/php.ini (creato)"
[ ${#DOCKER_GITIGNORE_ADDED[@]} -gt 0 ] && echo "  - docker/.gitignore (aggiunte: ${DOCKER_GITIGNORE_ADDED[*]})"
[ ${#FILE_CHANGES[@]} -gt 0 ] && printf '  - %s\n' "${FILE_CHANGES[@]}"

echo
if [ -n "$ENV_CREATED" ]; then
    echo "File .env creato. Modifiche:"
else
    echo "Modifiche al file .env:"
fi
if [ ${#ENV_CHANGES[@]} -eq 0 ]; then
    echo "  (nessuna)"
else
    printf '  - %s\n' "${ENV_CHANGES[@]}"
fi
if [ ${#ENV_MISSING[@]} -gt 0 ]; then
    echo
    echo "ATTENZIONE: variabili usate da docker-compose.yaml non definite né in .env né nei default:"
    printf '  - %s\n' "${ENV_MISSING[@]}"
fi
if [ -n "$BOOTSTRAP" ]; then
    if [ -n "$FW_ENV_VERSIONED" ]; then
        echo "Il .env è versionato: GH_AUTH_TOKEN va esportato nella shell (es. in ~/.zshrc), non scritto nel .env."
    elif [ -z "$GH_TOKEN" ]; then
        echo "Ricordati di valorizzare GH_AUTH_TOKEN nel .env (necessario per i pacchetti privati atrioteam)."
    fi
    echo "Verifica il resto del .env (porte COMPOSE_*_PORT se hai altri progetti attivi, DB_PASSWORD...)."
    echo
    # con il wrapper del progetto runtimes è una copia temporanea: si indica il percorso generico
    if [ -n "$RUNTIMES_SOURCE_SET" ]; then
        CERT_SH="<copia locale di atrioteam/runtimes>/proxy/cert.sh"
    else
        CERT_SH="$RUNTIMES_DIR/proxy/cert.sh"
    fi
    # porta host del web server (es. 8080 da COMPOSE_WEB_PORT=8080:80)
    WEB_PORT=$(env_get COMPOSE_WEB_PORT | cut -d: -f1)
    echo "Con il proxy di runtimes (proxy/) il sito è su http(s)://$PROJECT.localhost: dopo il primo avvio"
    echo "dei container rigenera il certificato https con $CERT_SH"
    echo "Senza proxy (es. su mac) il sito è su http://localhost:${WEB_PORT:-<porta>} (porta host di COMPOSE_WEB_PORT)."
fi

echo
echo "Ricrea i container con:"
echo "  docker compose down --remove-orphans && docker compose up -d --build"

if [ -n "$TESTING_MANUAL" ]; then
    echo
    echo "Il db esiste già, quindi il db di testing non verrà creato in automatico. Dopo aver ricreato i container esegui:"
    echo "  docker compose exec db bash /docker-entrypoint-initdb.d/mysql.sh"
fi

fw_notes
