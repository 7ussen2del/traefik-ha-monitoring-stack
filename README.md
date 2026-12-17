# Traefik HA & Monitoring Stack

A containerized, high-availability To-Do web application and infrastructure stack orchestrated with Docker Compose. It combines a Node.js/Express REST API and Nginx frontend with Traefik v3 reverse proxying, Redis caching, MySQL 8.0 primary/replica replication with automated one-way failover, scheduled database backups, and a Prometheus + cAdvisor + Grafana monitoring stack.

## Architecture

```
Internet (80 / 443)
        │
        ▼
┌──────────────────────────────────────────────────────────────┐
│                        Traefik v3.6                          │
│  HTTP→HTTPS · Let's Encrypt ACME · Rate Limit · ForwardAuth  │
│  Dashboard (BasicAuth) · Prometheus Metrics (:8082)          │
│  TCP Weighted Router (:3306 → MySQL Primary / Replica)       │
└───┬──────────────┬────────────────────────┬──────────────┬───┘
    │              │                        │              │
    │ frontend_net │ backend_net (internal) │ db_net       │ monitoring_net
    ▼              ▼                        │ (internal)   ▼
┌──────────┐  ┌─────────────────┐           │        ┌────────────┐
│ Frontend │  │ Backend API x2  │───────────┼───────▶│ Prometheus │◀── cAdvisor
│ (Nginx)  │  │ (Node 22/Express)│          │        └─────┬──────┘
└──────────┘  └─────────────────┘           │              │
                      │                     ▼              ▼
                      ├──────────────▶ ┌─────────┐   ┌──────────┐
                      │                │  Redis  │   │ Grafana  │
                      │                │  (AOF)  │   └──────────┘
                      ▼                └─────────┘
        ┌──────────────────────────┐
        │ MySQL 8.0 (GTID Row Repl)│
        │  db-primary ──▶ db-replica│◀── db-backup (cron mysqldump)
        └──────────────▲───────────┘
                       │
                 db-watchdog
       (promotes replica & rewrites
           traefik/dynamic.yml)
```

### Services Overview

| Service | Image / Build | Purpose |
| --- | --- | --- |
| `traefik` | `traefik:v3.6` | Reverse proxy, TLS termination (Let's Encrypt HTTP-01), rate limiting, API key ForwardAuth, TCP routing for MySQL (`:3306`), JSON access logs, and Prometheus metrics (`:8082`). |
| `frontend` | `./frontend` (`nginx:alpine`) | Serves the static To-Do web UI (`index.html`, `app.js`, `style.css`). |
| `backend` | `./backend` (`node:22-alpine`) | Express REST API (2 replicas) with MySQL connection pooling, Redis read-through caching, and internal API key verification. |
| `redis` | `redis:latest` | Password-protected cache (`--appendonly yes`) caching `GET /api/tasks` for 60s. |
| `db-primary` | `./db` (`mysql:8.0`) | Primary MySQL 8.0 server (`--server-id=1`) with GTID & row-based binlogs; initialized with `database/init.sql`. |
| `db-replica` | `./db` (`mysql:8.0`) | Read-only MySQL 8.0 replica (`--server-id=2 --read-only=1`). |
| `db-watchdog` | `mysql:8.0` | Runs `watchdog/failover.sh` to monitor `db-primary` and promote `db-replica` on failure. |
| `db-backup` | `./backup` (`mysql:8.0` + `cronie`) | Runs scheduled `mysqldump` backups against `db-replica` with gzip compression and 7-day retention. |
| `prometheus` | `prom/prometheus:latest` | Scrapes Prometheus, Traefik (`:8082`), and cAdvisor (`:8080`) every 15s (7d retention, 300MB limit). |
| `cadvisor` | `ghcr.io/google/cadvisor:v0.61.1` | Exposes Docker container resource metrics (`--docker_only=true`, 15s housekeeping, 150MB limit). |
| `grafana` | `grafana/grafana:latest` | Dashboards UI with Prometheus pre-provisioned as the default datasource (250MB limit). |

### Network Isolation

- **`frontend_net`** (`bridge`): Connects `traefik` and `frontend`.
- **`backend_net`** (`bridge`, `internal: true`): Isolates `backend` from direct external internet access; reachable via `traefik`.
- **`db_net`** (`bridge`, `internal: true`): Isolates `db-primary`, `db-replica`, `redis`, `db-watchdog`, `db-backup`, `backend`, and `traefik`.
- **`monitoring_net`** (`bridge`): Connects `traefik`, `prometheus`, `cadvisor`, and `grafana`.

## Repository Structure

```text
.
├── docker-compose.yml            # Full stack definition, networks, volumes, and Traefik labels
├── backend/
│   ├── Dockerfile                # Node 22 Alpine image
│   ├── package.json              # Express, mysql2, redis, dotenv
│   ├── server.js                 # REST API, Redis caching, and ForwardAuth endpoint
│   ├── db.js                     # MySQL connection pool
│   ├── redisClient.js            # Redis client setup
│   └── .env.example              # Sample backend environment variables
├── frontend/
│   ├── Dockerfile                # Nginx Alpine serving static assets
│   ├── index.html                # To-Do List UI markup
│   ├── app.js                    # Fetch client (sends X-API-Key header)
│   └── style.css                 # UI styling
├── db/
│   ├── Dockerfile                # Custom MySQL 8.0 image
│   └── my.cnf                    # GTID and ROW binary logging configuration
├── database/
│   └── init.sql                  # Creates todo_app DB, tasks table, and 'repl' user
├── traefik/
│   └── dynamic.yml               # Dynamic TCP weighted routing for MySQL failover
├── watchdog/
│   └── failover.sh               # Health monitor and automated one-way failover script
├── backup/
│   ├── Dockerfile                # MySQL 8.0 + cronie + gzip
│   ├── entrypoint.sh             # Exports MYSQL_* env vars and registers cron schedule
│   └── backup.sh                 # mysqldump from db-replica + 7-day retention cleanup
└── monitoring/
    ├── prometheus.yml            # Scrape jobs for prometheus, traefik, and cadvisor
    └── grafana/provisioning/datasources/
        └── prometheus.yml        # Auto-provisioned Prometheus datasource
```

## Prerequisites

- Docker Engine & Docker Compose v2
- DNS records pointing your domains to the host (for Let's Encrypt HTTP-01 TLS certificates on ports `80` and `443`)

## Configuration

Create the three `.env` files referenced by `docker-compose.yml` (all are ignored by Git via `.gitignore`):

### 1. `db.env`

```env
MYSQL_ROOT_PASSWORD=your_strong_root_password
MYSQL_DATABASE=todo_app
```

### 2. `redis.env`

```env
REDIS_PASSWORD=your_strong_redis_password
```

### 3. `backend/.env`

```env
PORT=3000

# Point DB_HOST to "traefik" to route MySQL traffic through Traefik's failover TCP router
DB_HOST=traefik
DB_PORT=3306
DB_USER=root
DB_PASSWORD=your_strong_root_password
DB_NAME=todo_app

REDIS_HOST=redis
REDIS_PORT=6379
REDIS_PASSWORD=your_strong_redis_password

# Must match API_KEY in frontend/app.js for browser requests through Traefik ForwardAuth
API_KEY=your_api_key
```

### Customization Before Deploying

Update the hardcoded hostnames and default credentials in `docker-compose.yml` and `frontend/app.js` for your environment:

- **Domains**: Replace `hussien.store`, `traefik.hussien.store`, and `grafana.hussien.store` in `docker-compose.yml`.
- **ACME Email**: Update `--certificatesresolvers.letsencrypt.acme.email` in `docker-compose.yml`.
- **Traefik Dashboard Auth**: Replace the bcrypt hash in `traefik.http.middlewares.dashboard-auth.basicauth.users`.
- **Grafana Admin Password**: Change `GF_SECURITY_ADMIN_PASSWORD` (defaults to `ChangeMe123!`).
- **Grafana Docker Network Label**: `grafana` sets `traefik.docker.network=test_monitoring_net`. Make sure this matches `<compose-project-name>_monitoring_net` (or give `monitoring_net` an explicit `name: monitoring_net` in `docker-compose.yml`).
- **Frontend API Key**: Ensure `API_KEY` in `frontend/app.js` matches `API_KEY` in `backend/.env`.
- **Replication Password**: `database/init.sql` creates `'repl'@'%'` with password `repl_password`; change this for production use.

## Getting Started

### 1. Build and Start the Stack

```bash
docker compose up -d --build
```

### 2. Configure MySQL Replication

`db-primary` runs `database/init.sql` on first startup to create the `todo_app` database, the `tasks` table, and the `repl` user. To link `db-replica` to `db-primary` using GTID auto-positioning:

```bash
docker compose exec db-replica mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "
  CHANGE REPLICATION SOURCE TO
    SOURCE_HOST='db-primary',
    SOURCE_USER='repl',
    SOURCE_PASSWORD='repl_password',
    SOURCE_AUTO_POSITION=1,
    GET_SOURCE_PUBLIC_KEY=1;
  START REPLICA;
  SHOW REPLICA STATUS\G
"
```

Verify that both `Replica_IO_Running` and `Replica_SQL_Running` report `Yes`.

### 3. Access Services

| Service | URL | Auth / Middleware |
| --- | --- | --- |
| To-Do Frontend | `https://hussien.store/` | Rate limit: 100 req/s avg, 200 burst |
| To-Do REST API | `https://hussien.store/api/*` | Rate limit: 10 req/s avg, 20 burst + `X-API-Key` ForwardAuth |
| Traefik Dashboard | `https://traefik.hussien.store` | BasicAuth (`admin`) |
| Grafana | `https://grafana.hussien.store` | Grafana login (`admin` / `GF_SECURITY_ADMIN_PASSWORD`) |

## API Reference

All `/api/*` requests routed through Traefik require the `X-API-Key` header, validated via Traefik's `forwardauth` middleware against `http://backend:3000/internal/verify-key`.

| Method | Endpoint | Description | Request Body |
| --- | --- | --- | --- |
| `GET` | `/api/health` | Checks MySQL (`SELECT 1`) and Redis readiness | — |
| `GET` | `/api/tasks` | Lists all tasks ordered by `id ASC` (sets `X-Cache: HIT` or `MISS`) | — |
| `POST` | `/api/tasks` | Creates a new task (max 255 chars) and invalidates cache | `{ "title": "Buy milk" }` |
| `PUT` | `/api/tasks/:id` | Updates a task's `completed` status and invalidates cache | `{ "completed": true }` |
| `DELETE` | `/api/tasks/:id` | Deletes a task (`204 No Content`) and invalidates cache | — |
| `GET` | `/internal/verify-key` | Internal endpoint used by Traefik ForwardAuth | Header: `X-API-Key` |

### Example Requests

```bash
# Health check
curl -H "X-API-Key: $API_KEY" https://hussien.store/api/health

# List tasks (check X-Cache header)
curl -i -H "X-API-Key: $API_KEY" https://hussien.store/api/tasks

# Create a task
curl -X POST https://hussien.store/api/tasks \
  -H "Content-Type: application/json" \
  -H "X-API-Key: $API_KEY" \
  -d '{"title":"Verify failover"}'

# Mark task 1 as completed
curl -X PUT https://hussien.store/api/tasks/1 \
  -H "Content-Type: application/json" \
  -H "X-API-Key: $API_KEY" \
  -d '{"completed":true}'

# Delete task 1
curl -X DELETE -H "X-API-Key: $API_KEY" https://hussien.store/api/tasks/1
```

## Database Schema

Defined in `database/init.sql` inside the `todo_app` database:

| Column | Type | Constraints |
| --- | --- | --- |
| `id` | `INT` | `AUTO_INCREMENT PRIMARY KEY` |
| `title` | `VARCHAR(255)` | `NOT NULL` |
| `completed` | `BOOLEAN` | `NOT NULL DEFAULT FALSE` |

## High Availability & Failover

- Traefik exposes an internal TCP entrypoint (`mysql` on `:3306`) configured by `traefik/dynamic.yml` with `--providers.file.watch=true`.
- By default, `mysql-primary` (`db-primary:3306`) has weight `1` and `mysql-replica` (`db-replica:3306`) has weight `0`.
- `db-watchdog` (`watchdog/failover.sh`) pings `db-primary` every **5 seconds**.
- After **3 consecutive failed pings**, `db-watchdog`:
  1. Promotes `db-replica` (`STOP REPLICA; RESET REPLICA ALL; SET GLOBAL read_only = OFF; SET GLOBAL super_read_only = OFF;`).
  2. Rewrites `traefik/dynamic.yml` to shift weight to `mysql-replica: 1` and `mysql-primary: 0`.
  3. Enters standby mode (one-way failover) to prevent split-brain until a manual resync is performed.

## Automated Backups

- `db-backup` runs `cronie` on the schedule set by `BACKUP_SCHEDULE` (default: `0 2 * * *`, daily at 02:00).
- `backup/backup.sh` dumps `${MYSQL_DATABASE}` from `db-replica` using `--single-transaction --routines --triggers --set-gtid-purged=OFF` and compresses it to `/backups/todo_app_<YYYY-MM-DD_HH-MM-SS>.sql.gz` (persisted in the `db_backups` volume).
- Backups older than **7 days** are automatically removed.
- Trigger a manual backup anytime:

```bash
docker compose exec db-backup /usr/local/bin/backup.sh
```

## Monitoring

- **Prometheus** scrapes `localhost:9090` (Prometheus), `traefik:8082` (HTTP/TCP entrypoint & service metrics), and `cadvisor:8080` (container CPU, memory, network, and disk I/O) every 15s with a 7-day retention window.
- **Grafana** automatically loads Prometheus (`http://prometheus:9090`) as its default datasource via `monitoring/grafana/provisioning/datasources/prometheus.yml`.

## Local Development (Without Docker)

To run the Express server directly against local MySQL and Redis instances:

```bash
mysql -u root -p < database/init.sql
cd backend
cp .env.example .env
# Edit backend/.env with your local MySQL, Redis, and API_KEY values
npm install
npm run dev
```

The backend also serves the `frontend/` directory statically on `http://localhost:3000`.
