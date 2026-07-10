-- KumpeDNS application database (control plane metadata).
-- Tables are owned by backend Alembic migrations (run on backend startup).

CREATE DATABASE IF NOT EXISTS kumpedns CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'kumpedns'@'%' IDENTIFIED BY 'kumpedns_dev_password';
GRANT ALL PRIVILEGES ON kumpedns.* TO 'kumpedns'@'%';
FLUSH PRIVILEGES;
