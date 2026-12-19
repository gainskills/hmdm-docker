#!/bin/bash
# Select a server release for startup or apply a pending web-panel update.
set -euo pipefail

tomcat=/usr/local/tomcat
cache="$tomcat/work/cache"
manifest="$tomcat/work/files/hmdm_web_update_manifest.txt"
root="$tomcat/webapps/ROOT.war"
# A relative symlink keeps the selected artifact and its original filename
# together on the persistent work mount, even when webapps is recreated.
active="$cache/active.war"
mkdir -p "$cache" "$tomcat/webapps"

release() {
    # Match upstream and Java 21 filenames, including four-part patch versions.
    local name=${1##*/}
    if [[ $name =~ ^([a-f0-9]{64}-)?hmdm(-java21)?-([0-9]+(\.[0-9]+)+)(-[[:alpha:]]+)?\.war$ ]]; then
        printf '%s' "${BASH_REMATCH[3]}"
    fi
}

newer() {
    local candidate current
    candidate=$(release "$1")
    current=$(release "$2")
    if [[ -z $candidate || -z $current ]]; then
        echo 'Cannot compare WAR versions. Keeping the active release.' >&2
        return 1
    fi
    [[ $candidate != "$current" && $(printf '%s\n' "$current" "$candidate" | sort -V | tail -1) == "$candidate" ]]
}

digest() {
    sha256sum < "$1" | cut -d' ' -f1
}

pin=${HMDM_WAR_SHA256:-}
force=${FORCE_RECONFIGURE:-false}
pending=
if [[ -f $manifest ]]; then
    pending=$(cat "$manifest")
    if [[ ! -f $pending || ! -s $pending ]]; then
        echo 'Pending web-panel WAR is missing or empty.' >&2
        pending=
    fi
fi
if [[ ${1:-} != --startup ]]; then
    if [[ -z $pending ]]; then
        echo 'No pending web-panel update.'
        exit 0
    elif [[ -n $pin || $force == true ]]; then
        echo 'Web-panel update deferred by checksum pin or forced configuration.'
        exit 0
    fi
fi

selected=
if [[ -n $pin || $force == true ]]; then
    # An explicit selection can also repair a missing active cache entry.
    selected=
elif [[ -L $active ]]; then
    target=$(readlink "$active")
    # URL-keyed downloads retain the endpoint name, which may lack a .war
    # suffix. Also accept older WAR filenames adopted from the cache.
    if [[ $target == */* || ( $target != *.war && ! $target =~ ^[a-f0-9]{64}-.+$ ) ||
          -L $cache/$target || ! -f $active || ! -s $active ]]; then
        echo 'Invalid or missing active WAR cache entry.' >&2
        exit 1
    fi
    selected="$cache/$target"
elif [[ -s $root ]]; then
    # Adopt the pre-upgrade installation without guessing from the newest cache entry.
    for file in "$cache"/*.war; do
        if [[ -f $file ]] && cmp -s "$root" "$file"; then
            selected=$file
            break
        fi
    done
    if [[ -z $selected ]]; then
        selected="$cache/$(digest "$root")-legacy.war"
        cp "$root" "$selected.tmp"
        mv -f "$selected.tmp" "$selected"
    fi
fi

if [[ ${1:-} == --startup ]]; then
    : "${HMDM_URL:?Set HMDM_URL}"
    name=$(basename -- "${HMDM_URL%%\?*}")
    key=$(printf '%s' "$HMDM_URL" | sha256sum | cut -d' ' -f1)
    configured="$cache/$key-$name"
    if [[ -z $selected ]] || newer "$configured" "$selected"; then
        source=$configured
        if [[ $force == true || ! -s $configured ]] ||
           [[ -n $pin && $(digest "$configured") != "${pin,,}" ]]; then
            echo "Downloading $name"
            source=$(mktemp "$cache/.download.XXXXXX")
            trap 'rm -f "$source"' EXIT
            # DOWNLOAD_CREDENTIALS contains wget options for private releases.
            wget ${DOWNLOAD_CREDENTIALS:-} "$HMDM_URL" -O "$source"
        fi
        if [[ ! -s $source || ( -n $pin && $(digest "$source") != "${pin,,}" ) ]]; then
            echo 'Empty WAR or SHA256 verification failed.' >&2
            exit 1
        fi
        if [[ $source != "$configured" ]]; then
            mv -f "$source" "$configured"
            trap - EXIT
        fi
        selected=$configured
    fi
fi

install_pending=false
if [[ -n $pending ]]; then
    if [[ -n $pin || $force == true ]]; then
        echo 'Web-panel update deferred by checksum pin or forced configuration.'
    elif [[ -z $selected ]] || newer "$pending" "$selected"; then
        selected="$cache/$(digest "$pending")-${pending##*/}"
        install_pending=true
        cp "$pending" "$selected.tmp"
        mv -f "$selected.tmp" "$selected"
    else
        echo 'Skipping web-panel update without a newer release.'
    fi
fi

if [[ -n $selected ]]; then
    ln -sfn "${selected##*/}" "$active.tmp"
    mv -Tf "$active.tmp" "$active"
    if ! cmp -s "$selected" "$root"; then
        echo "Deploying ${selected##*/} as ROOT.war"
        cp "$selected" "$root.tmp"
        chmod 644 "$root.tmp"
        mv -f "$root.tmp" "$root"
    fi
    if [[ $install_pending == true ]]; then
        rm -f "$manifest" "$pending"
    fi
fi
