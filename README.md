# kumpedns-dns

MariaDB-backed PowerDNS authoritative server, recursor, and dnsdist edge router for the [KumpeDNS](https://github.com/kumpedns) platform.

## Stack

| Service | Image | Role |
|---------|-------|------|
| `mariadb` | `mariadb:11` | `pdns` (gmysql) + `kumpedns` app databases |
| `pdns-auth` | `powerdns/pdns-auth-50:5.0.3` | Authoritative DNS (port 5300; PowerDNS 5.0 for Views) |
| `pdns-recursor` | `powerdns/pdns-recursor-49:4.9.4` | Recursive resolver (port 5301; amd64-only upstream image) |
| `dnsdist` | `powerdns/dnsdist-19:1.9.9` | Edge router on port 53 (5353 in dev `.env`) |

Features:

- **gmysql** backend with official PowerDNS schema
- **Catalog zones** (RFC 9432) for multi-node zone provisioning
- **DNSSEC** signing (`dnssec=default`)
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

### Recursor

Configuration: [`pdns/recursor/recursor.conf`](pdns/recursor/recursor.conf)

- `forward-zones` / dnsdist suffix rules for **private zones** are generated under [`routing/`](routing/) when an admin marks a zone private in the UI (CI writes the same files for `private.test`)
- Recursive forwarding to `8.8.8.8` and `1.1.1.1` for public names
- `allow-from` restricts recursion to trusted networks

### dnsdist

Configuration: [`dnsdist/dnsdist.conf`](dnsdist/dnsdist.conf)

- RD=0 → authoritative pool
- RD=1 + local zone suffix → authoritative (split-horizon / private)
- RD=1 otherwise → recursor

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

Primary enables binary logging (`mariadb/conf.d/50-server.cnf`). Secondary nodes use `MARIADB_REPLICATION_MODE=slave` and `51-replication-slave.cnf` (server-id=2, read-only).

Verify replication:

```bash
./scripts/configure-replication.sh .env
docker compose exec mariadb mariadb -uroot -p"${MARIADB_ROOT_PASSWORD}" -e "SHOW SLAVE STATUS\G"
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
