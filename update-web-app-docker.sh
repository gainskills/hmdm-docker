#!/bin/bash
# Deploy one verified v7 release before Tomcat starts.
set -euo pipefail
tomcat=/usr/local/tomcat
cache="$tomcat/work/cache"
helper="$(dirname "$0")/deploy-release.py"
if [[ ${1:-} == --list-cache ]]; then
    exec python3 "$helper" --list-cache "$cache"
fi
if [[ ${1:-} != --startup ]]; then
    echo "WAR-only updates are disabled. Set HMDM_URL and HMDM_SHA256 to a release ZIP and recreate HMDM." >&2
    exit 1
fi

: "${HMDM_URL:?Set HMDM_URL to the release ZIP}"
: "${HMDM_SHA256:?Set HMDM_SHA256 to the release ZIP checksum}"
if [[ ! $HMDM_SHA256 =~ ^[a-fA-F0-9]{64}$ ]]; then
    echo "HMDM_SHA256 must contain exactly 64 hexadecimal characters." >&2
    exit 1
fi

mkdir -p "$cache"
if [[ -f "$tomcat/work/files/hmdm_web_update_manifest.txt" ]]; then
    echo "Ignoring pending WAR-only update. The configured ZIP selects both WAR and libraries." >&2
fi

digest=${HMDM_SHA256,,}
archive="$cache/$digest.zip"
verified() {
    [[ -s $1 && -f $1 && ! -L $1 ]] && [[ $(sha256sum < "$1") == "$digest  -" ]]
}

if ! verified "$archive"; then
    echo "Downloading v7 release ZIP..."
    download=$(mktemp "$cache/.download.XXXXXX")
    trap 'rm -f -- "$download"' EXIT
    # Existing private downloads supply whitespace-separated wget options.
    read -r -a options <<< "${DOWNLOAD_CREDENTIALS:-}"
    wget -q "${options[@]}" --dns-timeout=10 --connect-timeout=10 \
        --read-timeout=60 --tries=3 --waitretry=5 -O "$download" -- "$HMDM_URL" || {
        echo "Release download failed. Check HMDM_URL and download credentials." >&2
        exit 1
    }
    if ! verified "$download"; then
        echo "Release ZIP checksum mismatch. Check HMDM_SHA256." >&2
        exit 1
    fi
    # Keep the cleanup trap active until Python has checked the contents.
    python3 "$helper" "$download" "$tomcat" "$archive"
else
    echo "Reusing verified release ZIP $digest"
    exec python3 "$helper" "$archive" "$tomcat"
fi
