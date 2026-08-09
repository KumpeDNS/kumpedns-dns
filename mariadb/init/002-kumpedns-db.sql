-- KumpeDNS application database (control plane metadata).
-- Users/passwords are created in 003-app-users.sh from environment variables.
-- Tables are owned by backend Alembic migrations (run on backend startup).

CREATE DATABASE IF NOT EXISTS kumpedns CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
