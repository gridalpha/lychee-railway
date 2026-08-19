# Lychee on Railway
#
# A thin wrapper over the official image. Everything Lychee itself does is left
# to upstream's own entrypoint; this image only adds the boot-time steps Railway
# needs and that a published template cannot ask a deployer to perform by hand.
#
# `latest` is upstream's last published release (`edge` is master). Tracking it
# keeps every deployer of this template current.
FROM ghcr.io/lycheeorg/lychee:latest

# Railway mounts its volume at /app/public/uploads, which hides the size-variant
# directories baked into the image there. Keep a pristine copy so the entrypoint
# can seed them back onto an empty volume.
RUN cp -a /app/public/uploads /opt/lychee-uploads-skeleton

COPY railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh
RUN chmod +x /usr/local/bin/railway-entrypoint.sh

# No USER directive on purpose: the upstream image starts as root and drops to
# www-data itself via gosu, which is what lets the entrypoint chown Railway's
# root-owned volume without RAILWAY_RUN_UID=0.
ENTRYPOINT ["/usr/local/bin/railway-entrypoint.sh"]
CMD []
