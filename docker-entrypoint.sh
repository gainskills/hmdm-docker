#!/bin/sh
set -e

HMDM_DIR=/opt/hmdm
TEMPLATE_DIR=$HMDM_DIR/templates
TOMCAT_DIR=/usr/local/tomcat
BASE_DIR=$TOMCAT_DIR/work
CACHE_DIR=$BASE_DIR/cache

: "${SQL_PASS:?Set SQL_PASS}"
SQL_PORT="${SQL_PORT:-5432}"
: "${SHARED_SECRET:?Set SHARED_SECRET}"
: "${MQTT_ADMIN_PASSWORD:?Set MQTT_ADMIN_PASSWORD}"
: "${JWT_SECRETKEY:?Set JWT_SECRETKEY}"

# Port and TLS defaults alone do not enable outgoing mail.
SMTP_PORT="${SMTP_PORT:-587}"
SMTP_SSL="${SMTP_SSL:-0}"
SMTP_STARTTLS="${SMTP_STARTTLS:-1}"
SMTPSSL_VER="${SMTPSSL_VER:-TLSv1.2}"
if [ -n "$SMTP_HOST$SMTP_USERNAME$SMTP_PASSWORD$SMTP_FROM" ]; then
    : "${SMTP_USERNAME:?Set SMTP_USERNAME for outgoing mail}"
    : "${SMTP_PASSWORD:?Set SMTP_PASSWORD for outgoing mail}"
    SMTP_HOST="${SMTP_HOST:-smtp.office365.com}"
    SMTP_FROM="${SMTP_FROM:-$SMTP_USERNAME}"
fi

# Escape an environment value first for an XML attribute and then for use as a
# sed replacement. This keeps the existing lightweight template approach while
# allowing generated passwords and URLs to contain XML/sed metacharacters.
xml_escape() {
    printf '%s' "$1" \
        | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

xml_sed_escape() {
    xml_escape "$1" | sed 's/[\\&]/\\&/g'
}

for DIR in cache files plugins logs; do
   [ -d "$BASE_DIR/$DIR" ] || mkdir -p "$BASE_DIR/$DIR"
done
[ -d /var/lib/hmdm/mqtt ] || mkdir -p /var/lib/hmdm/mqtt

# Select and persist the active server release before configuring Tomcat.
"$HMDM_DIR/update-web-app-docker.sh" --startup

if [ ! -f "$BASE_DIR/logback-hmdm.xml" ] || [ "$FORCE_RECONFIGURE" = "true" ]; then
    cp "$TEMPLATE_DIR/conf/logback_template.xml" "$BASE_DIR/logback-hmdm.xml"
fi

if [ ! -d "$BASE_DIR/emails" ] || [ "$FORCE_RECONFIGURE" = "true" ]; then
    cp -r "$TEMPLATE_DIR/emails" "$BASE_DIR/"
fi

if [ ! -d "$TOMCAT_DIR/conf/Catalina/localhost" ]; then
    mkdir -p "$TOMCAT_DIR/conf/Catalina/localhost"
fi

# USAGE_SCENARIO: private / shared; shared can be used only in Enterprise solution
USAGE_SCENARIO="${USAGE_SCENARIO:-private}"
SECURE_ENROLLMENT="${SECURE_ENROLLMENT:-1}"
STRICT_TRANSPORT_SECURITY="${STRICT_TRANSPORT_SECURITY:-0}"
PREVENT_DUPLICATE_ENROLLMENT="${PREVENT_DUPLICATE_ENROLLMENT:-0}"
LAUNCHER_PACKAGE="${LAUNCHER_PACKAGE:-com.hmdm.launcher}"
APK_TRUSTED_URL="${APK_TRUSTED_URL:-}"
PLUGIN_AUDIT_DISPLAY_FORWARDED_IP="${PLUGIN_AUDIT_DISPLAY_FORWARDED_IP:-}"
PROXY_ADDRESSES="${PROXY_ADDRESSES:-}"
PROXY_IP_HEADER="${PROXY_IP_HEADER:-}"
DEVICE_ALLOWED_ADDRESS="${DEVICE_ALLOWED_ADDRESS:-}"
UI_ALLOWED_ADDRESS="${UI_ALLOWED_ADDRESS:-}"

PROTOCOL="${PROTOCOL:-https}"
if [ -z "$BASE_DOMAIN" ]; then
    echo "Error: BASE_DOMAIN must be set"
    exit 1
fi
PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-$PROTOCOL://$BASE_DOMAIN}"
HTTPS_CERT_PATH="${HTTPS_CERT_PATH:-/etc/letsencrypt/live/$BASE_DOMAIN}"
MQTT_SERVER_URI=${MQTT_SERVER_URI:-${MQTT_SERVER_ADDRESS:-tcp://$BASE_DOMAIN}:${MQTT_PORT:-31000}}
MQTT_MSG_DELAY="${MQTT_MSG_DELAY:-100}"
MQTT_CLIENT_TAG="${MQTT_CLIENT_TAG:-hmdm}"
MQTT_EXTERNAL="${MQTT_EXTERNAL:-0}"
case "$MQTT_EXTERNAL" in
    1|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) MQTT_IS_EXTERNAL=1 ;;
    *) MQTT_IS_EXTERNAL=0 ;;
esac

# Default only the authority's port, preserving IPv6 brackets and URI suffixes.
MQTT_ADDRESS=${MQTT_SERVER_URI#*://}
MQTT_AUTHORITY=${MQTT_ADDRESS%%[/?#]*}
MQTT_HOST_PORT=${MQTT_AUTHORITY##*@}

# Android receives this host even when HMDM connects to its broker locally.
mqtt_host() {
    case "$1" in
        \[*\]*) printf '%s' "${1%%]*}]" ;;
        *) printf '%s' "${1%%:*}" ;;
    esac
}

mqtt_local_host() {
    case "$1" in
        \[*\]) printf '%s\n' "$1" | grep -Eiq '^\[([0:]+:0*1?|::ffff:127(\.[0-9]+){3})\]$' ;;
        *) printf '%s\n' "${1%.}" | grep -Eiq '^((.*\.)?localhost|0(\.0){0,3}|127(\.[0-9]+){0,3})$' ;;
    esac
}

MQTT_DEVICE_HOST=$(mqtt_host "$MQTT_HOST_PORT")
if [ -z "$MQTT_DEVICE_HOST" ] || mqtt_local_host "$MQTT_DEVICE_HOST"; then
    echo "Set MQTT_SERVER_ADDRESS or MQTT_SERVER_URI to a host reachable from Android devices." >&2
    exit 1
fi
case "${MQTT_HOST_PORT##*]}" in
    *:*) ;; # A colon outside IPv6 brackets marks an explicit port.
    *)
        MQTT_PREFIX=${MQTT_SERVER_URI%"$MQTT_ADDRESS"}
        MQTT_SUFFIX=${MQTT_ADDRESS#"$MQTT_AUTHORITY"}
        MQTT_SERVER_URI="$MQTT_PREFIX$MQTT_AUTHORITY:31000$MQTT_SUFFIX"
        ;;
esac

# When serving HTTPS with the embedded broker, run MQTT over TLS too (ssl:// scheme).
# The broker reads its certificate from the PEM paths in context.xml (ssl.pem.*) and
# reloads it in-process. Preserve host:port; leave external-broker URIs untouched.
if [ "$MQTT_IS_EXTERNAL" != "1" ] && [ "$PROTOCOL" = "https" ]; then
    MQTT_SERVER_URI="ssl://$(echo "$MQTT_SERVER_URI" | sed -E 's#^[a-z+]+://##')"
fi
SEND_STATISTICS="${SEND_STATISTICS:-0}"
HMDM_VARIANT="${HMDM_VARIANT:-os}"
JWT_VALIDITY="${JWT_VALIDITY:-86400}"
JWT_VALIDITYREMEMBERME="${JWT_VALIDITYREMEMBERME:-2592000}"
REBRANDING_NAME="${REBRANDING_NAME:-}"
REBRANDING_VENDOR_NAME="${REBRANDING_VENDOR_NAME:-}"
REBRANDING_VENDOR_LINK="${REBRANDING_VENDOR_LINK:-}"
REBRANDING_SIGNUP_LINK="${REBRANDING_SIGNUP_LINK:-}"
REBRANDING_TERMS_LINK="${REBRANDING_TERMS_LINK:-}"

# Stage rendering and all migrations together on the configuration filesystem.
# Tomcat runs as this user. Keep credentials private even during startup.
(
umask 077
context="$TOMCAT_DIR/conf/Catalina/localhost/ROOT.xml"
ROOT_XML=$(mktemp "$context.XXXXXX")
trap 'rm -f -- "$ROOT_XML"' EXIT
if [ -f "$context" ] && [ "$FORCE_RECONFIGURE" != "true" ]; then
    cat "$context" > "$ROOT_XML"
else
    # Using Ctrl+A (hex 01) as a delimiter because it's almost never in a password
	    DELIM=$(printf '\001')
	    sed \
	        -e "s${DELIM}_USAGE_SCENARIO_${DELIM}$(xml_sed_escape "$USAGE_SCENARIO")${DELIM}g" \
	        -e "s${DELIM}_SECURE_ENROLLMENT_${DELIM}$(xml_sed_escape "$SECURE_ENROLLMENT")${DELIM}g" \
	        -e "s${DELIM}_STRICT_TRANSPORT_SECURITY_${DELIM}$(xml_sed_escape "$STRICT_TRANSPORT_SECURITY")${DELIM}g" \
	        -e "s${DELIM}_PREVENT_DUPLICATE_ENROLLMENT_${DELIM}$(xml_sed_escape "$PREVENT_DUPLICATE_ENROLLMENT")${DELIM}g" \
	        -e "s${DELIM}_LAUNCHER_PACKAGE_${DELIM}$(xml_sed_escape "$LAUNCHER_PACKAGE")${DELIM}g" \
	        -e "s${DELIM}_APK_TRUSTED_URL_${DELIM}$(xml_sed_escape "$APK_TRUSTED_URL")${DELIM}g" \
	        -e "s${DELIM}_PLUGIN_AUDIT_DISPLAY_FORWARDED_IP_${DELIM}$(xml_sed_escape "$PLUGIN_AUDIT_DISPLAY_FORWARDED_IP")${DELIM}g" \
	        -e "s${DELIM}_SQL_HOST_${DELIM}$(xml_sed_escape "$SQL_HOST")${DELIM}g" \
	        -e "s${DELIM}_SQL_PORT_${DELIM}$(xml_sed_escape "$SQL_PORT")${DELIM}g" \
	        -e "s${DELIM}_SQL_BASE_${DELIM}$(xml_sed_escape "$SQL_BASE")${DELIM}g" \
	        -e "s${DELIM}_SQL_USER_${DELIM}$(xml_sed_escape "$SQL_USER")${DELIM}g" \
	        -e "s${DELIM}_SQL_PASS_${DELIM}$(xml_sed_escape "$SQL_PASS")${DELIM}g" \
	        -e "s${DELIM}_WEB_PROTOCOL_${DELIM}$(xml_sed_escape "$PROTOCOL")${DELIM}g" \
	        -e "s${DELIM}_BASE_DOMAIN_${DELIM}$(xml_sed_escape "$BASE_DOMAIN")${DELIM}g" \
	        -e "s${DELIM}_PUBLIC_BASE_URL_${DELIM}$(xml_sed_escape "$PUBLIC_BASE_URL")${DELIM}g" \
	        -e "s${DELIM}_SHARED_SECRET_${DELIM}$(xml_sed_escape "$SHARED_SECRET")${DELIM}g" \
	        -e "s${DELIM}_MQTT_SERVER_URI_${DELIM}$(xml_sed_escape "$MQTT_SERVER_URI")${DELIM}g" \
	        -e "s${DELIM}_MQTT_ADMIN_PASSWORD_${DELIM}$(xml_sed_escape "$MQTT_ADMIN_PASSWORD")${DELIM}g" \
	        -e "s${DELIM}_HTTPS_PRIVKEY_${DELIM}$(xml_sed_escape "$HTTPS_PRIVKEY")${DELIM}g" \
	        -e "s${DELIM}_HTTPS_FULLCHAIN_${DELIM}$(xml_sed_escape "$HTTPS_FULLCHAIN")${DELIM}g" \
	        -e "s${DELIM}_HTTPS_CERT_PATH_${DELIM}$(xml_sed_escape "$HTTPS_CERT_PATH")${DELIM}g" \
	        -e "s${DELIM}_SMTP_HOST_${DELIM}$(xml_sed_escape "$SMTP_HOST")${DELIM}g" \
	        -e "s${DELIM}_SMTP_PORT_${DELIM}$(xml_sed_escape "$SMTP_PORT")${DELIM}g" \
	        -e "s${DELIM}_SMTP_SSL_${DELIM}$(xml_sed_escape "$SMTP_SSL")${DELIM}g" \
	        -e "s${DELIM}_SMTP_STARTTLS_${DELIM}$(xml_sed_escape "$SMTP_STARTTLS")${DELIM}g" \
	        -e "s${DELIM}_SMTP_USERNAME_${DELIM}$(xml_sed_escape "$SMTP_USERNAME")${DELIM}g" \
	        -e "s${DELIM}_SMTP_PASSWORD_${DELIM}$(xml_sed_escape "$SMTP_PASSWORD")${DELIM}g" \
	        -e "s${DELIM}_SMTP_FROM_${DELIM}$(xml_sed_escape "$SMTP_FROM")${DELIM}g" \
	        -e "s${DELIM}_SMTPSSL_VER_${DELIM}$(xml_sed_escape "$SMTPSSL_VER")${DELIM}g" \
	        -e "s${DELIM}_MQTT_MSG_DELAY_${DELIM}$(xml_sed_escape "$MQTT_MSG_DELAY")${DELIM}g" \
	        -e "s${DELIM}_MQTT_CLIENT_TAG_${DELIM}$(xml_sed_escape "$MQTT_CLIENT_TAG")${DELIM}g" \
	        -e "s${DELIM}_MQTT_EXTERNAL_${DELIM}$(xml_sed_escape "$MQTT_IS_EXTERNAL")${DELIM}g" \
	        -e "s${DELIM}_SEND_STATISTICS_${DELIM}$(xml_sed_escape "$SEND_STATISTICS")${DELIM}g" \
	        -e "s${DELIM}_JWT_SECRETKEY_${DELIM}$(xml_sed_escape "$JWT_SECRETKEY")${DELIM}g" \
	        -e "s${DELIM}_JWT_VALIDITY_${DELIM}$(xml_sed_escape "$JWT_VALIDITY")${DELIM}g" \
	        -e "s${DELIM}_JWT_VALIDITYREMEMBERME_${DELIM}$(xml_sed_escape "$JWT_VALIDITYREMEMBERME")${DELIM}g" \
	        -e "s${DELIM}_REBRANDING_NAME_${DELIM}$(xml_sed_escape "$REBRANDING_NAME")${DELIM}g" \
	        -e "s${DELIM}_REBRANDING_VENDOR_NAME_${DELIM}$(xml_sed_escape "$REBRANDING_VENDOR_NAME")${DELIM}g" \
	        -e "s${DELIM}_REBRANDING_VENDOR_LINK_${DELIM}$(xml_sed_escape "$REBRANDING_VENDOR_LINK")${DELIM}g" \
	        -e "s${DELIM}_REBRANDING_SIGNUP_LINK_${DELIM}$(xml_sed_escape "$REBRANDING_SIGNUP_LINK")${DELIM}g" \
	        -e "s${DELIM}_REBRANDING_TERMS_LINK_${DELIM}$(xml_sed_escape "$REBRANDING_TERMS_LINK")${DELIM}g" \
	        -e "s${DELIM}_PROXY_ADDRESSES_${DELIM}$(xml_sed_escape "$PROXY_ADDRESSES")${DELIM}g" \
	        -e "s${DELIM}_PROXY_IP_HEADER_${DELIM}$(xml_sed_escape "$PROXY_IP_HEADER")${DELIM}g" \
	        -e "s${DELIM}_DEVICE_ALLOWED_ADDRESS_${DELIM}$(xml_sed_escape "$DEVICE_ALLOWED_ADDRESS")${DELIM}g" \
	        -e "s${DELIM}_UI_ALLOWED_ADDRESS_${DELIM}$(xml_sed_escape "$UI_ALLOWED_ADDRESS")${DELIM}g" \
	        "$TEMPLATE_DIR/conf/context_template.xml" > "$ROOT_XML"

    # Uncomment optional security and audit lines only when the variables are set
    if [ -n "$APK_TRUSTED_URL" ]; then
        sed -i 's|<!-- <Parameter name="apk.trusted.url" value="\(.*\)"/> -->|<Parameter name="apk.trusted.url" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$PLUGIN_AUDIT_DISPLAY_FORWARDED_IP" ]; then
        sed -i 's|<!-- <Parameter name="plugin.audit.display.forwarded.ip" value="\(.*\)"/> -->|<Parameter name="plugin.audit.display.forwarded.ip" value="\1"/>|g' "$ROOT_XML"
    fi

    # Uncomment reverse proxy lines only when the variables are set
    if [ -n "$PROXY_ADDRESSES" ]; then
        sed -i 's|<!-- <Parameter name="proxy.addresses" value="\(.*\)"/> -->|<Parameter name="proxy.addresses" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$PROXY_IP_HEADER" ]; then
        sed -i 's|<!-- <Parameter name="proxy.ip.header" value="\(.*\)"/> -->|<Parameter name="proxy.ip.header" value="\1"/>|g' "$ROOT_XML"
    fi

    # Uncomment the IP restriction lines only when the variables are set
    if [ -n "$DEVICE_ALLOWED_ADDRESS" ]; then
        sed -i 's|<!-- <Parameter name="device.allowed.address" value="\(.*\)"/> -->|<Parameter name="device.allowed.address" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$UI_ALLOWED_ADDRESS" ]; then
        sed -i 's|<!-- <Parameter name="ui.allowed.address" value="\(.*\)"/> -->|<Parameter name="ui.allowed.address" value="\1"/>|g' "$ROOT_XML"
    fi

    # Uncomment rebranding lines only when the variables are set (Enterprise only)
    if [ -n "$REBRANDING_NAME" ]; then
        sed -i 's|<!-- <Parameter name="rebranding.name" value="\(.*\)"/> -->|<Parameter name="rebranding.name" value="\1"/>|g' "$ROOT_XML"
        sed -i 's|<!-- <Parameter name="rebranding.mobile.name" value="\(.*\)"/> -->|<Parameter name="rebranding.mobile.name" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$REBRANDING_VENDOR_NAME" ]; then
        sed -i 's|<!-- <Parameter name="rebranding.vendor.name" value="\(.*\)"/> -->|<Parameter name="rebranding.vendor.name" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$REBRANDING_VENDOR_LINK" ]; then
        sed -i 's|<!-- <Parameter name="rebranding.vendor.link" value="\(.*\)"/> -->|<Parameter name="rebranding.vendor.link" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$REBRANDING_SIGNUP_LINK" ]; then
        sed -i 's|<!-- <Parameter name="rebranding.signup.link" value="\(.*\)"/> -->|<Parameter name="rebranding.signup.link" value="\1"/>|g' "$ROOT_XML"
    fi
    if [ -n "$REBRANDING_TERMS_LINK" ]; then
        sed -i 's|<!-- <Parameter name="rebranding.terms.link" value="\(.*\)"/> -->|<Parameter name="rebranding.terms.link" value="\1"/>|g' "$ROOT_XML"
    fi
fi

# Migrate persisted pre-Java-21 context files without overwriting unrelated
# operator customizations. FORCE_RECONFIGURE remains available for a full reset.
if grep -q 'name="log4j.config"' "$ROOT_XML"; then
    echo "Migrating persisted logging configuration from Log4j to Logback..."
    sed -i \
        -e 's/name="log4j.config"/name="logback.config"/' \
        -e 's#log4j-hmdm\.xml#logback-hmdm.xml#' \
        "$ROOT_XML"
fi

# Before JKS, the embedded listener was stored as host:port. Recognize the
# saved address even if an earlier startup has already migrated Log4j.
if grep -Eq '^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.server\.uri"[^>]*value="[^"/]+:[0-9]+"' "$ROOT_XML"; then
    echo "Migrating legacy MQTT listener and missing credentials..."
    (
        tmp=$(mktemp "$ROOT_XML.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        scheme=tcp
        if [ "$PROTOCOL" = https ]; then scheme=ssl; fi
        # Use the saved mode when present. Never upgrade an external broker to TLS.
        if grep '^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.external"' "$ROOT_XML" |
            grep -Eiq '[[:space:]]value="(1|true|yes)"'; then
            scheme=tcp
        fi
        MQTT_PASSWORD_XML=$(xml_escape "$MQTT_ADMIN_PASSWORD") \
        JWT_KEY_XML=$(xml_escape "$JWT_SECRETKEY") \
        KEY_PATH_XML=$(xml_escape "$HTTPS_CERT_PATH/$HTTPS_PRIVKEY") \
        CERT_PATH_XML=$(xml_escape "$HTTPS_CERT_PATH/$HTTPS_FULLCHAIN") \
        awk -v scheme="$scheme" '
            function add(name, value) {
                if (!(name in saved))
                    printf "    <Parameter name=\"%s\" value=\"%s\"/>\n", name, value
            }
            /^[[:space:]]*<Parameter[[:space:]]/ && match($0, /name="[^"]+"/) {
                name = substr($0, RSTART + 6, RLENGTH - 7)
                saved[name] = 1
                if (name == "mqtt.server.uri") sub(/value="/, "value=\"" scheme "://")
            }
            /^[[:space:]]*<\/Context>/ {
                add("mqtt.external", "0")
                add("mqtt.admin.password", ENVIRON["MQTT_PASSWORD_XML"])
                add("jwt.secretkey", ENVIRON["JWT_KEY_XML"])
                if (!("ssl.keystore.password" in saved))
                    add("ssl.pem.key.path", ENVIRON["KEY_PATH_XML"])
                if (!("ssl.keystore.path" in saved && "ssl.keystore.password" in saved))
                    add("ssl.pem.cert.path", ENVIRON["CERT_PATH_XML"])
                complete = 1
            }
            { print }
            END { if (!complete) exit 1 }
        ' "$ROOT_XML" > "$tmp"
        mv -f "$tmp" "$ROOT_XML"
    )
fi

if grep -q 'name="ssl.keystore.password"' "$ROOT_XML"; then
    echo "Migrating persisted MQTT TLS configuration from JKS to PEM..."
    MIGRATE_KEY_PATH=$(xml_sed_escape "$HTTPS_CERT_PATH/$HTTPS_PRIVKEY")
    MIGRATE_CERT_PATH=$(xml_sed_escape "$HTTPS_CERT_PATH/$HTTPS_FULLCHAIN")
    sed -i \
        -e "/name=\"ssl.keystore.password\"/c\\    <Parameter name=\"ssl.pem.key.path\" value=\"$MIGRATE_KEY_PATH\"/>" \
        -e "/name=\"ssl.keystore.path\"/c\\    <Parameter name=\"ssl.pem.cert.path\" value=\"$MIGRATE_CERT_PATH\"/>" \
        "$ROOT_XML"
    # Only upgrade an explicitly embedded listener. The saved broker mode
    # and address can differ from the current environment.
    if [ "$PROTOCOL" = "https" ] &&
        grep '^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.external"' "$ROOT_XML" |
        grep -Eiq '[[:space:]]value="(0|false|no)"'; then
        sed -i '/^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.server\.uri"/s|value="tcp://|value="ssl://|' "$ROOT_XML"
    fi
fi

# HMDM creates this local PEM configuration and its parent directory on startup.
# Artemis watches the referenced certificate/key files for renewal; Certbot does
# not manage this configuration. Keep existing PEM-based configurations aligned
# with the template without replacing operator-provided config paths.
if grep -q 'name="ssl.pem.cert.path"' "$ROOT_XML" && ! grep -q 'name="ssl.pem.config.path"' "$ROOT_XML"; then
    sed -i \
        '/name="ssl.pem.cert.path"/a\    <Parameter name="ssl.pem.config.path" value="/var/lib/hmdm/mqtt/mqtt-broker.pemcfg"/>' \
        "$ROOT_XML"
fi

# Repair old embedded bind addresses only. Keep the saved scheme, port and mode.
saved_mqtt_uri=$(sed -n '/^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.server\.uri"/s/.*[[:space:]]value="\([^"]*\)".*/\1/p' "$ROOT_XML")
if [ -n "$saved_mqtt_uri" ]; then
    saved_authority=${saved_mqtt_uri#*://}
    saved_authority=${saved_authority%%[/?#]*}
    saved_host=$(mqtt_host "${saved_authority##*@}")
    if mqtt_local_host "$saved_host"; then
        if grep '^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.external"' "$ROOT_XML" |
            grep -Eiq '[[:space:]]value="(1|true|yes)"'; then
            echo "External MQTT host in ROOT.xml must be reachable from Android devices. Update mqtt.server.uri." >&2
            exit 1
        fi
        echo "Migrating embedded MQTT address for Android devices..."
        case "$saved_authority" in
            *@*) echo "Remove credentials from mqtt.server.uri in ROOT.xml before migration." >&2; exit 1 ;;
        esac
        device_host=$(xml_sed_escape "$MQTT_DEVICE_HOST")
        sed -i -E '/^[[:space:]]*<Parameter[[:space:]][^>]*name="mqtt\.server\.uri"/s#(value="([a-zA-Z]+://)?)(\[[^]]+\]|[^:/"]+)#\1'"$device_host"'#' "$ROOT_XML"
    fi
fi

if [ ! -s "$ROOT_XML" ]; then
    echo "Empty ROOT.xml. Restore a backup or set FORCE_RECONFIGURE=true to regenerate it." >&2
    exit 1
fi
if [ -f "$context" ] && cmp -s "$ROOT_XML" "$context" && [ "$(stat -Lc %u "$context")" = "$(id -u)" ]; then
    [ "$(stat -Lc %a "$context")" = 600 ] || chmod 600 "$context"
else
    mv -fT "$ROOT_XML" "$context"
fi
)

if [ "$INSTALL_LANGUAGE" != "ru" ]; then
    INSTALL_LANGUAGE=en
fi

if [ ! -f "$BASE_DIR/init.sql" ] || [ "$FORCE_RECONFIGURE" = "true" ]; then
    (
        # init.sql marks completed initialization. Keep the previous copy on failure.
        sql_tmp=$(mktemp "$BASE_DIR/.init.sql.XXXXXX")
        apk_tmp=
        trap 'rm -f -- "$sql_tmp" ${apk_tmp:+"$apk_tmp"}' EXIT
        sed \
            -e "s#_ADMIN_EMAIL_#$ADMIN_EMAIL#g" \
            -e "s#_HMDM_CLIENT_VERSION_#$CLIENT_VERSION#g" \
            -e "s#_HMDM_VARIANT_#$HMDM_VARIANT#g" \
            -e "s#_WEB_PROTOCOL_#$PROTOCOL#g" \
            -e "s#_BASE_DOMAIN_#$BASE_DOMAIN#g" \
            "$TEMPLATE_DIR/sql/hmdm_init.$INSTALL_LANGUAGE.sql" > "$sql_tmp"

        # Use the upstream APK source independently of the WAR download host.
        apk_paths=$(sed -n "s|.*'https://h-mdm[.]com\\(/files/[^/']*[.]apk\\)'.*|\\1|p" "$sql_tmp")
        if [ -z "$apk_paths" ]; then
            echo "No APK URLs found in the initialization template" >&2
            exit 1
        fi
        while IFS= read -r apk_path; do
            destination="$BASE_DIR$apk_path"
            if [ -f "$destination" ]; then
                continue
            fi
            apk_tmp=$(mktemp "$BASE_DIR/files/.apk.XXXXXX.part")
            wget -O "$apk_tmp" "https://h-mdm.com$apk_path"
            if [ ! -s "$apk_tmp" ]; then
                echo "Empty APK download: $apk_path" >&2
                exit 1
            fi
            chmod 644 "$apk_tmp"
            mv -f "$apk_tmp" "$destination"
            apk_tmp=
        done <<EOF
$apk_paths
EOF

        sed -i "s#https://h-mdm.com#$PUBLIC_BASE_URL#g" "$sql_tmp"
        mv -f "$sql_tmp" "$BASE_DIR/init.sql"
    )
fi

# HTTPS uses certbot PEM files directly (Tomcat connector + MQTT broker over TLS).
# Validate the files are present so a misconfiguration fails fast and clearly.
if [ "$PROTOCOL" = "https" ]; then
    if [ "$HTTPS_LETSENCRYPT" = "true" ]; then
        echo "Looking for SSL keys in $HTTPS_CERT_PATH..."
        # If started by docker-compose, let's wait until certbot completes
        until [ -f "$HTTPS_CERT_PATH/$HTTPS_PRIVKEY" ] && \
              [ -f "$HTTPS_CERT_PATH/$HTTPS_CERT" ] && \
              [ -f "$HTTPS_CERT_PATH/$HTTPS_FULLCHAIN" ]; do
            echo "Keys not found, waiting..."
            sleep 5
        done
    fi
    for CERT_FILE in "$HTTPS_PRIVKEY" "$HTTPS_CERT" "$HTTPS_FULLCHAIN"; do
        if [ ! -f "$HTTPS_CERT_PATH/$CERT_FILE" ]; then
            echo "Error: certificate file $HTTPS_CERT_PATH/$CERT_FILE not found"
            exit 1
        fi
    done
fi

DELIM=$(printf '\001')
sed \
    -e "s${DELIM}_HTTPS_CERT_PATH_${DELIM}$(xml_sed_escape "$HTTPS_CERT_PATH")${DELIM}g" \
    -e "s${DELIM}_HTTPS_PRIVKEY_${DELIM}$(xml_sed_escape "$HTTPS_PRIVKEY")${DELIM}g" \
    -e "s${DELIM}_HTTPS_CERT_${DELIM}$(xml_sed_escape "$HTTPS_CERT")${DELIM}g" \
    -e "s${DELIM}_HTTPS_FULLCHAIN_${DELIM}$(xml_sed_escape "$HTTPS_FULLCHAIN")${DELIM}g" \
    "$TEMPLATE_DIR/conf/server_template.xml" > "$TOMCAT_DIR/conf/server.xml"

if [ "$PROTOCOL" != "https" ]; then
    sed -i \
        -e '/org.apache.catalina.security.TLSCertificateReloadListener/d' \
        -e '/HMDM_HTTPS_CONNECTOR_START/,/HMDM_HTTPS_CONNECTOR_END/d' \
        "$TOMCAT_DIR/conf/server.xml"
fi

# Waiting for the database
until PGPASSWORD=$SQL_PASS psql -h "$SQL_HOST" -p "$SQL_PORT" -U "$SQL_USER" -d "$SQL_BASE" -c '\q'; do
  echo "Waiting for the PostgreSQL database..."
  sleep 5
done

# Avoid delays due to an issue with a random number
JAVA_SECURITY_FILE="/opt/java/openjdk/conf/security/java.security"
if [ -f "$JAVA_SECURITY_FILE" ]; then
    # Using # as sed delimiter
    sed 's#securerandom.source=file:/dev/random#securerandom.source=file:/dev/urandom#g' "$JAVA_SECURITY_FILE" > "$JAVA_SECURITY_FILE.tmp" && \
    mv "$JAVA_SECURITY_FILE.tmp" "$JAVA_SECURITY_FILE"
else
    echo "Warning: $JAVA_SECURITY_FILE not found. Skipping modification."
fi

exec catalina.sh run
#sleep 100000
