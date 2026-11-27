# Adattatore Symfony per bin/docker-config.sh (v. interfaccia nello script).
#
# Il .env di Symfony è versionato, ma docker compose legge le variabili solo da .env (non da .env.local):
# le variabili COMPOSE_* e DB_* finiscono quindi nel .env versionato (sono solo valori di sviluppo),
# mentre GH_AUTH_TOKEN va esportato nella shell (ha la precedenza sul .env).
#
# - .env: DATABASE_URL verso il container db
# - db di testing: <DB_DATABASE>_test con lo stesso utente, il nome usato da Doctrine nell'ambiente test
#   (dbname_suffix '_test' della recipe doctrine/doctrine-bundle)

FW_ENV_VERSIONED=1

fw_env_db() {
    local server_version
    if [ "$DB_ENGINE" = mariadb ]; then
        server_version="$DB_VERSION.0-MariaDB"
    else
        server_version="$DB_VERSION"
    fi

    # valori espliciti: le variabili del .env aggiunte in fondo non sarebbero risolte da symfony/dotenv
    env_set DATABASE_URL "\"mysql://$(env_get DB_USERNAME):$(env_get DB_PASSWORD)@$(env_get COMPOSE_PROJECT_NAME)_db:3306/$(env_get DB_DATABASE)?serverVersion=$server_version&charset=utf8mb4\""
}

fw_notes() {
    echo
    echo "Nota Symfony: le variabili di docker sono nel .env versionato; per valori personali (es. porte diverse)"
    echo "esportale nella shell prima di docker compose, che hanno la precedenza sul .env."
}
