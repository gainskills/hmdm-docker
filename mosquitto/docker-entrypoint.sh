#!/bin/sh
set -eu
umask 077
: "${SHARED_SECRET:?Set SHARED_SECRET}"
: "${MQTT_ADMIN_PASSWORD:?Set MQTT_ADMIN_PASSWORD}"
: "${HTTPS_CERT_PATH:?Set HTTPS_CERT_PATH}"

cd /etc/mosquitto
# The server and launcher use this exact derivation for the shared device login.
device=$(printf 'hmdm%s' "$SHARED_SECRET" | sha1sum | cut -d' ' -f1 | tr a-f A-F)
unset SHARED_SECRET
case "$MQTT_ADMIN_PASSWORD" in
    *"$(printf '\r')"*|*'
'*) echo "MQTT_ADMIN_PASSWORD must be a single line" >&2; exit 1 ;;
esac
printf '%s\n' "$MQTT_ADMIN_PASSWORD" "$MQTT_ADMIN_PASSWORD" | mosquitto_passwd -c passwd admin
unset MQTT_ADMIN_PASSWORD
printf '%s\n' "$device" "$device" | mosquitto_passwd passwd hmdm
printf '%s\n' '-u hmdm' "-P $device" > probe
unset device
cp /opt/hmdm/acl acl
cp /opt/hmdm/mosquitto.conf mosquitto.conf
chown root:mosquitto .
chmod 0750 .
chown mosquitto:mosquitto passwd acl mosquitto.conf /var/lib/mosquitto

chain="$HTTPS_CERT_PATH/fullchain.pem"
key="$HTTPS_CERT_PATH/privkey.pem"
until [ -s "$chain" ] && [ -s "$key" ]; do
    if [ "$HTTPS_LETSENCRYPT" != true ]; then
        echo "Missing or empty MQTT TLS file. Check $chain and $key." >&2
        exit 1
    fi
    echo "Waiting for MQTT TLS files in $HTTPS_CERT_PATH" >&2
    sleep 5
done

stage_tls() {
    cp "$chain" fullchain.new && cp "$key" privkey.new &&
    chown mosquitto:mosquitto fullchain.new privkey.new &&
    mv fullchain.new fullchain.pem && mv privkey.new privkey.pem
}
stage_tls
# Keep the certificate watcher separate from the unprivileged broker.
# If the host denies SIGHUP, ask Compose to restart this container.
su -s /bin/sh mosquitto -c "exec mosquitto -c /etc/mosquitto/mosquitto.conf" &
broker=$!
supervisor=$$
trap 'echo "Reload signal denied. Restarting to load the renewed certificate." >&2; exit 1' USR1
trap 'kill -TERM "$broker" 2>/dev/null || exit 0; wait "$broker"; exit' TERM INT
(
    while sleep 60; do
        if ! cmp -s "$chain" fullchain.pem || ! cmp -s "$key" privkey.pem; then
            if stage_tls; then
                if ! kill -HUP "$broker"; then
                    kill -USR1 "$supervisor"
                    exit 1
                fi
            else
                echo "MQTT certificate copy failed, retrying" >&2
            fi
        fi
    done
) &
wait "$broker"
