# KumpeDNS Operations Runbook

Operational procedures for primary/secondary DNS clustering, backups, and troubleshooting.

## Architecture overview

| Tier | Components | Role |
|------|------------|------|
| Tier-1 (primary) | MariaDB master, pdns-auth producer, catalog zone | Source of truth for zones and app data |
| Tier-2 (secondary) | MariaDB replica, pdns-auth consumer | Hot standby; receives zones via catalog + AXFR |

The backend control plane runs Alembic migrations against the `kumpedns` database on startup. DNS init SQL only creates the empty `kumpedns` database and user.

## Node roles

### Primary (default)

```bash
cd dns
./scripts/set-node-role.sh primary
docker compose --env-file .env up -d
```

Verify catalog producer:

```bash
curl -s -H "X-API-Key: ${PDNS_API_KEY}" \
  http://127.0.0.1:8081/api/v1/servers/localhost/zones/bd909a5d-1234-5678-90ab-000000000001.kumpedns. \
  | jq '.type'
# Expected: "Producer"
```

### Secondary

On the Tier-2 host, set the primary IP (MariaDB + pdns-auth):

```bash
cd dns
./scripts/set-node-role.sh secondary <PRIMARY_IP>
# Or copy docker-compose.secondary.example.yml to docker-compose.override.yml
docker compose --env-file .env up -d
```

Verify catalog consumer and replication:

```bash
curl -s -H "X-API-Key: ${PDNS_API_KEY}" \
  http://127.0.0.1:8081/api/v1/servers/localhost/zones/bd909a5d-1234-5678-90ab-000000000001.kumpedns. \
  | jq '.type'
# Expected: "Consumer"
```

Run catalog sync integration test:

```bash
PRIMARY_PDNS_API_URL=http://<PRIMARY>:8081 \
SECONDARY_PDNS_API_URL=http://<SECONDARY>:8081 \
./tests/catalog-sync-integration.sh
```

## Promoting secondary to primary

Use when the Tier-1 node is lost and Tier-2 must become authoritative.

1. **Stop writes on the old primary** (if still reachable) to avoid split-brain.
2. **Promote MariaDB replica** on the secondary node:
   ```bash
   docker compose exec mariadb mariadb -uroot -p"${MARIADB_ROOT_PASSWORD}" \
     -e "STOP SLAVE; RESET SLAVE ALL;"
   ```
3. **Switch PowerDNS to primary role**:
   ```bash
   ./scripts/set-node-role.sh primary
   docker compose --env-file .env up -d pdns-auth
   ```
4. **Re-bootstrap catalog zone** as producer (automatic via `bootstrap-catalog.sh` on startup).
5. **Point backend** (`KUMPEDNS_NODE_ROLE=primary`) and update any secondary nodes to replicate from the new primary.
6. **Verify** with `./tests/dig-integration.sh` and `./tests/catalog-sync-integration.sh`.

## Backup procedures

### MariaDB (pdns + kumpedns databases)

```bash
# Full logical backup
docker compose exec mariadb mariadb-dump -uroot -p"${MARIADB_ROOT_PASSWORD}" \
  --single-transaction --routines --triggers \
  pdns kumpedns > kumpedns-backup-$(date +%Y%m%d).sql
```

Restore:

```bash
docker compose exec -T mariadb mariadb -uroot -p"${MARIADB_ROOT_PASSWORD}" < kumpedns-backup-YYYYMMDD.sql
```

### PowerDNS zone export (optional)

Export all zones via API for offline archive:

```bash
curl -s -H "X-API-Key: ${PDNS_API_KEY}" \
  http://127.0.0.1:8081/api/v1/servers/localhost/zones | jq .
```

## Troubleshooting

### DNS not responding

```bash
docker compose ps
docker compose logs dnsdist pdns-auth pdns-recursor mariadb
dig @127.0.0.1 -p ${DNSDIST_PORT:-5353} example.test SOA +norecurse
```

Check dnsdist backend health:

```bash
curl -s -H "X-API-Key: ${DNSDIST_API_KEY}" http://127.0.0.1:8083/api/v1/servers/localhost
```

### PowerDNS API errors

```bash
docker compose exec pdns-auth pdns_control ping
curl -s -H "X-API-Key: ${PDNS_API_KEY}" http://127.0.0.1:8081/api/v1/servers/localhost/statistics
```

Common causes: MariaDB not healthy, wrong `GMYSQL_PASSWORD`, schema not initialized.

### Backend cannot connect to database

Backend runs `alembic upgrade head` on startup. Check logs:

```bash
docker compose logs backend
docker compose exec mariadb mariadb -ukumpedns -p"${KUMPEDNS_DB_PASSWORD}" kumpedns -e "SHOW TABLES;"
```

Ensure `KUMPEDNS_DB_PASSWORD` matches the user created in `mariadb/init/002-kumpedns-db.sql`.

### Catalog zones not syncing to secondary

1. Confirm secondary catalog zone kind is `Consumer`.
2. Verify network connectivity from secondary pdns-auth to primary on port 53 (AXFR).
3. Force retrieve:
   ```bash
   docker compose exec pdns-auth pdns_control retrieve bd909a5d-1234-5678-90ab-000000000001.kumpedns.
   ```
4. Run `./tests/catalog-sync-integration.sh` with both API URLs set.

### MariaDB replication lag

```bash
docker compose exec mariadb mariadb -uroot -p"${MARIADB_ROOT_PASSWORD}" \
  -e "SHOW SLAVE STATUS\G" | grep -E 'Seconds_Behind|Last_Error'
```

If replication is broken, re-run `./scripts/configure-replication.sh` on the secondary after confirming primary binlog access.

### ACME challenges not cleaned up

The backend runs hourly ACME challenge cleanup in the background. Manual cleanup:

```bash
curl -X POST -H "Authorization: Bearer <admin-jwt>" \
  http://127.0.0.1:8000/api/v1/acme/cleanup
```

## Health checks

| Service | Check |
|---------|-------|
| dnsdist | `dig @host -p port example.test A` |
| pdns-auth | `pdns_control ping` |
| pdns-recursor | `rec_control get-all` |
| backend | `curl http://host:8000/api/v1/health` |
| mariadb | `healthcheck.sh --connect --innodb_initialized` |

## Integration test suite

```bash
cd dns
docker compose --env-file .env up -d --wait
PDNS_API_URL=http://127.0.0.1:8081 ./tests/setup-test-zones.sh
DNS_PORT=5353 ./tests/dig-integration.sh
./tests/catalog-sync-integration.sh
```

```bash
cd backend
docker compose -f docker-compose.test.yml up -d --wait
docker build -t kumpedns-backend-test .
docker run --rm --network backend_default \
  -e JWT_SECRET=test-secret -e JWT_ALGORITHM=HS256 \
  kumpedns-backend-test sh -c "pip install -q '.[dev]' && pytest"
```
