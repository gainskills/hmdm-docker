# Docker image for Headwind MDM

Headwind MDM is an open source mobile device management software for Android
devices. It has been originally designed for Ubuntu Linux. This image helps
to run Headwind MDM on any Linux.

Headwind MDM project URL: https://h-mdm.com

> **V7 integration in progress.** Use an isolated test environment with fresh
> storage. Logging, MQTT and full database initialization still need
> end-to-end testing. Do not use this branch to upgrade a live deployment yet.

## TL;DR

See the [Docker Compose quick start](#quickstart) for an isolated v7 test installation.

## Summary

The image runs Tomcat 10.1 and Java 21 on Ubuntu 24.04. It includes the
PostgreSQL client. Docker Compose runs the database server and Certbot as
separate services. With standalone Docker, provide a reachable database
and arrange certificate issuance and renewal separately.

## Building the image from the source code

Keep private server download URLs in the ignored local `.env` file. Build
arguments can expose URLs through image metadata and build history.

To build with the Dockerfile defaults, run

    docker build -t hmdm:v7-local .

Alternatively, run `./docker-build-local.sh` for a clean build. Compose uses
the local `hmdm:v7-local` tag. Existing Java 21 images keep their own tags.

The image includes Tomcat and the release updater. The updater downloads the
application and shared libraries together at startup. Keep download credentials
in your local environment. Never include them in the build context.

## PostgreSQL major versions

New installations use `postgres:16-alpine` when `POSTGRES_IMAGE` is unset or
empty. The example in `.env.example` is commented out.

**Upgrading an existing installation?** Earlier Compose files defaulted to
PostgreSQL 12. Before running `docker compose up`, even for `hmdm` alone,
check the saved database version and the image Compose will use. Run these
commands from the project directory with your existing `.env` configured.

    cat volumes/db/PG_VERSION
    docker compose config --images postgresql

If the file says `12`, set `POSTGRES_IMAGE=postgres:12-alpine` in `.env`.
For another major version, keep the corresponding image. Rerun the second
command to confirm the match. An exported shell variable can override `.env`.
If you expect existing data and cannot read `PG_VERSION`, verify the mount
and permissions before continuing.

Changing the image alone does not migrate the data. Before switching major
versions, verify a backup and plan a dump/restore into a new data directory
or use `pg_upgrade`. Keep the original data until the migration is verified.

## Choosing a server version

Set both variables in `.env` for Compose or pass them to `docker run`.
The example selects the official 7.04 installer containing **7.04.5** and
106 shared JARs. A standalone 7.04.1 WAR is incompatible with this workflow.

```dotenv
HMDM_URL=https://h-mdm.com/files/hmdm-7.04-install-ubuntu.zip
HMDM_SHA256=e80f298dc3ab03b609a4057cf443a5adc52f543b0ca0f9c727a4645f4663c56a
```

For a custom build, publish one ZIP with the same layout. Include exactly
one versioned WAR and one or more JARs directly in `lib/`.

```text
hmdm-install/
├── hmdm-java21-7.04.1.1-os.war
├── lib/
│   ├── first.jar
│   └── second.jar
└── install/
    ├── sql/
    │   ├── hmdm_init.en.sql
    │   └── hmdm_init.ru.sql
    └── emails/
        ├── en/
        └── ru/
```

Generate the archive checksum with `sha256sum release.zip` on the trusted
build machine. Use the 64 hexadecimal characters for `HMDM_SHA256`. This
replaces `HMDM_WAR_SHA256`. If the publisher changes a ZIP at the same URL,
review the new release before changing the digest.

At startup the updater verifies `volumes/work/cache/<sha256>.zip`, downloading
a replacement if the cache is absent or corrupt. It extracts the WAR, JARs, SQL and
email templates into a new container-local directory. It keeps the original WAR filename
and exposes it to Tomcat as `ROOT.war`. A single link selects the webapps and
library directories together. The installer scripts are never executed.
A failed download, checksum mismatch or extraction error stops startup before
switching releases. This check does not validate application startup or database
compatibility. The updater checks paths and duplicate entries inside the
outer ZIP, WAR and shared JARs, and reads each WAR and JAR to verify its
integrity before publishing a new cache entry.

For release ZIPs and first-run APKs, `wget` allows up to three attempts
per file for retryable failures, with up to five seconds between attempts.
DNS lookup and connection setup each have a 10-second timeout. The 60-second
read timeout measures inactivity, so an active transfer can take longer.
If a download fails, startup stops and removes the partial download. A
container restart starts a new set of attempts for any files still needed.

### Inspecting the release cache

    docker compose exec hmdm /opt/hmdm/update-web-app-docker.sh --list-cache

This read-only command lists the SHA-256, size in bytes, WAR filename and
JAR count for each checksum-named ZIP. It verifies the outer checksum and
layout and flags mismatches. Full WAR and JAR checks run at deployment.
A cached release is not proof of a successful application start.

Old ZIPs stay available for rollback. Monitor disk usage in
`volumes/work/cache/`. Keep the current ZIP and any rollback versions
you need. Reverting a ZIP does not revert database changes.

## Prerequisites

**Docker Compose** creates the PostgreSQL database on first startup with
empty storage. It uses the service name `postgresql` and internal port
`5432`. The bundled Certbot service requests the certificate for
`BASE_DOMAIN`. Point that hostname at the server and make port 80 available
to Certbot, or follow the [custom certificate instructions](#using-custom-ssl-certificates-in-docker-compose).

**Standalone Docker** requires an existing PostgreSQL database. Set
`SQL_HOST` to a host reachable from the container. With the example network
settings, `localhost` refers to the HMDM container itself. Set `SQL_BASE`,
`SQL_USER` and `SQL_PASS` for your database and use `SQL_PORT` if it listens
on a port other than `5432`. On an existing installation, keep `JDBC.url`
in the saved `ROOT.xml` in sync with the host, port and database name.

For standalone HTTPS with Certbot, request the certificate on the host
before starting HMDM. Replace the hostname with your own.

    certbot certonly --standalone -d mdm.your-domain.com

## Credentials

For a new installation, copy `.env.example` to `.env` and restrict access with
`chmod 600 .env`. Set `HMDM_URL`, `BASE_DOMAIN`, `ADMIN_EMAIL` and all four required secrets.
The entrypoint checks these secrets before running the ZIP updater.

- `SQL_PASS` must match the PostgreSQL user. For a new Compose database this
  value also sets its initial password.
- `SHARED_SECRET` must match the Android launcher when secure enrollment is
  enabled. Use the secret for your launcher build.
- `MQTT_ADMIN_PASSWORD` must agree with your broker's authentication settings.
- `JWT_SECRETKEY` signs login tokens.

For each new secret you control, run `openssl rand -hex 32` separately and
store the result privately. Keep existing values when upgrading. If you used
the old published defaults, plan a coordinated rotation. Changing the JWT key
invalidates existing tokens, and changing the database or MQTT password
requires updating the corresponding service. Existing `ROOT.xml` values persist
until you explicitly edit or regenerate the configuration. Changing `.env`
alone does not rotate them.

### Rotating database credentials

Before publishing a staged `ROOT.xml` or waiting for PostgreSQL, startup
checks that `JDBC.url`, `JDBC.username` and `JDBC.password` each appear once
and match the container environment. A mismatch stops startup and leaves the
saved context intact. The error identifies the field without showing its value.
Matching values alone do not establish that PostgreSQL accepts them.

1. Schedule downtime, stop HMDM with `docker compose stop hmdm`, and securely
   back up `.env` and `volumes/hmdm-config/ROOT.xml`.
2. Change the password for the application role in PostgreSQL. If switching
   roles, verify the new role has the required database and schema permissions.
3. Update `SQL_USER` and `SQL_PASS` in `.env` and the corresponding
   `JDBC.username` and `JDBC.password` in the saved context. XML-escape
   attribute values and keep both files private. Check for exported shell
   variables that could override `.env`. Leave `FORCE_RECONFIGURE=false`
   to preserve custom settings.
4. Run `docker compose up -d hmdm` and check `docker compose ps` and
   `docker compose logs hmdm`. Confirm that HMDM can read existing data.

Outgoing email is optional. Leave `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`
and `SMTP_FROM` blank to skip mail setup. Password recovery by email requires a
working mail service. To configure it, supply both login fields. The host
defaults to `smtp.office365.com` and the sender defaults to the username.

## Running the Docker container

Build the image from this checkout and prepare `.env` as described above.
For standalone Docker, use literal values in the env file. In the example
below, replace `database.host` with your PostgreSQL host and
`mdm.your-domain.com` with your certificate hostname.

The writable `volumes/hmdm-config` directory keeps `ROOT.xml` across
container recreation. For a fresh installation, skip to `docker run`.

**Existing standalone installations only.** If `ROOT.xml` lives inside
the old container, save it **before removing that container**. From the
project directory, copy the file from the container named `hmdm` into a
new private directory. If the directory already exists, review its contents
before copying. Verify the saved file before proceeding.

    mkdir -p volumes
    mkdir -m 700 volumes/hmdm-config && \
      docker cp hmdm:/usr/local/tomcat/conf/Catalina/localhost/ROOT.xml volumes/hmdm-config/

Start the new container from the same project directory.

    docker run -d --env-file .env -p 443:8443 -p 31000:31000 \
      --add-host mdm.your-domain.com:127.0.0.1 -e BASE_DOMAIN=mdm.your-domain.com \
      -e SQL_HOST=database.host -v /etc/letsencrypt:/etc/letsencrypt:ro \
      -v "$(pwd)/volumes/work:/usr/local/tomcat/work" \
      -v "$(pwd)/volumes/hmdm-config:/usr/local/tomcat/conf/Catalina/localhost" \
      --name=hmdm hmdm:v7-local

Once the container reports healthy in `docker ps`, open
`https://mdm.your-domain.com` using your hostname. To follow startup, run

    docker logs -f hmdm

Stop and start the container:

    docker stop hmdm
    docker start hmdm

Connect to the container for debugging:

    docker exec -it hmdm /bin/bash

## Configuration of Headwind MDM

The container is configured by the environment variables.

See `.env.example` for common settings and `docker-compose.yaml` for required values.

## Customer initialization

Set `INSTALL_LANGUAGE=en` or `ru` before first startup. This selects the
initial SQL and the recovery email paths in newly generated `ROOT.xml`.
The release should include `recovery_subj.txt` and `recovery_body.txt`
for each language. Signup templates are copied when supplied. Signup
parameters remain disabled in the Docker context by default.

Compose mounts `./overrides` read-only at `/opt/hmdm/overrides`. Standalone
Docker users can add `-v "$(pwd)/overrides:/opt/hmdm/overrides:ro"`.
Add only the files a customer needs to customize, for example:

```text
overrides/
├── sql/hmdm_init.en.sql
└── emails/ru/recovery_subj.txt
```

Each override replaces the corresponding release file. Treat SQL overrides
as trusted executable database code. Start with the target release's SQL,
then adapt and test the customer defaults. The older SQL and email templates
in this repository remain available for reference. The v7 entrypoint uses
the release and override directories only.

For an empty database, Docker prepares `volumes/work/init.sql` once. HMDM
runs it after creating its schema. Docker skips SQL and APK preparation
when the database has HMDM settings. If the public schema already contains
tables but has no HMDM settings, startup stops for review. Check the database,
mounts and backups before retrying. An existing initialization marker with
an empty database or a saved JDBC URL inconsistent with the environment
also requires review. Never execute the initialization scripts manually on
an existing customer database. Both official templates delete configurations.

Existing email files and context settings are preserved by default. After
backing up your configuration, set `FORCE_RECONFIGURE=true` for one startup
to regenerate the context and refresh supplied email templates. Turn it
off afterward. It does not overwrite `init.sql` or change existing customer
database records. Language changes do not translate stored records.

### Recovering interrupted APK downloads

The renderer supports the official `_HMDM_VERSION_`, `_HMDM_APK_` and
`_ADMIN_EMAIL_` placeholders and the older `_HMDM_CLIENT_VERSION_` and
`_HMDM_VARIANT_` placeholders. It downloads missing APKs referenced by
single-quoted `https://h-mdm.com/files/<filename>.apk` URLs, then rewrites those
links to the public server URL. Other URLs, including kiosk start pages,
remain unchanged. Each new download must have readable Android package
metadata according to `aapt dump badging` before publication. This check
does not verify the publisher or signature. Existing nonempty APKs are
reused without revalidation. SQL is published last. Restart after an interrupted
download to reuse completed files.

Older versions could leave a partial APK under its final name or publish
`init.sql` with missing APKs. Existing files are preserved, so inspect the
APK names in `volumes/work/init.sql` and verify suspect files against the
original release. Stop HMDM, back up the affected files outside the served
directory, and restore only missing or damaged APKs from a trusted copy of
that release into `volumes/work/files/`. Keep the filenames referenced by
the installation. Restart HMDM after restoring the files. This procedure
preserves the database, saved configuration and operator-managed APKs.

<a id="quickstart"></a>
## Running with the most common options by Docker Compose

**For upgrades**, keep your existing `.env`, [check the PostgreSQL major
version](#postgresql-major-versions) and review [credentials](#credentials)
before starting the stack.

For a new installation, build the image from this checkout so the container
uses the updated entrypoint.

    cd hmdm-docker
    docker build -t hmdm:v7-local .
    cp -n .env.example .env
    chmod 600 .env
    vim .env              # Verify HMDM_URL and HMDM_SHA256. Set BASE_DOMAIN, ADMIN_EMAIL and required secrets
    docker compose config --quiet
    docker compose up

The last command starts the stack in the foreground and displays logs.
To run in the background instead, use `docker compose up -d`. Check service
health and follow the HMDM logs with

    docker compose ps
    docker compose logs -f hmdm

To stop the stack while keeping the containers and data, run

    docker compose stop

## Using this Docker container with the Premium version

To run Premium version, you need to change the HMDM_VARIANT, DOWNLOAD_CREDENTIALS
and HMDM_URL and HMDM_SHA256 variables in the .env file. To get the trial URLs, credentials and
license keys, please fill the form at

https://h-mdm.com/contact-us/

## Application health

Check `docker compose ps` or inspect the most recent probe results:

    docker inspect --format '{{json .State.Health}}' "$(docker compose ps -q hmdm)"

The image checks the local HMDM API and PostgreSQL every 30 seconds. It
expects HTTP 200, status `OK` and a version from `/rest/public/about`, then
uses the configured database credentials to check for a row in
`public.settings`. Each check has a 10-second timeout. Docker allows a
120-second startup period and marks the container unhealthy after three
consecutive counted failures. An unhealthy status alone does not restart it.

The API check uses loopback port 8080, including in HTTPS deployments.
Keep the local endpoint accessible when configuring IP restrictions.
No additional host port is needed. This probe does not test the public
HTTPS certificate, the application's JDBC connection pool, MQTT or device delivery.

## Updating the software

Back up your database and persistent files. Change `HMDM_URL` and
`HMDM_SHA256` together in `.env`, then run `docker compose up -d hmdm`.
Changing a ZIP does not require an image rebuild. The digest selects the
exact release, even if its WAR version is older. Check database compatibility
before reverting to a previous ZIP.

WAR-only web-panel updates are disabled. Any pending update is left untouched.
Check `docker compose logs hmdm` for the deployed WAR filename and JAR count.

To update Tomcat, rebuild the local Java 21 image and recreate HMDM.
Check the [PostgreSQL version](#postgresql-major-versions) first.

    docker build --pull -t hmdm:v7-local .
    docker compose up -d hmdm

## Attaching to the container

To open a shell in the running HMDM service, use

    docker compose exec hmdm /bin/bash

For the standalone example, use `docker exec -it hmdm /bin/bash`.

## Resetting the container

Run `docker compose down` to stop the stack while keeping the bind-mounted
data. For a fresh installation, back up anything you need and run the
interactive reset script from this checkout.

    ./remove-all.sh

Type `erase` to confirm. Press Enter at the second prompt to keep certificates.
Only `y` or `yes` deletes `volumes/letsencrypt`, including any custom keys there.

The script runs `docker compose down --remove-orphans -v --rmi all`. If that
command fails, the script exits before deleting bind-mounted directories.
After successful shutdown it permanently removes `volumes/db`, `volumes/work`
(including cached ZIPs), and `volumes/hmdm-config` (including `ROOT.xml`).
It keeps `.env`. Rebuild the local image before starting the stack again.

To regenerate configuration while retaining the database, use
`FORCE_RECONFIGURE=true` for one startup instead. This reuses a verified cached
ZIP. Turn the flag off afterward.

## Configuring Headwind MDM

The Headwind MDM config file is mapped to `volumes/hmdm-config/ROOT.xml`.
It contains credentials. Startup restricts access to the container account
running Tomcat (mode `0600`). Host-side edits may require elevated privileges.
Rendering and migration use a temporary file in the same directory and
replace the saved file only after these steps succeed. Keep the directory
writable by the container account.

Back up this file before upgrading. For legacy bare MQTT addresses, startup
adds `ssl://` for embedded HTTPS or `tcp://` otherwise. A missing mode
defaults to embedded. For an embedded wildcard or loopback address, startup
replaces the host with the configured MQTT host, keeping the saved port and
scheme. An external broker with a local address requires manual correction.
The migration fills missing PEM paths, MQTT admin password and JWT signing
key from startup settings. Existing credentials take precedence. Replacing
a previous JWT signing key invalidates existing sessions.

After editing the mounted `ROOT.xml`, keep `FORCE_RECONFIGURE=false` and
run `docker compose restart hmdm`. After changing `.env`, run
`docker compose up -d hmdm` to apply the new container environment.
Existing context settings persist unless you edit or regenerate them.

## Configuring MQTT

Android devices use the broker address in `mqtt.server.uri`. Use a hostname
or IP reachable from the devices. Startup rejects local addresses such as
`0.0.0.0`, `localhost` and `127.0.0.1`.

The custom v7 build must use this URI for Android devices, connect locally
in embedded mode and bind the listener on all interfaces. This behavior
still needs testing with the custom build. The advertised hostname can
differ from the web hostname. For example, use these settings in `.env`

```dotenv
BASE_DOMAIN=mdm.example.com
MQTT_EXTERNAL=false
MQTT_PORT=31000
MQTT_SERVER_ADDRESS=ssl://mqtt.example.com
```

Point `mqtt.example.com` at the embedded broker and ensure its certificate
covers that name. The bundled Certbot command requests only `BASE_DOMAIN`.
For separate names, supply a certificate covering both or arrange issuance
and renewal for both names.

Omit `MQTT_SERVER_ADDRESS` to use `tcp://` with `BASE_DOMAIN`. Embedded
HTTPS upgrades the scheme to `ssl://`. The default port is `31000`.
For an external broker, both the server and devices use the configured host.
Set `MQTT_EXTERNAL=true`, `MQTT_SERVER_ADDRESS=ssl://broker.example.com`
and `MQTT_PORT=8883`. Omit the embedded port mapping from Compose.

A full `MQTT_SERVER_URI` takes precedence over the split settings in Compose
and standalone Docker. Keep the embedded port aligned with `MQTT_PORT` in
Compose or publish it explicitly with `docker run -p 31000:31000`. Valid
saved settings take precedence on restart. To change them, edit
`mqtt.server.uri` and `mqtt.external` in the saved `ROOT.xml` as needed.

Compose maps `BASE_DOMAIN` to `127.0.0.1` inside HMDM via `extra_hosts`.
The standalone example uses `--add-host` for the same purpose. Android
devices resolve the advertised MQTT hostname independently. If an external
broker uses `BASE_DOMAIN`, adjust the mapping or use a separate broker
hostname so HMDM can reach it. Recreate the container after mapping changes.

## Using custom SSL certificates in Docker Compose

1. If the Compose Certbot service is running, stop it with
   `docker compose stop certbot` before editing the Compose file. Comment
   out the entire `certbot` service in `docker-compose.yaml`.
2. Keep `PROTOCOL=https` and set `HTTPS_LETSENCRYPT=false` in `.env`.
   This flag controls only whether HMDM waits for files. With the default
   `true`, HMDM checks every five seconds until all three files exist.
   With `false`, a missing file stops startup and the log identifies its path.
3. Place the server certificate (`cert.pem`), full chain (`fullchain.pem`)
   and private key (`privkey.pem`) in PEM format under
   `./volumes/letsencrypt/live/<BASE_DOMAIN>/`. Replace `<BASE_DOMAIN>`
   with the hostname from `.env`. Keep the existing read-only HMDM mount.
4. Run `docker compose up -d hmdm` to apply the settings. Arrange renewal
   with your certificate provider.

For a different directory, mount it read-only in the HMDM service and set
`HTTPS_CERT_PATH` to the path **inside the container**. For example, with
`./certs:/cert:ro`, set `HTTPS_CERT_PATH=/cert`.

To use plain HTTP, edit the contents of the docker-compose.yaml:

- Comment out the certbot: section
- Uncomment the port 80 forwarding
- Set the environment variable in the .env file: PROTOCOL=http

## Certificate renewal

The Compose Certbot service stays running and checks for renewal every 12 hours.
Tomcat reads the mounted certificates directly. The official v7 WAR uses
ActiveMQ Classic. The Java 21 fork's Artemis PEM reload settings do not
provide MQTT TLS for this WAR. Keep the MQTT port private during testing.
