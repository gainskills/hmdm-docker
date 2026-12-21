#!/bin/sh
set -e
cd -- "$(dirname -- "$0")"

# Keep the v7 image separate from the existing Java 21 deployment.
docker build --no-cache -t hmdm:v7-local .
