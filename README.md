# Docker image for Headwind MDM

Headwind MDM is an open source mobile device management software for Android
devices. It has been originally designed for Ubuntu Linux. This image helps
to run Headwind MDM on any Linux.

Headwind MDM project URL: https://h-mdm.com

## TL;DR

See the [Docker Compose quick start](#quickstart) for a v7 installation.

## Summary

The image runs Tomcat 11 and Java 25 on Ubuntu 24.04. It includes the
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

New installations use `postgres:18-alpine` when `POSTGRES_IMAGE` is unset or
empty. Compose sets `PGDATA` explicitly to keep `volumes/db/PG_VERSION`
in the same location across image versions.

**Upgrading an existing installation?** Earlier Compose files defaulted to
PostgreSQL 12. Before running `docker compose up`, even for `hmdm-v7` alone,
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

## Custom v7 server startup failures

If Guice reports missing MyBatis mappers or Artemis cannot load
`org.apache.commons.collections.Buffer`, check that the deployed ZIP contains
the WAR and shared libraries from the same corrected server build. The
Artemis build that requires `Buffer` supplies it in `commons-collections-3.2.2.jar`.

After a server fix, publish a new ZIP containing `launcher.war` and
`shared-libs/*.jar` from the server build. Update `HMDM_URL` and
`HMDM_SHA256` in `.env` and recreate the HMDM container. Rebuilding the
Docker image alone leaves the selected server ZIP unchanged.

If the failed startup left an unseeded schema, use fresh storage for testing.
Preserve any existing customer database for recovery.

## Choosing a server version

Set both variables in `.env` for Compose or pass them to `docker run`.
The example selects the official 7.04 installer containing **7.04.5** and
106 shared JARs. A standalone 7.04.1 WAR is incompatible with this workflow.

```dotenv
HMDM_URL=https://h-mdm.com/files/hmdm-7.04-install-ubuntu.zip
HMDM_SHA256=e80f298dc3ab03b609a4057cf443a5adc52f543b0ca0f9c727a4645f4663c56a
```

For a custom build, set `HMDM_URL` and `HMDM_SHA256` in the ignored local
`.env` file. The ZIP may use the installer layout below, or contain a WAR
plus JARs under `lib/` or Maven's `shared-libs/` directory. The ZIP can omit
SQL when the matching template is in the image or `./overrides`. Supply
recovery emails in the ZIP or overrides if the image lacks them. See
[SQL file selection](#which-sql-file-does-docker-use).

```text
hmdm-install/
├── hmdm-7.04.1-os.war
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
a replacement if the cache is absent or corrupt. It extracts the WAR, JARs and
any supplied SQL and email templates into a new container-local directory. It
keeps the original WAR filename and exposes it to Tomcat as `ROOT.war`. A single link selects the webapps and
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

### Download credentials

Both Compose files require `DOWNLOAD_CREDENTIALS` to be defined. For a public
release ZIP, keep this line in your local `.env` even though the value is empty.

```dotenv
DOWNLOAD_CREDENTIALS=
```

If the HTTPS server hosting `HMDM_URL` requires HTTP Basic authentication,
replace that line with the following example using your download account.

```dotenv
DOWNLOAD_CREDENTIALS='--user=release-reader --password=example-password'
```

The startup script passes these options to `wget` when it downloads the server
ZIP. It splits the value on spaces and tabs, so use credentials without
whitespace. The outer single quotes keep Compose from expanding characters
such as `$`. A bare `username:password` value will not work.

The updater reuses a ZIP that matches `HMDM_SHA256` without contacting the
server. A successful restart with a cached ZIP therefore does not verify new
credentials. APK downloads and HMDM sign-in use separate code paths and do
not use this setting.

Keep the value in the ignored local `.env` file. Avoid sharing rendered
`docker compose config` output or container inspection results, which can
include the password.

### Inspecting the release cache

    docker compose exec hmdm-v7 /opt/hmdm/update-web-app-docker.sh --list-cache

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
- `TWOFACTOR_ENCRYPTION_KEY` (optional) encrypts stored MFA secrets (`twofactor.encryption.key`).
  Leave it empty to keep plaintext compatibility. If you set a key, back it up and
  retain the exact same value across upgrades, restores and `FORCE_RECONFIGURE=true`
  regenerations; existing enrollments are not migrated implicitly.
  MFA verification throttling (5 failed attempts in a 5-minute window) is tracked
  in memory per `hmdm-v7` process: it resets on container restart and is not shared
  across multiple backend instances. Headless JWT login (`/rest/public/jwt/login`)
  intentionally does not require TOTP; use a dedicated least-privilege account and
  network/HTTPS restrictions for API automation.

For each new secret you control, run `openssl rand -hex 32` separately and
store the result privately. Keep existing values when upgrading. If you used
the old published defaults, plan a coordinated rotation. Changing the JWT key
invalidates existing tokens, and changing the database or MQTT password
requires updating the corresponding service. Existing `ROOT.xml` values persist
until you explicitly edit or regenerate the configuration. Changing `.env`
alone does not rotate them.

### Enrollment and browser HTTPS/CORS policy

Both Compose configurations pass these settings to HMDM when generating
Tomcat's `ROOT.xml`. Use `1` to enable a boolean setting and `0` to disable it.

| Variable | Default | Tomcat parameter | Purpose |
|---|---|---|---|
| `SECURE_ENROLLMENT` | `1` | `secure.enrollment` | Require signed device configuration requests using the shared secret. |
| `PREVENT_DUPLICATE_ENROLLMENT` | `0` | `prevent.duplicate.enrollment` | Enable the server's duplicate enrollment check. |
| `STRICT_TRANSPORT_SECURITY` | `0` | `strict.transport.security` | Ask browsers to use HTTPS for this hostname for one year. |
| `CORS_ALLOWED_ORIGINS` | `*` | `cors.allowed.origins` | Browser origins allowed to read core REST responses (`*` or comma-separated `http(s)://host[:port]`). |
| `APK_TRUSTED_URL` | *(unset)* | `apk.trusted.url` | Optional trusted URL prefix for APK auto-update / LAN hash handling. |

Enable HSTS only after verifying HTTPS and certificate renewal on the public
hostname. If your reverse proxy already sets the header, configure it there
only. Newer v7 builds map `HstsFilter` on `/*` before `PanelUIIPFilter`;
older builds (such as 7.07.1.1) omitted the header on `/`, so check each public
entry point after rollout if you require coverage on every response.
Turning the flag off stops sending the header. Browsers can retain the policy
until it expires. See [MDN's HSTS guide](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Strict-Transport-Security).

`CORS_ALLOWED_ORIGINS` defaults to `*` (legacy wildcard). Explicit lists require
complete `http://` or `https://` origins without paths, trailing slashes,
credentials, queries or fragments; malformed entries stop initialization before
the startup signal instead of falling back to `*`. Restrictive responses include
`Vary: Origin` and do not send `Access-Control-Allow-Credentials`. CORS is not
an IP allowlist, authentication or CSRF control, and the core filter does not
cover independently deployed standalone plugin WARs.

For existing installations, back up the saved `ROOT.xml` and edit the relevant
parameters or use `FORCE_RECONFIGURE=true` for one startup. Regeneration
overwrites manual context edits. Verify the headers and allowed/denied origins
on the public HTTPS endpoint after deployment.

### Rotating database credentials

Before publishing a staged `ROOT.xml` or waiting for PostgreSQL, startup
checks that `JDBC.url`, `JDBC.username` and `JDBC.password` each appear once
and match the container environment. A mismatch stops startup and leaves the
saved context intact. The error identifies the field without showing its value.
Matching values alone do not establish that PostgreSQL accepts them.

1. Schedule downtime, stop HMDM with `docker compose stop hmdm-v7`, and securely
   back up `.env` and `volumes/hmdm-config/ROOT.xml`.
2. Change the password for the application role in PostgreSQL. If switching
   roles, verify the new role has the required database and schema permissions.
3. Update `SQL_USER` and `SQL_PASS` in `.env` and the corresponding
   `JDBC.username` and `JDBC.password` in the saved context. XML-escape
   attribute values and keep both files private. Check for exported shell
   variables that could override `.env`. Leave `FORCE_RECONFIGURE=false`
   to preserve custom settings.
4. Run `docker compose up -d hmdm-v7` and check `docker compose ps` and
   `docker compose logs hmdm-v7`. Confirm that HMDM can read existing data.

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
Both Compose stacks use the same initialization rules.

### Which SQL file does Docker use?

For a new database, Docker uses the first matching file below. The table
shows English. With `INSTALL_LANGUAGE=ru`, every lookup uses `.ru.sql`
instead of `.en.sql` for the source templates.

| Priority | Source | Example path |
| --- | --- | --- |
| 1 | Already prepared SQL from a previous startup attempt | `./volumes/work/init.sql` |
| 2 | Customer override on the host | `./overrides/sql/hmdm_init.en.sql` |
| 3 | Selected server ZIP | `hmdm-install/install/sql/hmdm_init.en.sql` |
| 4 | Template bundled when the Docker image was built | `templates/sql/hmdm_init.en.sql` |

For example, if the ZIP contains only English SQL and there is no saved
SQL or override, an English installation uses the ZIP and a Russian
installation uses Docker's bundled Russian template. A ZIP with just a WAR
and shared libraries uses the bundled template for either language.
The loader recognizes `install/sql/hmdm_init.en.sql` and
`install/sql/hmdm_init.ru.sql` at the ZIP root or under a directory.
Other SQL files are ignored. An empty selected file stops startup.

Docker prepares one script. It never merges the SQL files. Once the
database contains HMDM settings, changing the ZIP, image, language or
override does not rerun initialization.

### Customer overrides and recovery emails

Recovery emails use the same override, release and image search order.
Even with SMTP disabled, startup requires `recovery_subj.txt` and
`recovery_body.txt` for the selected language. If the ZIP and image lack
them, supply both under `./overrides/emails/<language>/` before first startup.
Signup templates are copied when supplied. Signup parameters remain
disabled by default.

Compose mounts `./overrides` read-only at `/opt/hmdm/overrides`. Standalone
Docker users can add `-v "$(pwd)/overrides:/opt/hmdm/overrides:ro"`.
Add only the files a customer needs to customize, for example:

```text
overrides/
├── sql/hmdm_init.en.sql
└── emails/ru/recovery_subj.txt
```

Each override replaces the corresponding release or bundled file. Treat SQL
overrides as trusted executable database code. Start with the target release's
SQL, then adapt and test the customer defaults. The v7 entrypoint searches the
override, release and bundled template directories in that order.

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

### Launcher package and public URL

Set `LAUNCHER_PACKAGE` to the Android application ID of your launcher.
The default is `com.hmdm.launcher`. Tomcat uses this as `launcher.package`.
On first initialization the renderer uses the same package for the stock
SQL launcher entry and its `.AdminReceiver` class. Custom templates can use
`_LAUNCHER_PACKAGE_`. Check any custom receiver class and existing saved
`ROOT.xml` before starting with a different package.

Earlier images always appended `:8443` to the public URL. `BASE_DOMAIN` is
the hostname used for certificate setup. The optional `PUBLIC_BASE_URL`
specifies the full address that browsers and devices use.

Leave `PUBLIC_BASE_URL` unset when devices reach HMDM at
`PROTOCOL://BASE_DOMAIN`. With HTTPS and `443:8443`, devices use port 443.
If devices connect directly to port 8443, set
`PUBLIC_BASE_URL=https://mdm.example.com:8443`. A proxy that exposes HTTPS
on 443 still uses the default even if it forwards to 8443.

HMDM uses this URL for Tomcat's `base.url` and the APK links written to
the database during initial setup. Changing it later does not rewrite
existing database records or saved `volumes/work/init.sql`.

### First-run APK downloads

For a fresh database, the renderer expands the selected SQL template's
`_HMDM_VERSION_`, `_HMDM_APK_`, `_ADMIN_EMAIL_`, `_HMDM_CLIENT_VERSION_`
and `_HMDM_VARIANT_` placeholders. The same rules apply to customer overrides,
release ZIP templates and image templates.

For each active, single-quoted HTTP(S) APK URL, Docker takes the scheme,
host and optional port from `HMDM_URL` and the APK path from SQL. It ignores
the ZIP directory, query strings and fragments. All launcher and plugin APKs
must be available on the release host. ZIP credentials are not forwarded.

| Step | Example |
|---|---|
| Server ZIP (`HMDM_URL`) | `https://downloads.example.com/releases/server.zip` |
| APK in SQL | `https://h-mdm.com/files/pager-1.02.apk` |
| First-run download | `https://downloads.example.com/files/pager-1.02.apk` |
| Saved file | `volumes/work/files/pager-1.02.apk` |
| Database URL with `PUBLIC_BASE_URL=https://mdm.example.com` | `https://mdm.example.com/files/pager-1.02.apk` |

Use distinct filenames for distinct APKs. The renderer leaves commented
rows and non-APK links alone. HMDM executes the prepared SQL after the
downloads succeed.

### Recovering interrupted APK downloads

Each new download must have readable Android package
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
    docker compose logs -f hmdm-v7

To stop the stack while keeping the containers and data, run

    docker compose stop

## Using this Docker container with the Premium version

Set `HMDM_VARIANT`, `HMDM_URL` and `HMDM_SHA256` in `.env` for your Premium
release. Configure [download credentials](#download-credentials) as required
by the release host. [Contact Headwind MDM](https://h-mdm.com/contact-us/)
for trial URLs, credentials and license keys.

## Application health

The PostgreSQL health check runs `SELECT 1` over TCP using the database
service name and configured credentials. This follows the same network
authentication rules as HMDM on the default Compose network. If you rename
the database service, update the health check hostname and `SQL_HOST` together.

Check `docker compose ps` or inspect the most recent probe results:

    docker inspect --format '{{json .State.Health}}' "$(docker compose ps -q hmdm-v7)"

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
`HMDM_SHA256` together in `.env`, then run `docker compose up -d hmdm-v7`.
Changing a ZIP does not require an image rebuild. The digest selects the
exact release, even if its WAR version is older. Check database compatibility
before reverting to a previous ZIP.

WAR-only web-panel updates are disabled. Any pending update is left untouched.
Check `docker compose logs hmdm-v7` for the deployed WAR filename and JAR count.

To update Tomcat, rebuild the local Java 25 image and recreate HMDM.
Check the [PostgreSQL version](#postgresql-major-versions) first.

    docker build --pull -t hmdm:v7-local .
    docker compose up -d hmdm-v7

## Attaching to the container

To open a shell in the running HMDM service, use

    docker compose exec hmdm-v7 /bin/bash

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
It keeps `.env` and any queued broker data in `volumes/mosquitto/data`. Rebuild the local image before starting the stack again.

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
run `docker compose restart hmdm-v7`. After changing `.env`, run
`docker compose up -d hmdm-v7` to apply the new container environment.
Existing context settings persist unless you edit or regenerate them.

## Reverse proxies and IP allowlists

On a fresh installation, set any of these optional variables in `.env`.
For an existing installation, edit the corresponding parameters in the
saved `ROOT.xml` or back it up and regenerate it once with
`FORCE_RECONFIGURE=true`. Regeneration also resets manual context edits.

| Environment variable | Tomcat parameter | Example |
| --- | --- | --- |
| `PROXY_ADDRESSES` | `proxy.addresses` | `192.0.2.10` |
| `PROXY_IP_HEADER` | `proxy.ip.header` | `X-Real-IP` |
| `PLUGIN_AUDIT_DISPLAY_FORWARDED_IP` | `plugin.audit.display.forwarded.ip` | `1` |
| `DEVICE_ALLOWED_ADDRESS` | `device.allowed.address` | `198.51.100.0/24,203.0.113.20` |
| `UI_ALLOWED_ADDRESS` | `ui.allowed.address` | `203.0.113.20` |

Replace the example addresses with your own. List only trusted proxy IPs
as seen by Tomcat, separated by commas. The custom v7 filter compares
individual proxy addresses and reads the header as a single client IP.
It defaults to `X-Real-IP`. Configure the proxy to overwrite that header
on every request. For a single Internet-facing NGINX proxy, use
[`proxy_set_header X-Real-IP $remote_addr;`](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_set_header).

Each allowlist accepts comma-separated IPs and CIDR ranges. Leaving one
unset omits that restriction from a newly generated context. Check panel
access, device sync and the local health check from `127.0.0.1` before
rolling out restrictions.

## Full stack with Mosquitto

Use `docker-compose.mosquitto.yaml` by itself to run Certbot, PostgreSQL,
Mosquitto and HMDM. It shares the usual `.env`, local `hmdm:v7-local` image
and host directories with the embedded stack. Run only one stack at a time.
Use a custom v7 ZIP supporting the [external broker and separate device
URI](https://github.com/gainskills/hmdm-server-v7/blob/feat/custom/install/mosquitto/README.md).
The legacy WAR that prepends `tcp://` to the publisher URI is incompatible.

After building the image and configuring `.env`, run

```sh
docker compose -f docker-compose.mosquitto.yaml up -d
docker compose -f docker-compose.mosquitto.yaml ps
```

Alternatively, set `COMPOSE_FILE=docker-compose.mosquitto.yaml` in `.env`
and use `docker compose up -d`. The default file remains independent.

### MQTT connections

The web panel sends requests to HMDM over HTTPS. HMDM uses a separate MQTT
account to publish commands such as device locks and reboots.

| Client | MQTT user | Default connection | Purpose |
| --- | --- | --- | --- |
| HMDM server | `admin` | `tcp://mosquitto:1883` | Publish commands |
| Health check | `hmdm` | `tcp://127.0.0.1:1883` | Check the internal listener |
| Android devices | `hmdm` | `ssl://<BASE_DOMAIN>:31000` | Receive commands |

**Public TLS port** — Docker forwards `MQTT_PORT` (default `31000`) to
Mosquitto on `8883`. Set `MQTT_SERVER_ADDRESS=ssl://mqtt.example.com` for
a separate hostname. A full `MQTT_DEVICE_URI` overrides the advertised
address without changing the port mapping.

**Internal port** — Port `1883` stays unpublished. Only attach trusted
containers to the Compose network because credentials travel in plaintext.
This stack sets `MQTT_SERVER_URI` internally and ignores its value in `.env`.

### Broker operation

- **Startup** — HMDM waits for PostgreSQL and the authenticated broker
  health check. The check covers only the internal listener.
- **Certificates** — Mosquitto checks the shared web certificate and key
  every minute. If the host blocks a reload, Docker restarts the broker
  and interrupts active connections.
- **Access** — Mosquitto uses `MQTT_ADMIN_PASSWORD` for `admin` and derives
  the shared `hmdm` password from `SHARED_SECRET`. Password files and the
  TLS key copy stay in memory. Each device can read the topic matching its
  client ID. The shared login cannot verify who owns that ID.
- **Storage** — Preserve `./volumes/mosquitto/data`. Mosquitto saves sessions
  and queued messages every 10 seconds and on clean shutdown. A crash or
  blocked shutdown can lose messages since the last save. Offline sessions
  expire after 30 days. Commands still queued in HMDM remain outside this store.

**Switching stacks with existing data:** Back up `.env`, the database and
`volumes/hmdm-config/ROOT.xml`. Stop the current stack using its own Compose
file before starting the other. Keep the current PostgreSQL major version.
Saved context values persist. An empty saved `mqtt.device.uri` can expose
the internal publisher address to Android devices. Update `mqtt.external`, `mqtt.server.uri` and
`mqtt.device.uri` to match the selected stack and verify `mqtt.auth=1`,
`mqtt.admin.password` and `hash.secret`. Alternatively regenerate the context
once with `FORCE_RECONFIGURE=true` and then turn it off. Regeneration replaces
manual edits. Keep the device secret aligned with the launcher.

## Configuring MQTT

Both Compose stacks accept the same settings for a separate MQTT hostname.
Include the scheme in `MQTT_SERVER_ADDRESS` and set the port only once.

```dotenv
BASE_DOMAIN=mdm.example.com
MQTT_SERVER_ADDRESS=ssl://mqtt.example.com
MQTT_PORT=31000
```

Android connects to `ssl://mqtt.example.com:31000`. Mosquitto keeps the HMDM
publisher on `tcp://mosquitto:1883`. The embedded publisher uses the MQTT
hostname too, so it must resolve to the broker from inside HMDM. The default
`extra_hosts` entry covers only `BASE_DOMAIN`. For a local embedded publisher
and a separate public endpoint, use the example below.

Both stacks use the web certificate by default. The bundled Certbot command
requests only `BASE_DOMAIN`. Supply a certificate covering both names when
serving TLS directly on separate hostnames.

### Embedded or independently managed broker (docker-compose.yaml)

The custom v7 build separates the broker publisher address, advertised device
address and embedded listener address. `MQTT_SERVER_URI` sets the server-side
broker URL and, by default, the device URL. Use a hostname or IP reachable
from Android devices for their endpoint. Startup rejects local device addresses such as
`localhost` and `127.0.0.1`. Compose defaults `MQTT_BIND_HOST` to `0.0.0.0`
so Docker's published port can reach the embedded listener.

Use `MQTT_DEVICE_URI` when devices need a public endpoint different from the
server's broker URL. For example, the server can use a local address while
devices connect over a public TLS endpoint:

```dotenv
BASE_DOMAIN=mdm.example.com
MQTT_EXTERNAL=false
MQTT_SERVER_ADDRESS=ssl://mdm.example.com
MQTT_PORT=31000
MQTT_DEVICE_URI=ssl://mqtt.example.com:31000
```

The Compose `extra_hosts` entry resolves the server URI's web hostname to the
container loopback address for the embedded publisher. The broker binds all
container interfaces, and devices use the separate public URI. Ensure the
certificate covers the device hostname. For one shared endpoint, leave
`MQTT_DEVICE_URI` empty.

In `docker-compose.yaml`, omit `MQTT_SERVER_ADDRESS` to use `tcp://` with `BASE_DOMAIN`. Embedded
HTTPS upgrades the scheme to `ssl://`. The default port is `31000`.
For an external broker, devices use the publisher endpoint unless you set `MQTT_DEVICE_URI`.
Set `MQTT_EXTERNAL=true`, `MQTT_SERVER_ADDRESS=ssl://broker.example.com`
and `MQTT_PORT=8883`. Omit the embedded port mapping from Compose.

A full `MQTT_SERVER_URI` takes precedence over the split settings in Compose
and standalone Docker. Keep the embedded port aligned with
`MQTT_PORT` in Compose; standalone Docker can publish it with
`docker run -p 31000:31000`. Existing `ROOT.xml` settings are preserved on
restart. To apply changed MQTT settings, update the saved context or
regenerate it once with `FORCE_RECONFIGURE=true` after backing it up.

Compose maps `BASE_DOMAIN` to `127.0.0.1` inside HMDM via `extra_hosts`.
The standalone example uses `--add-host` for the same purpose. Android
devices resolve the advertised MQTT hostname independently. If an external
broker uses `BASE_DOMAIN`, adjust the mapping or use a separate broker
hostname so HMDM can reach it. Recreate the container after mapping changes.

### Private MQTT certificate authority

Only `docker-compose.yaml` mounts `./volumes/mqtt-ca/` read-only at `/etc/hmdm/mqtt-ca/`.
For a private broker CA, place its public PEM certificate in
`./volumes/mqtt-ca/ca.pem` before first startup. No `.env` change is needed.
Keep private keys out of this directory. For a different filename, set
`MQTT_CA_PATH=/etc/hmdm/mqtt-ca/broker-ca.pem` in `.env`.

With no override or default file, the publisher uses Java's trusted CAs,
which normally cover Let's Encrypt. For an existing `ROOT.xml`, update
`mqtt.ca.path` or regenerate the context as described above. Restart HMDM
after replacing the certificate at the same path.

## Using custom SSL certificates in Docker Compose

1. If the Compose Certbot service is running, stop it with
   `docker compose stop certbot` before editing the Compose file. Comment
   out the entire `certbot` service in the selected Compose file.
2. Keep `PROTOCOL=https` and set `HTTPS_LETSENCRYPT=false` in `.env`.
   This flag controls the startup wait. By default HMDM checks for all three
   files every five seconds. Mosquitto waits for the chain and private key.
   With `false`, each service exits if its required files are missing.
3. Place the server certificate (`cert.pem`), full chain (`fullchain.pem`)
   and private key (`privkey.pem`) in PEM format under
   `./volumes/letsencrypt/live/<BASE_DOMAIN>/`. Replace `<BASE_DOMAIN>`
   with the hostname from `.env`. Keep the existing read-only HMDM mount.
4. Run `docker compose up -d hmdm-v7` to apply the settings. Arrange renewal
   with your certificate provider.

For a different directory, mount it read-only in HMDM and, if used, Mosquitto. Set
`HTTPS_CERT_PATH` to the path **inside the container**. For example, with
`./certs:/cert:ro`, set `HTTPS_CERT_PATH=/cert`.

To use plain HTTP, edit the contents of the docker-compose.yaml:

- Comment out the certbot: section
- Replace `443:8443` with `80:8080` in `hmdm-v7`
- Set the environment variable in the .env file: PROTOCOL=http

## Certificate renewal

The Compose Certbot service stays running and checks for renewal every 12 hours.
Tomcat reads the mounted certificates directly. The custom v7 build
can use the same PEM files for its embedded Artemis MQTT listener; configure
`MQTT_SERVER_URI` with `ssl://` (or use HTTPS with the embedded broker) and
keep the certificate hostname aligned with the device address. Verify MQTT
TLS behavior with the selected server ZIP before exposing the broker port.
