# Pinned official coturn Alpine image (>= 4.18.0 required; 4.19.2-r0 verified)
FROM coturn/coturn:4.19.2-r0-alpine@sha256:974824bdefa8759b7aa4508daf5066fdd9f5411e925055b6132fb2904aecca01

# Base image runs as non-root uid=65534(nobody) gid=65533(nogroup).
# Never switch to root. Copy runtime config template, entrypoint, and healthcheck with explicit ownership/mode.
COPY --chown=65534:65533 --chmod=0644 turnserver.conf.template /etc/coturn/turnserver.conf.template
COPY --chown=65534:65533 --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chown=65534:65533 --chmod=0755 scripts/healthcheck.sh /usr/local/bin/healthcheck.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
