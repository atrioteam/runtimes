#!/bin/bash
#
# Configura PHPStan (Larastan) e php-cs-fixer in un progetto Laravel che gira con docker compose:
# - installa nel container i pacchetti che mancano (composer require --dev):
#   larastan/larastan, friendsofphp/php-cs-fixer
# - copia le configurazioni da templates/quality/laravel/, solo se il progetto non ne ha già una:
#   phpstan.neon.dist, .php-cs-fixer.dist.php
# - genera phpstan-baseline.neon se manca (gli errori già presenti non vengono segnalati,
#   quelli nuovi sì)
# - aggiunge al .gitignore .php-cs-fixer.cache e phpstan.neon (configurazione locale), se git
#   non li ignora già
#
# Non sovrascrive nulla e si può rilanciare: fa solo i passi che mancano.
#
# Uso, dalla root del progetto e nella shell HOST, con i container avviati:
#   <runtimes>/bin/php-quality.sh
# oppure tramite un wrapper che scarica questo repo.
# Servizio docker compose con PHP: web (altro nome: PHP_SERVICE=<servizio> ...)
#

# exit on error
set -e

# root del progetto: la cartella corrente
ROOT="$(pwd)"

# repo runtimes: la cartella che contiene bin/ (questo script) e templates/
RUNTIMES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QUALITY_TEMPLATES="$RUNTIMES_DIR/templates/quality/laravel"
RUNTIMES_SOURCE="${RUNTIMES_SOURCE:-copia locale $RUNTIMES_DIR}"

PHP_SERVICE="${PHP_SERVICE:-web}"

die() {
    echo "ERRORE: $*" >&2
    exit 1
}

# comando nel container php, dalla cartella di lavoro del container (la root del progetto)
in_container() {
    docker compose exec -T "$PHP_SERVICE" "$@"
}

# riepilogo finale
DONE=()
NOTES=()


###################################################################
# controlli
###################################################################

[ -f "$ROOT/composer.json" ] || die "composer.json non trovato: lanciare lo script dalla root del progetto"
[ -f "$ROOT/artisan" ] || die "progetto non Laravel (manca artisan): i template sono pensati per Laravel (Larastan)"
docker compose version >/dev/null 2>&1 || die "docker compose non disponibile"
docker compose ps --status running --services 2>/dev/null | grep -qx "$PHP_SERVICE" \
    || die "il servizio docker compose \"$PHP_SERVICE\" non è avviato (docker compose up -d), poi rilanciare"

echo "Template: $RUNTIMES_SOURCE"
echo


###################################################################
# pacchetti
###################################################################

has_package() {
    grep -qE "\"$1\"[[:space:]]*:" "$ROOT/composer.json"
}

PACKAGES=()
if has_package larastan/larastan; then
    :
elif has_package nunomaduro/larastan; then
    NOTES+=("nunomaduro/larastan è il vecchio nome di Larastan e il template include vendor/larastan/larastan/extension.neon: conviene passare a larastan/larastan (composer remove --dev nunomaduro/larastan && composer require --dev larastan/larastan)")
else
    PACKAGES+=(larastan/larastan)
fi
has_package friendsofphp/php-cs-fixer || PACKAGES+=(friendsofphp/php-cs-fixer)

if [ ${#PACKAGES[@]} -gt 0 ]; then
    echo "Installazione nel container: ${PACKAGES[*]}"
    in_container composer require --dev --no-interaction "${PACKAGES[@]}"
    DONE+=("composer require --dev ${PACKAGES[*]}")
    echo
fi


###################################################################
# configurazioni
###################################################################

# copy_config <file del template> <file del progetto> [<altri nomi accettati dallo strumento>...]
copy_config() {
    local template="$QUALITY_TEMPLATES/$1" target="$2" name
    [ -f "$template" ] || die "template non trovato: templates/quality/laravel/$1 ($RUNTIMES_SOURCE)"
    for name in "${@:2}"; do
        if [ -e "$ROOT/$name" ]; then
            NOTES+=("$name già presente, non sovrascritto (template: templates/quality/laravel/$1)")
            return 0
        fi
    done
    cp "$template" "$ROOT/$target"
    DONE+=("$target (creato)")
    return 1
}

PHPSTAN_CREATED=
copy_config phpstan.neon.dist phpstan.neon.dist phpstan.neon phpstan.dist.neon || PHPSTAN_CREATED=1
copy_config .php-cs-fixer.dist.php .php-cs-fixer.dist.php .php-cs-fixer.php || true

if has_package laravel/pint; then
    NOTES+=("nel progetto c'è anche laravel/pint: il formatter dei template degli editor usa php-cs-fixer")
fi


###################################################################
# baseline di phpstan
###################################################################

# la configurazione del template include phpstan-baseline.neon: se manca, phpstan non parte
BASELINE="$ROOT/phpstan-baseline.neon"
if [ ! -f "$BASELINE" ] && grep -qsE '^[^#]*phpstan-baseline\.neon' "$ROOT"/phpstan.neon "$ROOT"/phpstan.neon.dist "$ROOT"/phpstan.dist.neon; then
    printf 'parameters:\n\tignoreErrors: []\n' > "$BASELINE"
    echo "Generazione di phpstan-baseline.neon (analisi di tutto il progetto, può richiedere un po')..."
    if in_container vendor/bin/phpstan analyse --generate-baseline --no-progress --memory-limit=1G; then
        DONE+=("phpstan-baseline.neon (generato)")
    else
        DONE+=("phpstan-baseline.neon (vuoto: generazione non riuscita, v. output sopra)")
        NOTES+=("baseline da rigenerare: docker compose exec $PHP_SERVICE vendor/bin/phpstan analyse --generate-baseline --memory-limit=1G")
    fi
    echo
fi


###################################################################
# .gitignore
###################################################################

GITIGNORE="$ROOT/.gitignore"
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    for rule in ".php-cs-fixer.cache:.php-cs-fixer.cache" "/phpstan.neon:phpstan.neon"; do
        git -C "$ROOT" check-ignore -q "${rule#*:}" && continue
        [ -s "$GITIGNORE" ] && [ -n "$(tail -c1 "$GITIGNORE")" ] && echo >> "$GITIGNORE"
        echo "${rule%%:*}" >> "$GITIGNORE"
        DONE+=(".gitignore: aggiunto ${rule%%:*}")
    done
fi


###################################################################
# fine
###################################################################

echo "Fatto (template di $RUNTIMES_SOURCE)."
if [ ${#DONE[@]} -gt 0 ]; then
    printf '  - %s\n' "${DONE[@]}"
else
    echo "  Niente da fare: PHPStan e php-cs-fixer erano già configurati."
fi
if [ ${#NOTES[@]} -gt 0 ]; then
    echo
    echo "Note:"
    printf '  - %s\n' "${NOTES[@]}"
fi
if [ -n "$PHPSTAN_CREATED" ]; then
    echo
    echo "phpstan.neon.dist analizza app/ a livello 7: rivedere paths e level per il progetto."
fi
