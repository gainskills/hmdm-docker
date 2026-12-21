# Docker image for Headwind MDM

Headwind MDM is an open source mobile device management software for Android
devices. It has been originally designed for Ubuntu Linux. This image helps
to run Headwind MDM on any Linux.

Headwind MDM project URL: https://h-mdm.com

## TL;DR

For a quick start, proceed directly to the ["Running with the most common options by Docker Compose"](#quickstart) section.

## Summary

The image is based on Ubuntu 24.04, Tomcat 10.1, and Java 21.

It doesn't include PostgreSQL and certbot, so they need to be started in
separate containers or on the host machine.

As an alternative, you can use docker-compose to run Headwind MDM and all
required packages (certbot, PostgreSQL) on a fresh virtual machine with the
most common options (see below).

## Building the image from the source code

Keep private server download URLs in the ignored local `.env` file. Build
arguments can expose URLs through image metadata and build history.

To build with the Dockerfile defaults, run

    docker build -t headwindmdm/hmdm:0.1.7 .

Alternatively, run `./docker-build-local.sh` for a clean build using the
script's launcher version. It tags the same image as
`headwindmdm/hmdm:0.1.7` for Compose and `hanbaobao2005/hmdm:java21-261010`
for existing workflows. Both local tags will point to the new build.
Compose supplies `HMDM_URL` and `CLIENT_VERSION` from `.env` at runtime,
overriding the image defaults.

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

Follow the [upstream example](https://github.com/h-mdm/hmdm-docker/blob/master/.env.example)
by including the server release in the WAR filename. For this Java 21 image,
set `HMDM_URL` in `.env` to a compatible build, for example

```dotenv
HMDM_URL=https://downloads.example.com/files/hmdm-java21-5.41.1.1-os.war
```

Replace the example URL with your Java 21 build including its dependencies,
Logback and Artemis PEM support. The official v7 WAR requires a different
deployment. Compose requires a nonempty `HMDM_URL`.

To change releases, update the URL and, if configured, `HMDM_WAR_SHA256` to
match the new WAR. Run `docker compose up -d hmdm` to apply the change.
No image rebuild or separate server version setting is needed. `CLIENT_VERSION`
selects the Android launcher.

Normal startup compares numeric releases in filenames such as
`hmdm-5.41.1-os.war` and `hmdm-java21-5.41.1.1-os.war`. The newer release wins
across the installed WAR, configured URL and pending web-panel update. Equal
versions keep the installed build. Use a new version for each release.

The entrypoint caches downloads by full URL. A relative symlink in
`volumes/work/cache/active.war` records which cached WAR to restore after
container recreation. Keep this directory with your application data. On the
first startup with these scripts, an existing `ROOT.war` is matched against
cached files by content. If the old container was already removed, only its
persisted files are available. Back up any web-panel update that exists only
in that container before replacing it.

An unversioned URL such as `https://example.com/download?id=123` works for
initial installation. Restarts reuse the cached WAR even when the URL lacks
a `.war` suffix. If either version is unknown, the script keeps the active
WAR and logs the skipped comparison. To select a
specific build, including a downgrade, use one of these options.

- Set `HMDM_WAR_SHA256` to require the exact configured WAR. A checksum mismatch
  after downloading stops startup. Web-panel updates wait until the pin is removed.
- Set `FORCE_RECONFIGURE=true` for one startup to download the configured WAR
  again. This also regenerates application configuration. A checksum pin still
  applies. Turn the flag off afterward. A pending newer web-panel update can
  then apply on the next startup.

## Prerequisites

1. Create the PostgreSQL database for Headwind MDM, and use the environment
variables SQL_HOST, SQL_BASE, SQL_USER, SQL_PASS to define the database access
credentials.

The default database name and user are both `hmdm`. Set `SQL_HOST` to the
database host reachable from the container. For standalone Docker, set
`SQL_PORT` if PostgreSQL listens on a port other than `5432`. The readiness
check and newly generated JDBC URL use this port. If you change ports on
an existing installation, also update `JDBC.url` in the saved `ROOT.xml`.
The bundled Compose database uses port `5432` internally.

2. If you want to use HTTPS, install certbot and generate the certificate for
the domain where Headwind MDM should be installed.

    certbot certonly --standalone --force-renewal -d mdm.your-domain.com

## Credentials

For a new installation, copy `.env.example` to `.env` and restrict access with
`chmod 600 .env`. Set `HMDM_URL`, `BASE_DOMAIN`, `ADMIN_EMAIL` and all four required secrets.
The entrypoint checks these secrets before running the WAR updater.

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

Outgoing email is optional. Leave `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`
and `SMTP_FROM` blank to skip mail setup. Password recovery by email requires a
working mail service. To configure it, supply both login fields. The host
defaults to `smtp.office365.com` and the sender defaults to the username.

## Running the Docker container

**Works with the external PostgreSQL database only. Default database installation on localhost DOES NOT WORK!**

**Please set up your domain name when running Headwind MDM!**

Build the image from this checkout and prepare `.env` as described above.
For standalone Docker, use literal values in the env file. Replace `mdm.your-domain.com` with your certificate hostname.

    docker run -d --env-file .env -p 443:8443 -p 31000:31000 \
      --add-host mdm.your-domain.com:127.0.0.1 -e BASE_DOMAIN=mdm.your-domain.com \
      -e SQL_HOST=database.host -v /etc/letsencrypt:/etc/letsencrypt:ro \
      -v "$(pwd)/volumes/work:/usr/local/tomcat/work" \
      --name=hmdm headwindmdm/hmdm:0.1.7

If everything is fine, Headwind MDM will become available via the url
`https://mdm.your-domain.com` in a few seconds.

To view logs, use the command:

    docker logs hmdm

Stop and start the container:

    docker stop hmdm
    docker start hmdm

Connect to the container for debugging:

    docker exec -it hmdm /bin/bash

## Configuration of Headwind MDM

The container is configured by the environment variables.

See `.env.example` for common settings and `docker-compose.yaml` for required values.

## First start and subsequent starts

At first start, Headwind MDM performs the initialization:

  - Creates the config files using the environment
  - Initializes the database

Subsequent starts of the container skip this step, but you can force the
configuration renewal by setting the following environment variable:

FORCE_RECONFIGURE=true

When this variable is set to true, the configuration is always re-created by the
Headwind MDM entry point script.

### Recovering interrupted APK downloads

On first startup, the entrypoint downloads missing APKs from `https://h-mdm.com/files/`,
independently of the WAR host.
It publishes each file after a successful, nonempty download and publishes
`volumes/work/init.sql` last. If a download fails, restore access to the APK
host and restart HMDM. Completed files are reused. If a forced refresh fails,
keep `FORCE_RECONFIGURE=true` for the retry because the previous SQL file is
preserved. Turn it off after success.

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
    docker build -t headwindmdm/hmdm:0.1.7 .
    cp -n .env.example .env
    chmod 600 .env
    vim .env              # Set HMDM_URL, BASE_DOMAIN, ADMIN_EMAIL and required secrets
    docker compose config --quiet
    docker compose up

The command `docker compose up` will start Headwind MDM in the interactive
mode where you can easily trace and fix errors.

Once Headwind MDM start is successful, you can start it in the background
(detached) mode by using the command:

    docker-compose up -d

To view logs, use the command:

    docker-compose logs hmdm -f

To stop (but not remove) the service, use the command:

    docker-compose stop

## Using this Docker container with the Premium version

To run Premium version, you need to change the HMDM_VARIANT, DOWNLOAD_CREDENTIALS
and HMDM_URL variables in the .env file. To get the trial URLs, credentials and
license keys, please fill the form at

https://h-mdm.com/contact-us/

## Updating the software

Before installing a web-panel update, confirm the release supports this
Java 21 image and its MQTT and logging configuration. The updater compares
version numbers only. A higher version alone does not establish compatibility.

For a compatible release, select **Admin → Check for updates → Update**.
After the download finishes, restart HMDM to process the pending update.

    docker compose restart hmdm

Reload the panel and check **Admin → About**. If the version is unchanged,
inspect `docker compose logs hmdm` and review the [WAR selection rules](#choosing-a-server-version).
A checksum pin or forced reconfiguration defers panel updates. If you edited
`.env`, use `docker compose up -d hmdm` to apply the changes.

To update Tomcat, rebuild the local Java 21 image and recreate HMDM.
Check the [PostgreSQL version](#postgresql-major-versions) first.

    docker build --pull -t headwindmdm/hmdm:0.1.7 .
    docker compose up -d hmdm

## Attaching to the container

You may need to attach to the container to change the Headwind MDM configuration
in order to adjust some advanced settings.

To find the container ID, use the command

    docker ps

Find the container ID of the image headwindmdm/hmdm:0.1.7, then run the command

    docker exec -it containerid /bin/bash

For example:

    docker exec -it e81d47acec21 /bin/bash

Notice: the container needs to be started before attaching to it.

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
(including cached WARs), and `volumes/hmdm-config` (including `ROOT.xml`).
It keeps `.env`. Rebuild the local image before starting the stack again.

To regenerate configuration while retaining the database, use
`FORCE_RECONFIGURE=true` for one startup instead. This also downloads the
configured WAR again. Turn the flag off afterward.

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

Restarting the container applies the changes. To avoid loss of changes, make sure
the `FORCE_RECONFIGURE` flag is not set in the `.env` file (this flag forces
the container to reset the XML config file to its default state).

## Configuring MQTT

Android devices use the broker address in `mqtt.server.uri`. Use a hostname
or IP reachable from the devices. Startup rejects local addresses such as
`0.0.0.0`, `localhost` and `127.0.0.1`.

For the embedded broker, the Java 21 server connects locally and the broker
listens on all interfaces. The advertised hostname can differ from the web
hostname. For example, set the following in `.env`:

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

To use custom SSL certificates

- Comment out the whole certbot: section in docker-compose.yaml
- Create the subdirectory ./volumes/letsencrypt/live/your-domain.com/
- Copy the private key, certificate, and full certificate chain
- in the PEM (base64) format to that subdirectory. Use the following names:
- cert.pem, fullchain.pem, privkey.pem
- Set `HTTPS_LETSENCRYPT=false` in `.env`

If the files are mounted somewhere else inside the HMDM container, set
`HTTPS_CERT_PATH` to that container path. The certificate mount should be
read-only in the HMDM container.

To use plain HTTP, edit the contents of the docker-compose.yaml:

- Comment out the certbot: section
- Uncomment the port 80 forwarding
- Set the environment variable in the .env file: PROTOCOL=http

## Certificate renewal

The Compose Certbot service stays running and checks for renewal every 12 hours.
Certbot only manages the certificates. HMDM mounts them read-only, and both Tomcat
and the embedded MQTT broker use those PEM files directly.

The PEM-capable HMDM application creates its own local
`/var/lib/hmdm/mqtt/mqtt-broker.pemcfg` and parent directory at startup. Artemis
watches the referenced certificate and private-key files for changes and reloads
them in-process. No shared MQTT volume or Certbot MQTT hook is required. The
generated configuration is recreated when the container is replaced; it does not
need to be persisted. Existing `ssl.pem.config.path` customizations are preserved.
