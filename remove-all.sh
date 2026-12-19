#!/bin/bash
set -e

# Resolve Compose and the bind mounts from the same project directory.
cd -- "$(dirname -- "$0")"

echo "This reset permanently deletes the HMDM database, work files and saved configuration."
echo "It also removes the project's containers, Docker volumes and images."
if ! read -r -p 'Type "erase" to continue: ' response || [[ $response != erase ]]; then
    echo "Removal cancelled"
    exit 0
fi

if ! read -r -p "Also delete the certificate directory (volumes/letsencrypt)? [y/N] " remove_certs; then
    echo "Removal cancelled"
    exit 0
fi

if ! docker compose down --remove-orphans -v --rmi all; then
    echo "Compose shutdown failed. No bind-mounted directories were deleted." >&2
    exit 1
fi

rm -rf -- volumes/db volumes/work volumes/hmdm-config
case "$remove_certs" in
    [Yy]|[Yy][Ee][Ss]) rm -rf -- volumes/letsencrypt ;;
    *) echo "Certificate directory preserved." ;;
esac
echo "HMDM reset complete."
