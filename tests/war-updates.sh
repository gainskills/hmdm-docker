#!/bin/bash
# Exercise the startup scripts in an isolated Tomcat tree, without a server.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH" TOMCAT_HOME="$tmp/tomcat"
export HMDM_URL=https://example.test/hmdm-java21-5.9.0-os.war
export DOWNLOAD_CREDENTIALS= FORCE_RECONFIGURE=false HMDM_WAR_SHA256=
export SQL_PASS=fixture SHARED_SECRET=fixture MQTT_ADMIN_PASSWORD=fixture JWT_SECRETKEY=fixture
unset SMTP_HOST SMTP_USERNAME SMTP_PASSWORD SMTP_FROM
mkdir -p "$TOMCAT_HOME/work/files"
sed "s|/usr/local/tomcat|$TOMCAT_HOME|g" update-web-app-docker.sh > "$tmp/update-web-app-docker.sh"
chmod +x "$tmp/update-web-app-docker.sh"
sed -e "s|/usr/local/tomcat|$TOMCAT_HOME|g" -e "s|/opt/hmdm|$tmp|g" \
    -e "s|/var/lib/hmdm/mqtt|$tmp/mqtt|g" -e '/^if .*logback-hmdm.xml/,$d' \
    docker-entrypoint.sh > "$tmp/start"
cat > "$tmp/wget" <<'FETCH'
#!/bin/sh
set -eu
[ "$2" = -O ]
printf '%s' "${1##*/}" > "$3"
echo download >> "$TOMCAT_HOME/downloads"
[ "${FAIL_FETCH:-}" != yes ]
FETCH
chmod +x "$tmp/wget"
root="$TOMCAT_HOME/webapps/ROOT.war"
boot() {
    sh "$tmp/start"
    [[ $(cat "$root") == "$1" ]] || { echo "Expected $1, got $(cat "$root")" >&2; exit 1; }
}
queue() {
    local file="$TOMCAT_HOME/work/files/$1"
    printf '%s' "$1" > "$file"
    echo "$file" > "$TOMCAT_HOME/work/files/hmdm_web_update_manifest.txt"
}
original=hmdm-java21-5.9.0-os.war
panel=hmdm-5.10.0-os.war
boot "$original"
queue "$panel"
boot "$panel"
boot "$panel"
rm "$root"
boot "$panel"
HMDM_URL=https://example.test/hmdm-java21-5.8.0-os.war
boot "$panel"
[[ $(wc -l < "$TOMCAT_HOME/downloads") == 1 ]]
HMDM_URL=https://example.test/hmdm-java21-5.10.0.1-os.war
boot hmdm-java21-5.10.0.1-os.war
queue "$original"
boot hmdm-java21-5.10.0.1-os.war
HMDM_URL=https://example.test/latest.war
boot hmdm-java21-5.10.0.1-os.war
HMDM_URL="https://example.test/$original"
FORCE_RECONFIGURE=true boot "$original"
queue "$panel"
HMDM_WAR_SHA256=$(printf %s "$original" | sha256sum | cut -d' ' -f1)
boot "$original"
HMDM_WAR_SHA256=$(printf bad | sha256sum | cut -d' ' -f1)
if sh "$tmp/start"; then echo 'Accepted bad checksum' >&2; exit 1; fi
[[ $(cat "$root") == "$original" ]]
HMDM_WAR_SHA256=
if FAIL_FETCH=yes FORCE_RECONFIGURE=true sh "$tmp/start"; then exit 1; fi
[[ $(cat "$root") == "$original" ]]
# A direct panel update must also survive recreation during a later startup.
"$tmp/update-web-app-docker.sh"
rm "$root"
boot "$panel"
# An existing ROOT matching a cached artifact can be adopted before first upgrade.
rm "$TOMCAT_HOME/work/cache/active.war"
boot "$panel"
# An unidentifiable pre-existing installation must not be silently downgraded.
rm "$TOMCAT_HOME/work/cache/active.war"
printf '%s' legacy > "$root"
boot legacy
rm "$root"
boot legacy
FORCE_RECONFIGURE=true boot "$original"
# An explicit checksum pin takes precedence even over a newer active version.
queue "$panel"
boot "$panel"
HMDM_WAR_SHA256=$(printf %s "$original" | sha256sum | cut -d' ' -f1)
boot "$original"
# An extensionless download must survive restart and container recreation.
cache="$TOMCAT_HOME/work/cache"
HMDM_WAR_SHA256=
HMDM_URL='https://example.test/download?id=123'
rm "$cache/active.war" "$root"
boot 'download?id=123'
downloads=$(wc -l < "$TOMCAT_HOME/downloads")
boot 'download?id=123'
rm "$root"
boot 'download?id=123'
HMDM_WAR_SHA256=$(printf %s 'download?id=123' | sha256sum | cut -d' ' -f1)
boot 'download?id=123'
[[ $(wc -l < "$TOMCAT_HOME/downloads") == "$downloads" ]]

# Reject unrelated files, directories and targets outside the cache.
HMDM_WAR_SHA256=
key=$(printf %s "$HMDM_URL" | sha256sum | cut -d' ' -f1)
printf invalid > "$cache/download"
mkdir "$cache/$key-directory"
ln -s "$root" "$cache/$key-link"
for target in download "$key-directory" "$key-link" ../../webapps/ROOT.war; do
    ln -sfn "$target" "$cache/active.war"
    if sh "$tmp/start"; then echo "Accepted invalid target: $target" >&2; exit 1; fi
done
echo 'WAR update checks passed'
