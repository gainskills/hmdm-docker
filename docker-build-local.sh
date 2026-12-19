#!/bin/sh
set -e
cd -- "$(dirname -- "$0")"

# Build once for Compose and for existing users of the versioned tag.
docker build --no-cache \
  --build-arg CLIENT_VERSION=6.40 \
  -t headwindmdm/hmdm:0.1.7 \
  -t hanbaobao2005/hmdm:java21-261010 .
