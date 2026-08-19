# Lychee on Railway

A wrapper image for deploying [Lychee](https://github.com/LycheeOrg/Lychee) —
self-hosted photo management — on [Railway](https://railway.com).

It is `ghcr.io/lycheeorg/lychee:latest` plus one entrypoint. Lychee's own
entrypoint still does all of the work; this one only adds the boot-time steps
Railway needs and that a one-click deploy cannot ask a person to do by hand.

## What the entrypoint adds

1. **Derives `APP_KEY`.** Laravel requires a key whose base64 payload decodes to
   exactly 32 bytes. Railway's `${{secret(N)}}` generator emits alphanumerics,
   which is valid base64 of the wrong length, so it can never satisfy that
   check. The key is derived as `base64(sha256(LYCHEE_APP_SECRET))` instead —
   deterministic, so it is stable across boots and replicas. Setting `APP_KEY`
   directly overrides this.
2. **Seeds the upload directories.** Railway's volume mounts over
   `/app/public/uploads` and hides the size-variant directories baked into the
   image, so a pristine copy is restored onto an empty volume on first boot.
3. **Migrates and creates the first admin before the server listens**, from
   `ADMIN_USER` / `ADMIN_PASSWORD`. Upstream ships `create-admin-user.sh` but
   never calls it, which would otherwise leave a public URL sitting in its
   "no admin yet" state.
4. **Streams the error logs to stdout.** Lychee's `config/logging.php` writes
   every channel to a file, so application errors are invisible to
   `railway logs`; `errors.log` and `warning.log` are tailed instead.
5. **Runs the queue worker in-container.** Upstream runs it as a second
   container sharing the uploads volume. Railway volumes are strictly 1:1 and
   Lychee's image disk is hardcoded to the local driver, so that split cannot be
   expressed here. Set `LYCHEE_INLINE_WORKER=false` to turn it off.
6. **Binds the port Railway assigned** rather than upstream's hardcoded 8000.

## Variables

| Variable | Purpose |
|---|---|
| `LYCHEE_APP_SECRET` | Source of `APP_KEY`. Generated; never change it after first boot or every encrypted value becomes unreadable. |
| `ADMIN_USER` / `ADMIN_PASSWORD` | The first admin account, created at boot. |
| `LYCHEE_INLINE_WORKER` | `true` (default) runs the queue worker beside the web server. |
| `APP_KEY` | Optional. Overrides the derived key. |

Everything else is Lychee's own configuration — see
[the upstream documentation](https://lycheeorg.dev/docs).

## License

The wrapper is MIT, matching Lychee itself.
