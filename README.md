# kumpedns-dns

MariaDB-backed PowerDNS authoritative server, recursor, and dnsdist edge router for the [KumpeDNS](https://github.com/kumpedns) platform.

## Stack

| Service | Image | Role |
|---------|-------|------|
| `mariadb` | `mariadb:11` | `pdns` (gmysql) + `kumpedns` app databases |
| `pdns-auth` | `powerdns/pdns-auth-50:5.0.4` | Authoritative DNS (port 5300; PowerDNS 5.0 for Views) |
| `pdns-recursor` | `powerdns/pdns-recursor-49:4.9.9` | Recursive resolver (port 5301; amd64-only upstream image) |
| `dnsdist` | `powerdns/dnsdist-19:1.9.16` | Edge router on port 53 (5353 in dev `.env`) |

Features:

- **gmysql** backend with official PowerDNS schema
- **Catalog zones** (RFC 9432) for multi-node zone provisioning
- **DNSSEC** signing (`dnssec=default`)
- **DNAME** processing (`dname-processing=yes`) so subtree aliases synthesize CNAMEs
- **Views** enabled (`views=yes`) for split-horizon (requires PowerDNS 5.0 auth image)
- **Primary/secondary** node roles via environment variables
- **MariaDB replication** for Tier-1 → Tier-2 data sync
- **Static Docker network** (`172.28.53.0/24`) for reliable dnsdist → backend routing

## Quick start

```bash
cd dns
cp .env.example .env
docker compose --env-file .env up -d
```

Query the stack (default dev port **5353**):

```bash
dig @127.0.0.1 -p 5353 www.example.test A +norecurse
```

Run integration tests:

```bash
chmod +x tests/*.sh scripts/*.sh pdns/auth/entrypoint.sh
docker compose --env-file .env up -d --wait
PDNS_API_URL=http://127.0.0.1:8081 ./tests/setup-test-zones.sh
DNS_PORT=5353 ./tests/dig-integration.sh
```

## Configuration

Key environment variables (see `.env.example`):

| Variable | Description |
|----------|-------------|
| `KUMPEDNS_NODE_ROLE` | `primary` or `secondary` |
| `KUMPEDNS_PRIMARY_IP` | Primary pdns-auth address (secondary nodes) |
| `KUMPEDNS_CATALOG_ZONE` | Catalog zone name (default UUID under `.kumpedns.`) |
| `MARIADB_REPLICATION_MODE` | `master` (primary) or `slave` (secondary) |
| `MARIADB_MASTER_HOST` | Primary MariaDB host (secondary nodes) |
| `PDNS_API_KEY` | PowerDNS REST API key |
| `DNSDIST_PORT` | Published DNS port (5353 avoids privileged port 53 locally) |

### PowerDNS Authoritative

Configuration: [`pdns/auth/pdns.conf`](pdns/auth/pdns.conf)

- gmysql connection to MariaDB
- API on port 8081
- Catalog zone auto-assignment via `default-catalog-zone`
- AXFR/NOTIFY restricted to RFC1918 networks
- `dname-processing=yes` so DNAME records synthesize CNAMEs for names below the owner

### Recursor

Configuration: [`pdns/recursor/recursor.conf`](pdns/recursor/recursor.conf)

- `forward-zones` / dnsdist suffix rules for **all hosted zones** are generated under [`routing/`](routing/) when zones are created/updated in the UI
- **Secondaries** set `KUMPEDNS_SYNC_HOSTED_ZONES=1` so the recursor rebuilds the forward list from local pdns-auth (no control plane)
- Recursor forwards those suffixes to `pdns-auth`, then chases CNAME and DNAME answers to public targets via `8.8.8.8` / `1.1.1.1`
- `allow-from` restricts direct recursor access to trusted networks (dnsdist source is on the docker RFC1918 net)

### dnsdist

Configuration: [`dnsdist/dnsdist.conf`](dnsdist/dnsdist.conf)

- RD=0 → authoritative pool
- RD=1 + hosted zone suffix → **recursor** (auth via forward-zones; required so CNAME and DNAME chains complete)
- RD=1 otherwise → recursor (public internet)

## Clustering

### Switch node role

```bash
./scripts/set-node-role.sh primary
./scripts/set-node-role.sh secondary 203.0.113.1
docker compose --env-file .env up -d
```

On secondary nodes, also copy or merge [`docker-compose.secondary.example.yml`](docker-compose.secondary.example.yml) and set:

- `MARIADB_MASTER_HOST` — Tier-1 MariaDB IP
- `KUMPEDNS_PRIMARY_IP` — Tier-1 pdns-auth IP (for catalog consumer AXFR)

### Catalog zones

- **Primary** bootstraps a **producer** catalog zone on startup (`scripts/bootstrap-catalog.sh`)
- **Secondary** bootstraps a **consumer** catalog zone pointing at the primary
- New primary zones assigned to the catalog replicate to all consumers via AXFR

Check catalog status:

```bash
docker compose exec pdns-auth pdnsutil list-all-zones
docker compose exec pdns-auth pdnsutil catalog list-members bd909a5d-1234-5678-90ab-000000000001.kumpedns.
```

### MariaDB replication

Primary enables binary logging (`mariadb/conf.d/50-server.cnf`). Secondary nodes use `MARIADB_REPLICATION_MODE=slave` and `51-replication-slave.cnf` (server-id ≥ 2, read-only).

First-boot clone: `mariadb-dump --single-transaction --gtid` from the primary; **`gtid_slave_pos` is taken from the dump snapshot**, not from primary `gtid_current_pos` after the dump (post-dump GTID skips events that were never in the snapshot → later `DELETE` fails with 1032). Subsequent container restarts only `START SLAVE` and never rewind that GTID.

Verify replication:

```bash
docker compose -f docker-compose.secondary.yml exec mariadb \
  mariadb -uroot -p"${MARIADB_ROOT_PASSWORD}" -e "SHOW SLAVE STATUS\G"
```

If SQL thread dies with `HA_ERR_KEY_NOT_FOUND` / 1032 on `pdns.records`, re-clone the secondary data volume (see workspace root README “Replication broken”).

### Auto recovery (secondary MariaDB)

Inside `kumpedns-mariadb` when `MARIADB_REPLICATION_MODE=slave`:

| Env | Default | Meaning |
|-----|---------|---------|
| `MARIADB_REPLICA_AUTO_RECOVER` | `1` | Background monitor polls `SHOW SLAVE STATUS` |
| `MARIADB_REPLICA_AUTO_RECLONE` | `1` | After skip budget / fail streak / fatal 1236: flag datadir, shutdown, restart, **full re-clone from primary** (set `0` to disable) |
| `MARIADB_REPLICA_MONITOR_INTERVAL` | `15` | Seconds between checks (first check is immediate after start delay) |
| `MARIADB_REPLICA_MONITOR_START_DELAY` | `5` | Seconds after entrypoint schedules monitor before it starts |
| `MARIADB_REPLICA_MAX_EVENT_SKIPS` | `5` | Max GTID advances for skippable errors (1032, 1062) |
| `MARIADB_REPLICA_SKIP_ERRNOS` | `1032,1062` | Row-not-found / duplicate — skip one SQL event |
| `MARIADB_REPLICA_RECLONE_AFTER_FAILS` | `3` | Consecutive failed recoveries before reclone |

**When recovery runs:** ~5s after container start (mysqld must be up), first `SHOW SLAVE STATUS`, then every 15s. Skips use the GTID from `Last_SQL_Error` (e.g. `1-1-329`), never `Gtid_IO_Pos` (that produced the invalid `1-1-354` jump). Error **1236** reclones immediately.

Flow: **START SLAVE** → for 1032/1062 **advance `gtid_slave_pos` past failed GTID** → if still broken, **wipe MariaDB datadir + re-dump primary** (no admin step). Logs are prefixed `replica-health-monitor:`.

Secondary DNS answers may be empty briefly during reclone. Disable with:

```bash
# .env on secondary
MARIADB_REPLICA_AUTO_RECLONE=0
```

Catalog sync integration test (primary only, or set `SECONDARY_PDNS_API_URL` for full Tier-2 test):

```bash
./tests/catalog-sync-integration.sh
```

## Databases

| Database | Init script | Purpose |
|----------|-------------|---------|
| `pdns` | `mariadb/init/001-pdns-schema.sql` | PowerDNS gmysql schema |
| `kumpedns` | `mariadb/init/002-kumpedns-db.sql` | Backend app tables (RBAC, audit, views, ACME, DynDNS) |

## Layout

```
dns/
├── docker-compose.yml
├── docker-compose.secondary.example.yml
├── mariadb/init/          # SQL bootstrap
├── mariadb/conf.d/        # Replication tuning
├── pdns/auth/             # Authoritative config + entrypoint
├── pdns/recursor/
├── dnsdist/
├── scripts/               # Role switching, catalog bootstrap
└── tests/                 # dig integration tests
```

## CI

GitHub Actions workflow [`.github/workflows/ci.yml`](.github/workflows/ci.yml) starts the stack on `ubuntu-latest` (amd64), provisions test zones, and runs `tests/dig-integration.sh` including recursive resolution.

> **Note:** `pdns-recursor-49` is amd64-only. On arm64 dev hosts the recursor container may not start under emulation; authoritative and private-zone tests still pass via dnsdist → pdns-auth.

## License

Part of the KumpeDNS platform.
