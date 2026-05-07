#!/usr/bin/env bash
# AU Fullstack Challenge - orchestrator script
# Clones, configures and runs au-backend and au-frontend in dev mode.

set -euo pipefail

# -----------------------------------------------------------------------------
# Constants
# -----------------------------------------------------------------------------
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGS_DIR="$ROOT_DIR/logs"

BACKEND_DIR="$ROOT_DIR/au-backend"
FRONTEND_DIR="$ROOT_DIR/au-frontend"

BACKEND_REPO="https://github.com/myke-oliveira/au-backend.git"
FRONTEND_REPO="https://github.com/myke-oliveira/au-frontend.git"

BACKEND_PORT="3001"
FRONTEND_PORT="3000"
BACKEND_URL="http://localhost:${BACKEND_PORT}"
FRONTEND_URL="http://localhost:${FRONTEND_PORT}"
HEALTH_URL="${BACKEND_URL}/health"

PG_CONTAINER="au-postgres"
PG_IMAGE="postgres:16"
PG_USER="postgres"
PG_PASSWORD="mysecretpassword"
PG_DB="au_fullstack_challenge"
PG_PORT="5432"
DATABASE_URL="postgresql://${PG_USER}:${PG_PASSWORD}@localhost:${PG_PORT}/${PG_DB}?schema=public"

# Flags
KEEP_DB=0
NO_OPEN=0

# Background PIDs
BACKEND_PID=""
FRONTEND_PID=""

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
color() {
  # $1=color $2=message
  local c="$1"; shift
  local code
  case "$c" in
    red) code="31" ;;
    green) code="32" ;;
    yellow) code="33" ;;
    blue) code="34" ;;
    magenta) code="35" ;;
    cyan) code="36" ;;
    *) code="0" ;;
  esac
  printf "\033[1;%sm%s\033[0m\n" "$code" "$*"
}

log()   { color cyan    "[au] $*"; }
ok()    { color green   "[au] $*"; }
warn()  { color yellow  "[au] $*"; }
err()   { color red     "[au] $*" >&2; }

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --keep-db       Do not stop the Postgres container on exit.
  --no-open       Do not open the browser automatically.
  -h, --help      Show this help.
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --keep-db) KEEP_DB=1 ;;
      --no-open) NO_OPEN=1 ;;
      -h|--help) usage; exit 0 ;;
      *) err "Unknown option: $1"; usage; exit 1 ;;
    esac
    shift
  done
}

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    err "Missing required command: $cmd"
    return 1
  fi
}

check_prereqs() {
  log "Checking prerequisites..."
  local missing=0
  for c in git node npm docker curl; do
    if ! require_cmd "$c"; then
      missing=1
    fi
  done
  if [[ $missing -ne 0 ]]; then
    err "Install the missing commands above and re-run."
    exit 1
  fi

  local node_major
  node_major="$(node -p 'process.versions.node.split(".")[0]')"
  if [[ "$node_major" -lt 20 ]]; then
    warn "Node $(node -v) detected. Node >= 20 is recommended."
  fi

  if ! docker info >/dev/null 2>&1; then
    err "Docker daemon is not reachable. Start Docker and try again."
    exit 1
  fi

  ok "Prerequisites OK."
}

clone_if_missing() {
  local dir="$1" repo="$2" name="$3"
  if [[ -d "$dir/.git" ]]; then
    log "$name already cloned at $dir (skipping clone)."
  elif [[ -d "$dir" ]]; then
    warn "$dir exists but is not a git repo; skipping clone."
  else
    log "Cloning $name from $repo..."
    git clone "$repo" "$dir"
    ok "Cloned $name."
  fi
}

ensure_backend_env() {
  local env_file="$BACKEND_DIR/.env"
  if [[ -f "$env_file" ]]; then
    log "Backend .env already exists (keeping current values)."
    return
  fi
  log "Generating backend .env..."
  cat > "$env_file" <<EOF
DATABASE_URL="${DATABASE_URL}"
PORT=${BACKEND_PORT}
EOF
  ok "Backend .env created."
}

ensure_frontend_env() {
  local env_file="$FRONTEND_DIR/.env"
  if [[ -f "$env_file" ]]; then
    log "Frontend .env already exists (keeping current values)."
    return
  fi
  log "Generating frontend .env..."
  cat > "$env_file" <<EOF
NEXT_PUBLIC_API_URL=${BACKEND_URL}
EOF
  ok "Frontend .env created."
}

start_postgres() {
  log "Ensuring Postgres container '${PG_CONTAINER}' is running..."

  if docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
    ok "Container '${PG_CONTAINER}' is already running."
  elif docker ps -a --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
    log "Starting existing container '${PG_CONTAINER}'..."
    docker start "$PG_CONTAINER" >/dev/null
  else
    log "Creating container '${PG_CONTAINER}' (${PG_IMAGE})..."
    docker run -d \
      --name "$PG_CONTAINER" \
      -e POSTGRES_USER="$PG_USER" \
      -e POSTGRES_PASSWORD="$PG_PASSWORD" \
      -e POSTGRES_DB="$PG_DB" \
      -p "${PG_PORT}:5432" \
      "$PG_IMAGE" >/dev/null
  fi

  log "Waiting for Postgres to accept connections..."
  local attempts=60
  local i=0
  while (( i < attempts )); do
    if docker exec "$PG_CONTAINER" pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1; then
      ok "Postgres is ready."
      return
    fi
    sleep 1
    i=$((i+1))
  done
  err "Postgres did not become ready in time."
  exit 1
}

ensure_node_modules() {
  local dir="$1" name="$2"
  if [[ -d "$dir/node_modules" ]]; then
    log "$name dependencies already installed (skipping npm install)."
    return
  fi
  log "Installing $name dependencies..."
  if [[ -f "$dir/package-lock.json" ]]; then
    (cd "$dir" && npm ci)
  else
    (cd "$dir" && npm install)
  fi
  ok "$name dependencies installed."
}

prepare_prisma() {
  log "Running Prisma generate..."
  (cd "$BACKEND_DIR" && npx --yes prisma generate)

  log "Applying Prisma migrations (migrate deploy)..."
  if ! (cd "$BACKEND_DIR" && npx --yes prisma migrate deploy); then
    warn "'prisma migrate deploy' failed; falling back to 'prisma db push'..."
    (cd "$BACKEND_DIR" && npx --yes prisma db push --skip-generate)
  fi
  ok "Database schema is up to date."
}

wait_for_url() {
  local url="$1" name="$2" attempts="${3:-90}"
  log "Waiting for $name at $url ..."
  local i=0
  while (( i < attempts )); do
    if curl -fsS -o /dev/null "$url" 2>/dev/null; then
      ok "$name is up."
      return
    fi
    sleep 1
    i=$((i+1))
  done
  err "$name did not respond at $url within ${attempts}s."
  exit 1
}

start_backend() {
  mkdir -p "$LOGS_DIR"
  log "Starting backend (npm run start:dev) -> logs/backend.log"
  setsid bash -c "cd \"$BACKEND_DIR\" && exec npm run start:dev" \
    >"$LOGS_DIR/backend.log" 2>&1 </dev/null &
  BACKEND_PID=$!
  log "Backend PID: $BACKEND_PID (process group)"
}

start_frontend() {
  mkdir -p "$LOGS_DIR"
  log "Starting frontend (npm run dev) -> logs/frontend.log"
  setsid bash -c "cd \"$FRONTEND_DIR\" && exec npm run dev" \
    >"$LOGS_DIR/frontend.log" 2>&1 </dev/null &
  FRONTEND_PID=$!
  log "Frontend PID: $FRONTEND_PID (process group)"
}

open_browser() {
  if [[ "$NO_OPEN" -eq 1 ]]; then
    log "Skipping browser open (--no-open)."
    return
  fi
  local url="$1"
  log "Opening browser at $url ..."
  if command -v xdg-open >/dev/null 2>&1; then
    (xdg-open "$url" >/dev/null 2>&1 &) || true
  elif command -v open >/dev/null 2>&1; then
    (open "$url" >/dev/null 2>&1 &) || true
  elif command -v cmd.exe >/dev/null 2>&1; then
    (cmd.exe /c start "$url" >/dev/null 2>&1 &) || true
  else
    warn "No browser opener found; navigate manually to $url"
  fi
}

stop_group() {
  # Stop a process group (PGID == leader PID, since we used setsid).
  local pid="$1"
  if [[ -z "$pid" ]]; then return; fi
  if ! kill -0 "$pid" 2>/dev/null; then return; fi
  kill -TERM -- "-$pid" 2>/dev/null || true
  local i=0
  while kill -0 "$pid" 2>/dev/null && (( i < 10 )); do
    sleep 0.5
    i=$((i+1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL -- "-$pid" 2>/dev/null || true
  fi
}

cleanup() {
  local exit_code=$?
  trap - INT TERM EXIT
  echo
  log "Shutting down..."

  if [[ -n "$FRONTEND_PID" ]]; then
    log "Stopping frontend (PGID $FRONTEND_PID)..."
    stop_group "$FRONTEND_PID"
  fi
  if [[ -n "$BACKEND_PID" ]]; then
    log "Stopping backend (PGID $BACKEND_PID)..."
    stop_group "$BACKEND_PID"
  fi

  wait 2>/dev/null || true

  # Belt-and-suspenders: free dev ports if anything escaped the process group.
  if command -v lsof >/dev/null 2>&1; then
    lsof -ti ":${BACKEND_PORT}" 2>/dev/null | xargs -r kill -KILL 2>/dev/null || true
    lsof -ti ":${FRONTEND_PORT}" 2>/dev/null | xargs -r kill -KILL 2>/dev/null || true
  fi

  if [[ "$KEEP_DB" -eq 0 ]]; then
    if docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
      log "Stopping Postgres container '${PG_CONTAINER}'..."
      docker stop "$PG_CONTAINER" >/dev/null || true
    fi
  else
    log "Keeping Postgres container '${PG_CONTAINER}' running (--keep-db)."
  fi

  ok "Done."
  exit "$exit_code"
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
  parse_args "$@"

  trap cleanup INT TERM EXIT

  check_prereqs

  clone_if_missing "$BACKEND_DIR"  "$BACKEND_REPO"  "au-backend"
  clone_if_missing "$FRONTEND_DIR" "$FRONTEND_REPO" "au-frontend"

  ensure_backend_env
  ensure_frontend_env

  start_postgres

  ensure_node_modules "$BACKEND_DIR"  "au-backend"
  ensure_node_modules "$FRONTEND_DIR" "au-frontend"

  prepare_prisma

  start_backend
  wait_for_url "$HEALTH_URL" "backend /health" 120

  start_frontend
  wait_for_url "$FRONTEND_URL" "frontend"      120

  open_browser "$FRONTEND_URL"

  ok "All services running."
  log "Backend:  $BACKEND_URL  (logs: logs/backend.log)"
  log "Frontend: $FRONTEND_URL (logs: logs/frontend.log)"
  log "Press Ctrl+C to stop."

  while true; do
    if [[ -n "$BACKEND_PID" ]] && ! kill -0 "$BACKEND_PID" 2>/dev/null; then
      err "Backend process exited unexpectedly. See logs/backend.log."
      exit 1
    fi
    if [[ -n "$FRONTEND_PID" ]] && ! kill -0 "$FRONTEND_PID" 2>/dev/null; then
      err "Frontend process exited unexpectedly. See logs/frontend.log."
      exit 1
    fi
    sleep 2
  done
}

main "$@"
