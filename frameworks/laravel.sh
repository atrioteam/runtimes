# Adattatore Laravel per bin/docker-config.sh (v. interfaccia nello script).
#
# - .env: APP_NAME (al bootstrap), DB_CONNECTION, DB_HOST, TESTING_DB_*
# - phpunit.xml: connessione "testing" con il db di testing abilitato
#   (il progetto deve definire la connessione "testing" in config/database.php, con le variabili TESTING_DB_*)

PHPUNIT_FILE="$ROOT/phpunit.xml"
PHPUNIT_TESTING_LINE='        <env name="DB_CONNECTION" value="testing"/>'

fw_env_project() {
    env_set APP_NAME "$(echo "${1:0:1}" | tr "[:lower:]" "[:upper:]")${1:1}"
}

fw_env_db() {
    env_set DB_CONNECTION "$DB_ENGINE"

    # con docker il db si raggiunge tramite il nome del container
    case "$(env_get DB_HOST)" in
        ""|127.0.0.1|localhost) env_set DB_HOST '${COMPOSE_PROJECT_NAME}_db' ;;
    esac
}

# completa i valori mancanti, senza toccare quelli già personalizzati
fw_testing_env() {
    case "$(env_get TESTING_DB_HOST)" in
        ""|127.0.0.1|localhost) env_set TESTING_DB_HOST '${COMPOSE_PROJECT_NAME}_db' ;;
    esac
    [ -n "$(env_get TESTING_DB_PORT)" ] || env_set TESTING_DB_PORT 3306
    [ -n "$(env_get TESTING_DB_DATABASE)" ] || env_set TESTING_DB_DATABASE "$(env_get DB_DATABASE)_test"
    [ -n "$(env_get TESTING_DB_USERNAME)" ] || env_set TESTING_DB_USERNAME test
    [ -n "$(env_get TESTING_DB_PASSWORD)" ] || env_set TESTING_DB_PASSWORD test
}

# con il db di testing phpunit usa la connessione "testing" (v. config/database.php)
fw_files() {
    local tmp
    [ -f "$PHPUNIT_FILE" ] || return 0

    if [ "$TESTING" = si ] && ! grep -qF "$PHPUNIT_TESTING_LINE" "$PHPUNIT_FILE"; then
        tmp=$(mktemp)
        L="$PHPUNIT_TESTING_LINE" awk '!done && /<env name="APP_ENV"/ { print; print ENVIRON["L"]; done = 1; next } { print }' "$PHPUNIT_FILE" > "$tmp"
        cat "$tmp" > "$PHPUNIT_FILE"
        rm -f "$tmp"
        FILE_CHANGES+=("phpunit.xml (aggiunto DB_CONNECTION=testing)")
    elif [ "$TESTING" = no ] && grep -qF "$PHPUNIT_TESTING_LINE" "$PHPUNIT_FILE"; then
        tmp=$(mktemp)
        grep -vF "$PHPUNIT_TESTING_LINE" "$PHPUNIT_FILE" > "$tmp" || true
        cat "$tmp" > "$PHPUNIT_FILE"
        rm -f "$tmp"
        FILE_CHANGES+=("phpunit.xml (rimosso DB_CONNECTION=testing: i test useranno il db di sviluppo!)")
    fi
}

fw_notes() {
    if [ "$SERVER" = nginx ]; then
        echo
        echo "Nota nginx: se il progetto usa Livewire/Marvin, verifica livewire.js e il login di /admin"
        echo "(nginx serve direttamente le cartelle reali come public/admin)."
    fi
}
