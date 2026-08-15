# Runtime routing drop-ins written by the KumpeDNS API (and CI setup).
#
# - private-suffixes.lua           → dnsdist (dofile; container recycles on change)
# - view-overrides.lua             → dnsdist split-horizon SpoofAction (CIDR)
# - private-forward-zones.yml      → pdns-recursor (YAML forward_zones_file; hot reload)
# - zone-serials.json              → recursor serial watch state (or /tmp if volume is RO)
#
# Writing these files is done by the API after zone create/update/delete and when
# split-horizon rules change. Secondaries use edge-routing-sync (MariaDB replica)
# for view-overrides and recursor serial-watch for cache wipe on SOA change.
# Apply is automatic:
#   * recursor: rec_control reload-zones (file watcher + POST /reload)
#   * recursor: rec_control wipe-cache <zone>$ when zone serials change (serial poll)
#     (trailing $ clears the whole name tree; apex-only wipe left www/host TTLs stale)
#   * dnsdist: process recycle when routing lua checksums change
#
# Note: PowerDNS Auth Views need LMDB; gmysql uses dnsdist SpoofAction instead.
# Live dig matches the querier's source IP — Answer Preview simulates an IP.
#
# Debug split-horizon:
#   docker compose exec dnsdist cat /var/lib/kumpedns/routing/view-overrides.lua
#   # Expect: addAction(AndRule{makeRule("CIDR"), QNameRule("host.zone."), ...}, SpoofAction(...))
#   dig @<node-ip> host.zone A +short   # run from an IP *inside* the rule CIDR
#
# Secondary (no backend): edge-routing-sync polls replicated view_rules.
#   docker compose -f docker-compose.secondary.yml logs edge-routing-sync --tail=50
#   docker compose -f docker-compose.secondary.yml exec edge-routing-sync \
#     cat /var/lib/kumpedns/routing/view-overrides.lua
# If the file still says "(no split-horizon overrides)" while primary has rules:
#   1) confirm MariaDB replica has rows: SELECT COUNT(*) FROM kumpedns.view_rules;
#   2) pull latest kumpedns-mariadb + kumpedns-dnsdist images and recreate
#      edge-routing-sync + dnsdist