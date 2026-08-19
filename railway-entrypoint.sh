#!/usr/bin/env bash
#
# Railway wrapper around Lychee's own entrypoint.
#
# Runs the four boot-time steps Railway needs, then hands over to
# /usr/local/bin/entrypoint.sh unchanged so all of upstream's validation,
# permission handling and privilege drop still apply.
set -euo pipefail

UPLOADS_DIR="${LYCHEE_UPLOADS:-/app/public/uploads}"
SKELETON_DIR="/opt/lychee-uploads-skeleton"

run_as_www() { gosu www-data "$@"; }

echo "🚂 Railway entrypoint for Lychee"

# ---------------------------------------------------------------------------
# 1. APP_KEY
# ---------------------------------------------------------------------------
# Laravel wants a key whose base64 payload decodes to exactly 32 bytes, and
# Lychee's 01-validate-env.sh enforces that. Railway's ${{secret(N)}} emits
# alphanumerics -- valid base64 of the wrong length -- so no value of N can
# satisfy it. Derive the key instead: SHA-256 is deterministic, so every boot
# and every replica computes the identical key with no coordination, while the
# template still gets to generate LYCHEE_APP_SECRET the normal way.
#
# Setting APP_KEY directly still wins, so an operator can bring their own.
if [ -n "${APP_KEY:-}" ]; then
  echo "🔑 Using the operator-supplied APP_KEY"
elif [ -n "${LYCHEE_APP_SECRET:-}" ]; then
  APP_KEY="base64:$(php -r 'echo base64_encode(hash("sha256", (string) getenv("LYCHEE_APP_SECRET"), true));')"
  export APP_KEY
  echo "🔑 Derived APP_KEY from LYCHEE_APP_SECRET"
else
  echo "❌ ERROR: set either LYCHEE_APP_SECRET (recommended) or APP_KEY."
  exit 1
fi

# ---------------------------------------------------------------------------
# 2. Seed the upload skeleton onto the volume
# ---------------------------------------------------------------------------
# A freshly created Railway volume is empty and root-owned, and mounting it
# over /app/public/uploads hides the directories the image ships there.
mkdir -p "$UPLOADS_DIR"
chown www-data:www-data "$UPLOADS_DIR"
for src in "$SKELETON_DIR"/*; do
  [ -e "$src" ] || continue
  name="$(basename "$src")"
  if [ ! -e "$UPLOADS_DIR/$name" ]; then
    cp -a "$src" "$UPLOADS_DIR/$name"
    chown -R www-data:www-data "$UPLOADS_DIR/$name"
    echo "📁 Seeded uploads/$name"
  fi
done

# ---------------------------------------------------------------------------
# 3. Migrate and create the first admin before anything listens
# ---------------------------------------------------------------------------
# Upstream migrates inside its own entrypoint and never calls its
# create-admin-user.sh, which would leave Lychee serving its "no admin yet"
# state on a public URL for as long as it takes someone to notice. Doing both
# here closes that window: the server only starts once an admin exists.
if [ "${LYCHEE_MODE:-web}" = "web" ]; then
  rm -rf /app/bootstrap/cache/*.php

  # Railway has no service ordering, so the database may still be booting.
  migrated=no
  for attempt in $(seq 1 60); do
    if run_as_www php artisan migrate --force --no-interaction; then
      migrated=yes
      break
    fi
    echo "⏳ Database not ready (attempt ${attempt}/60) — retrying in 5s"
    sleep 5
  done
  if [ "$migrated" != "yes" ]; then
    echo "❌ ERROR: migrations did not complete after 5 minutes."
    exit 1
  fi

  if [ -n "${ADMIN_USER:-}" ] && [ -n "${ADMIN_PASSWORD:-}" ]; then
    # lychee:create_user makes the very first user an admin by itself; the flag
    # keeps that true if the operator adds users before redeploying. It fails on
    # an existing username, which is what makes re-running it safe.
    admin_out="$(run_as_www php artisan lychee:create_user "$ADMIN_USER" "$ADMIN_PASSWORD" --may-administrate 2>&1)" || true
    if printf '%s' "$admin_out" | grep -q 'Successfully created'; then
      echo "👤 Created admin user '${ADMIN_USER}'"
    else
      echo "👤 Admin user '${ADMIN_USER}' not created this boot — it already exists, or:"
      # Redact the password before echoing, in case it reached an error message.
      ADMIN_OUT="$admin_out" php -r 'echo str_replace(getenv("ADMIN_PASSWORD"), "***", (string) getenv("ADMIN_OUT")), PHP_EOL;'
    fi
  else
    echo "⚠️  ADMIN_USER / ADMIN_PASSWORD not set — Lychee will ask for an admin on first visit."
  fi
fi

# ---------------------------------------------------------------------------
# 4. Stream Lychee's error logs into Railway
# ---------------------------------------------------------------------------
# Lychee's config/logging.php has no stdout channel -- every channel writes a
# file under storage/logs, so application errors are invisible in `railway
# logs`. Tail the two fixed-name channels rather than rewriting the config;
# tail -F waits for files that do not exist yet and survives rotation.
mkdir -p /app/storage/logs
chown www-data:www-data /app/storage/logs
( tail -F -n 0 /app/storage/logs/errors.log /app/storage/logs/warning.log 2>/dev/null | sed -u 's/^/[lychee-log] /' ) &

# ---------------------------------------------------------------------------
# 5. Queue worker
# ---------------------------------------------------------------------------
# Upstream runs this as a second container sharing the uploads volume. Railway
# volumes are 1:1 and Lychee's image disk is hardcoded to the local driver, so
# that split cannot be reproduced here -- object storage does not dissolve the
# sharing the way it usually would. Running the worker beside the web server
# keeps the asynchronous queue, which is the point of the worker tier.
if [ "${LYCHEE_MODE:-web}" = "web" ] &&
   [ "${LYCHEE_INLINE_WORKER:-true}" = "true" ] &&
   [ "${QUEUE_CONNECTION:-database}" != "sync" ]; then
  echo "⚙️  Starting the inline queue worker"
  (
    while true; do
      run_as_www php artisan queue:work \
        --queue="${QUEUE_NAMES:-default}" \
        --tries=3 \
        --timeout=3600 \
        --sleep=3 \
        --max-time="${WORKER_MAX_TIME:-3600}" || true
      sleep 5
    done
  ) &
fi

# ---------------------------------------------------------------------------
# 6. Hand over to Lychee
# ---------------------------------------------------------------------------
# Upstream's CMD hardcodes port 8000; Railway wants the port it assigned.
if [ "$#" -gt 0 ]; then
  exec /usr/local/bin/entrypoint.sh "$@"
fi

exec /usr/local/bin/entrypoint.sh \
  php artisan octane:start --server=frankenphp --host=0.0.0.0 --port="${PORT:-8000}"
