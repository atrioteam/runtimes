# runtimes

Docker development runtimes for PHP projects: multi-arch images (Apache, nginx/FPM) and compose templates.

Immagini pubblicate su GitHub Container Registry, per `linux/amd64` e `linux/arm64`
(sui Mac Apple Silicon un'immagine solo amd64 gira in emulazione ed è molto più lenta).

Struttura: `<immagine>/<versione php>/<variante>/Dockerfile` → `ghcr.io/atrioteam/<immagine>:<versione php>-<variante>`
(es. `dev-php/8.4/fpm` → `ghcr.io/atrioteam/dev-php:8.4-fpm`).

```dockerfile
FROM ghcr.io/atrioteam/dev-php:8.4-apache
```

## Immagini

### dev-php

| Versione | apache | fpm |
|---|---|---|
| 8.5 | ✓ | ✓ |
| 8.4 | ✓ | ✓ |
| 8.3 | ✓ | ✓ |
| 8.2 | ✓ | ✓ |
| 8.1 | ✓ | ✓ |
| 8.0 | ✓ | ✓ |
| 7.4 | ✓ | ✓ |
| 7.3 | ✓ | |
| 7.2 | ✓ | |
| 5.6 | ✓ | |

- `apache`: php + apache (mod_rewrite, headers), document root su `/var/www/html/public` (dalla 8.4).
- `fpm`: php-fpm per i progetti con nginx, con le stesse estensioni delle immagini apache
  (bcmath, exif, gd, imagick, intl, pdo_mysql, redis, zip) + composer, installate con
  [docker-php-extension-installer](https://github.com/mlocati/docker-php-extension-installer).
- Tutte le immagini dalla 7.2 in su hanno le stesse estensioni (8.0-apache anche soap);
  5.6-apache ha solo mysql, mysqli e pdo_mysql.
- Le basi debian buster/bullseye (php ≤ 8.0) usano `archive.debian.org`, perché fuori supporto.

## Build e pubblicazione

Le immagini vengono costruite e pubblicate dalla GitHub Action [`build.yml`](.github/workflows/build.yml),
con ogni architettura costruita su un runner nativo (niente emulazione):

- **push** sul branch principale: solo le immagini con file modificati;
- **il 1° di ogni mese**: tutte le immagini, senza cache (aggiornamenti di sicurezza di debian/php);
- **manuale** (Actions → Build images → Run workflow): le cartelle indicate (es. `dev-php/8.4/fpm`), o tutte.

Verifica delle architetture pubblicate:

```bash
docker buildx imagetools inspect ghcr.io/atrioteam/dev-php:8.4-apache
```

Build locale di prova (solo l'architettura dell'host, senza push):

```bash
docker build -t dev-php-test:8.4-fpm dev-php/8.4/fpm
```

## Configurazione docker dei progetti

`bin/docker-config.sh` configura l'ambiente docker di un progetto PHP: chiede web server (apache | nginx),
versione di PHP, database (mysql | mariadb, con versione) e se abilitare un database di testing,
poi genera i file docker dai template in `templates/` e aggiorna il `.env`.
Va eseguito dalla root del progetto, nella shell host:

```bash
~/Progetti/dev/runtimes/bin/docker-config.sh [--framework=laravel|symfony|none]
```

Nei progetti si usa di solito un wrapper (es. `.setup/docker.sh` di atrioteam/base) che scarica
questo repo a ogni esecuzione ed esegue lo script:

```bash
./.setup/docker.sh                                          # branch master
RUNTIMES_REF=<branch|tag|commit> ./.setup/docker.sh         # altra versione
RUNTIMES_DIR=~/Progetti/dev/runtimes ./.setup/docker.sh     # copia locale (per provare modifiche)
```

### File generati

| Template | File generato nel progetto |
|---|---|
| `templates/<apache\|nginx>/docker-compose.yaml` | `docker-compose.yaml` (rigenerato da zero) |
| `templates/<apache\|nginx>/web.dockerfile` | `docker/provision/web.dockerfile` (rigenerato da zero) |
| `templates/nginx/default.conf` | `docker/nginx/default.conf` (solo nginx) |
| `templates/provision/*` | `docker/provision/*` (sovrascritti se diversi) |
| `templates/php/php.ini` | `docker/php/php.ini` (solo se manca) |
| — | `docker/.gitignore`: aggiunge `/data` (dati del db) e `/php/php.ini` (personale) se git non li ignora già |
| `templates/env/docker.env` | default delle variabili usate da `docker-compose.yaml` mancanti nel `.env` (dopo `.env.example`) |

Segnaposto: `{{PHP_VERSION}}`, `{{DB_ENGINE}}` (mysql | mariadb), `{{DB_VERSION}}`.

Al bootstrap (`.env` mancante o senza `COMPOSE_PROJECT_NAME`) chiede il nome del progetto e imposta
`COMPOSE_PROJECT_NAME`, `COMPOSE_LABELS`, `COMPOSE_PMA_LABELS`, `DB_DATABASE`, `DB_USERNAME`
(e `GH_AUTH_TOKEN`, se il `.env` non è versionato). Il `.env` mancante viene creato da `.env.example`.
Le variabili nuove finiscono in fondo al `.env`; quelle usate più in alto come `${...}` (es.
`DB_HOST=${COMPOSE_PROJECT_NAME}_db`) vengono spostate prima del primo utilizzo, perché docker compose
e Laravel leggono il file dall'alto e non risolverebbero il riferimento.

### Framework

Le parti specifiche dell'applicazione sono in `frameworks/<framework>.sh` (interfaccia descritta in
`bin/docker-config.sh`). Il framework viene rilevato in automatico: `artisan` → laravel,
`bin/console` o `symfony.lock` → symfony, altrimenti none.

| | laravel | symfony | none |
|---|---|---|---|
| `.env` | `APP_NAME` (bootstrap), `DB_CONNECTION`, `DB_HOST` | `DATABASE_URL` verso il container db | solo variabili di docker |
| db di testing | `TESTING_DB_*` (utente `test`), connessione `testing` in `phpunit.xml` | `<DB_DATABASE>_test` con lo stesso utente (suffisso `_test` di Doctrine) | `<DB_DATABASE>_test` con lo stesso utente |
| `GH_AUTH_TOKEN` | chiesto e scritto nel `.env` | da esportare nella shell (`.env` versionato) | chiesto e scritto nel `.env` |
| note finali | Livewire/Marvin con nginx | variabili di docker nel `.env` versionato | |

Con Symfony le variabili di docker finiscono nel `.env` versionato, perché docker compose non legge `.env.local`;
i valori personali (porte, token) si esportano nella shell, che ha la precedenza sul `.env`.

## PHPStan e php-cs-fixer (Laravel)

`bin/php-quality.sh` configura l'analisi statica e il formatter in un progetto Laravel con docker compose,
con i container avviati (servizio PHP `web`, altro nome: `PHP_SERVICE=<servizio>`):

```bash
~/Progetti/dev/runtimes/bin/php-quality.sh
```

- installa nel container i pacchetti che mancano: `larastan/larastan`, `friendsofphp/php-cs-fixer`;
- copia `templates/quality/laravel/phpstan.neon.dist` e `.php-cs-fixer.dist.php` (le configurazioni di
  base.atrio), solo se il progetto non ne ha già una (anche `phpstan.neon`, `phpstan.dist.neon`, `.php-cs-fixer.php`);
- genera `phpstan-baseline.neon` se manca: gli errori già presenti non vengono segnalati, quelli nuovi sì;
- aggiunge al `.gitignore` `.php-cs-fixer.cache` e `/phpstan.neon` (configurazione locale), se non già ignorati.

Non sovrascrive nulla e si può rilanciare. Le configurazioni degli editor (es. template Zed laravel-docker)
eseguono PHPStan e php-cs-fixer nel container con questi file.

## Proxy locale (http e https)

`proxy/` contiene il reverse proxy (traefik) condiviso da tutti i progetti: instrada `<progetto>.localhost`,
`db.<progetto>.localhost` e `mail.<progetto>.localhost` ai container in base alle label generate da
`docker-config.sh` (`COMPOSE_LABELS`, `COMPOSE_PMA_LABELS`), sia in http sia in https.
I domini `*.localhost` puntano già a `127.0.0.1`: non serve nessuna configurazione DNS.

Setup, una volta sola:

```bash
sudo apt install mkcert libnss3-tools && mkcert -install    # CA locale nel sistema e nei browser
cd ~/Progetti/dev/runtimes/proxy && docker compose up -d     # riparte da solo al boot
./cert.sh
```

`cert.sh` genera con mkcert un certificato per tutti gli host `*.localhost` presenti nelle label dei container
(anche fermi): va rieseguito dopo il primo `docker compose up` di un nuovo progetto. Dashboard su http://traefik.localhost.

Con l'applicazione dietro al proxy in https, il framework deve fidarsi degli header `X-Forwarded-*`
(Laravel: `trustProxies(at: '*')` in `bootstrap/app.php`) e `APP_URL` va impostato a `https://<progetto>.localhost`.

Il proxy è facoltativo (su mac, per esempio, non funziona: usa la rete dell'host, che con Docker Desktop
è quella della VM). Senza proxy i servizi restano raggiungibili sulle porte del `.env`:
sito su `http://localhost:<porta di COMPOSE_WEB_PORT>`, phpMyAdmin su `COMPOSE_PHPMYADMIN_PORT`,
Mailhog su `COMPOSE_SMTP_PORT_2`. In questo caso `APP_URL` va impostato a `http://localhost:<porta>`
e i progetti attivi contemporaneamente devono usare porte diverse.

## Storico Docker Hub (`sirfaenor/dev-php`)

Le immagini precedenti, solo amd64, restano su Docker Hub e non vengono più aggiornate.
I Dockerfile delle versioni precedenti alla 8.5 sono stati ricostruiti dalla history di quelle immagini
(primo commit = stato pubblicato).

| Tag | PHP pubblicato | Data pubblicazione |
|---|---|---|
| 8.5-apache | 8.5.11 (trixie) | 2026-10-11 |
| 8.4-apache | 8.4.4 (bookworm) | 2025-03-12 |
| 8.3-apache | 8.3.2 | 2024-02-05 |
| 8.1-apache | 8.1.5 | 2022-07-05 |
| 8.0-apache | 8.0.23 | 2022-09-20 |
| 7.4-apache | 7.4.33 | 2024-09-23 (build incompleta, senza estensioni php) |
| 7.3-apache | 7.3.33 | 2023-10-06 |
| 7.2-apache | 7.2.34 | 2023-10-06 |
