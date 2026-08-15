#!/usr/bin/env bash
# Idempotent schema tweaks applied on primary MariaDB after mysqld is ready.
# Init scripts under /docker-entrypoint-initdb.d only run on empty datadir.
# shellcheck shell=bash

widen_pdns_domains_master_column() {
  local root_password="${1:-${MARIADB_ROOT_PASSWORD:-}}"
  if [ -z "${root_password}" ]; then
    echo "schema-migrate: MARIADB_ROOT_PASSWORD required" >&2
    return 1
  fi
  # Official gmysql schema uses VARCHAR(128); long secondary master lists overflow
  # (PowerDNS/#13490). Use TEXT — VARCHAR(1024) can fail with ERROR 1118 because
  # domains.options is already VARCHAR(64000) (InnoDB max row ~65535).
  mariadb -uroot -p"${root_password}" -e \
    "ALTER TABLE pdns.domains MODIFY master TEXT DEFAULT NULL;"
}

# True when domains.master is already TEXT/BLOB (or long enough).
pdns_domains_master_is_wide() {
  local root_password="${1:-${MARIADB_ROOT_PASSWORD:-}}"
  local dtype len
  dtype="$(mariadb -uroot -p"${root_password}" -Nse \
    "SELECT DATA_TYPE FROM information_schema.COLUMNS
     WHERE TABLE_SCHEMA='pdns' AND TABLE_NAME='domains' AND COLUMN_NAME='master';" \
    2>/dev/null || true)"
  case "${dtype}" in
    text|tinytext|mediumtext|longtext|blob|tinyblob|mediumblob|longblob)
      return 0
      ;;
  esac
  len="$(mariadb -uroot -p"${root_password}" -Nse \
    "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.COLUMNS
     WHERE TABLE_SCHEMA='pdns' AND TABLE_NAME='domains' AND COLUMN_NAME='master';" \
    2>/dev/null || true)"
  [ -n "${len}" ] && [ "${len}" -ge 1024 ]
}
