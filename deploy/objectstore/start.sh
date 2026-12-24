#!/usr/bin/env bash
# Starts SeaweedFS (S3 API) OUTSIDE the kind cluster so backups survive cluster loss.
# Needs secrets/s3.json (not committed). Image pinned by digest (SeaweedFS 4.59).
set -euo pipefail
cd "$(dirname "$0")/../.."

IMAGE="chrislusf/seaweedfs@sha256:99e4fa17c0e5e449e75faa67957a6216b4c342f9c5ab868474c25d5f028c3aef"

docker volume create pgdr-seaweed-data >/dev/null
docker run -d --name seaweedfs --restart unless-stopped \
  --network kind \
  -v pgdr-seaweed-data:/data \
  -v "$PWD/secrets/s3.json":/etc/seaweedfs/s3.json:ro \
  "$IMAGE" \
  server -dir=/data -master.volumeSizeLimitMB=512 \
  -s3 -s3.config=/etc/seaweedfs/s3.json -s3.port=8333
