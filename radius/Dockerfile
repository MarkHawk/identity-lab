# Build the server from a pinned upstream revision containing BOTH TOTP fixes:
# 3e3f26119a14a2f9bb7c5c6dfbcd1a19c86164f5 (copy dedup key/password)
# fbebb1acb89b01ef91d198afc1384b91d3f1bf40 (free malloc/strdup allocations correctly).
# The latter follows release 3.2.11; do not use the unpatched release.
# Debian package build follows upstream scripts/docker/dists/debian12/Dockerfile.
FROM debian:bookworm AS build
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates devscripts equivs git quilt gcc build-essential
WORKDIR /usr/local/src/repositories/freeradius-server
RUN git init && git remote add origin https://github.com/FreeRADIUS/freeradius-server.git \
 && git fetch --depth=1 origin fbebb1acb89b01ef91d198afc1384b91d3f1bf40 \
 && git checkout --detach FETCH_HEAD \
 && test "$(git rev-parse HEAD)" = fbebb1acb89b01ef91d198afc1384b91d3f1bf40
RUN sed -i 's/libssl3\([,"]\)/libssl3 | libssl3t64\1/' debian/rules \
 && if [ -e debian/control.in ]; then \
      touch -t 202001010000 debian/control; debian/rules debian/control; \
    fi \
 && mk-build-deps -i -r -t 'apt-get -yV' debian/control \
 && debian/rules debian/control \
 && dpkg-buildpackage --jobs=auto -b -uc -us

FROM debian:bookworm
ARG DEBIAN_FRONTEND=noninteractive
LABEL org.opencontainers.image.revision="fbebb1acb89b01ef91d198afc1384b91d3f1bf40"
COPY --from=build /usr/local/src/repositories/*.deb /tmp/
RUN groupadd -g 101 -r freerad \
 && useradd -u 101 -g freerad -r -M -d /etc/freeradius -s /usr/sbin/nologin freerad \
 && apt-get update \
 && apt-get install -y tzdata /tmp/*.deb \
 && rm -rf /var/lib/apt/lists/* /tmp/*.deb \
 && ln -fs /usr/share/zoneinfo/Etc/UTC /etc/localtime \
 && ln -s /etc/freeradius /etc/raddb
COPY --from=build --chmod=0755 /usr/local/src/repositories/freeradius-server/scripts/docker/etc/docker-entrypoint.sh.deb /docker-entrypoint.sh
ENTRYPOINT ["/docker-entrypoint.sh"]
RUN find /etc/freeradius -mindepth 1 -maxdepth 1 ! -name dictionary -exec rm -rf {} + \
 && mkdir -p /etc/freeradius/mods /etc/freeradius/sites
COPY --chmod=0644 radiusd.conf clients.conf /etc/freeradius/
COPY --chmod=0644 mods/always mods/expr mods/ldap mods/totp mods/cache mods/linelog /etc/freeradius/mods/
COPY --chmod=0644 sites/default /etc/freeradius/sites/
# The image's entrypoint runs "freeradius -f" plus these arguments:
# log to stdout so `docker compose logs radius` shows every request.
CMD ["-l", "stdout"]
