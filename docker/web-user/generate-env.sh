#!/bin/sh
# Runs automatically on container start (nginx's own /docker-entrypoint.d/
# mechanism) — overwrites the checked-in public/env.js stub with the real
# runtime API URL, since `vite build` already baked import.meta.env.VITE_API_URL
# into the JS bundle and can't be changed after the fact.
#
# Written to /tmp, not the HTML dir: nginx runs as uid 101 and the HTML dir is
# root-owned (and read-only in Kubernetes). nginx.conf serves /env.js from
# here.
set -eu

cat > /tmp/env.js <<EOF
window.__ENV__ = { VITE_API_URL: "${VITE_API_URL:-}" };
EOF
