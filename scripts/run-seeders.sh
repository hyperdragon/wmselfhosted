#!/bin/sh
# Run all seed scripts against the local Redis REST proxy.
# Usage: ./scripts/run-seeders.sh [--flush] [--parallel N]
#
# --flush      : Clear all Redis data before running (useful for fresh seeder runs).
# --parallel N : Run N seeders in parallel (default: 20).
#
# Requires the worldmonitor stack to be running (docker compose up -d).
# The Redis REST proxy listens on localhost:8079 by default.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Parse flags
FLUSH_REDIS=false
PARALLEL_COUNT=20
for arg in "$@"; do
  case "$arg" in
    --flush) FLUSH_REDIS=true ;;
    --parallel)
      # Next argument should be the number
      shift
      PARALLEL_COUNT="$1"
      ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
  shift 2>/dev/null || true
done

# Load REDIS_TOKEN (and any seeder API keys present) from .env so the
# host-side seeders can talk to the REST proxy with the same bearer the
# compose stack is using. Defaults removed in #3804 — the seeders fail-loud
# if REDIS_TOKEN is not in the environment or .env.
if [ -f "$PROJECT_DIR/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$PROJECT_DIR/.env"
  set +a
fi

UPSTASH_REDIS_REST_URL="${UPSTASH_REDIS_REST_URL:-http://localhost:8079}"
# This script targets the LOCAL Docker REST proxy, so REDIS_TOKEN always
# wins if set — even when UPSTASH_REDIS_REST_TOKEN also appears in .env
# (e.g. a contributor who also works on the Vercel/Upstash side and keeps
# the production token in the same file). Otherwise we'd silently send a
# Vercel-Upstash bearer to localhost:8079 and the proxy would 401 the
# request with no hint about why. Reviewer caught this on PR #3829.
if [ -n "${REDIS_TOKEN:-}" ]; then
  UPSTASH_REDIS_REST_TOKEN="$REDIS_TOKEN"
fi
if [ -z "${UPSTASH_REDIS_REST_TOKEN:-}" ]; then
  echo "ERROR: REDIS_TOKEN (or UPSTASH_REDIS_REST_TOKEN) is required." >&2
  echo "       Generate with: openssl rand -hex 32, then add to .env" >&2
  echo "       See SELF_HOSTING.md → Required Environment Variables." >&2
  exit 1
fi
export UPSTASH_REDIS_REST_URL UPSTASH_REDIS_REST_TOKEN

# Flush Redis if requested
if [ "$FLUSH_REDIS" = true ]; then
  echo "[*] Flushing Redis..."
  # Extract REDIS_PASSWORD from .env (use last occurrence to handle duplicates)
  REDIS_PASSWORD=$(grep 'REDIS_PASSWORD=' "$PROJECT_DIR/.env" | tail -1 | cut -d'=' -f2 | tr -d '"' | tr -d "'")
  if [ -z "$REDIS_PASSWORD" ]; then
    echo "    ERROR: REDIS_PASSWORD not found in .env" >&2
    exit 1
  fi
  
  # Find the redis container name
  REDIS_CONTAINER=$(docker inspect -f '{{.Name}}' $(docker ps --filter "label=com.docker.compose.service=redis" -q 2>/dev/null) 2>/dev/null | sed 's/^//')
  if [ -z "$REDIS_CONTAINER" ] && command -v docker >/dev/null 2>&1; then
    # Fallback: try to find it by compose
    REDIS_CONTAINER=$(docker-compose -f "$PROJECT_DIR/docker-compose.yml" ps --services 2>/dev/null | grep redis | head -1)
  fi
  
  if [ -n "$REDIS_CONTAINER" ]; then
    docker exec "worldmonitor-redis" redis-cli -a "$REDIS_PASSWORD" FLUSHALL >/dev/null 2>&1 && echo "    Done."
  else
    echo "    WARNING: Could not find redis container; skipping flush" >&2
  fi
fi

# Source API keys from docker-compose.override.yml if present.
# These keys are configured for the container but seeders run on the host.
OVERRIDE="$PROJECT_DIR/docker-compose.override.yml"
if [ -f "$OVERRIDE" ]; then
  _env_tmp=$(mktemp)
  # Extract YAML environment vars and convert to shell export statements
  grep -E '^[[:space:]]+[A-Z_]+:' "$OVERRIDE" \
    | sed 's/^[[:space:]]*//' \
    | sed 's/: */=/' \
    | sed "s/[\"']*//g" \
    | sed 's/ *#.*//' \
    | sed 's/^/export /' \
    | grep -E '^export (NASA_FIRMS|GROQ|AISSTREAM|FRED|FINNHUB|EIA|ALPHA_VANTAGE|ACLED|CLOUDFLARE|AVIATIONSTACK|OPENROUTER|LLM_|OLLAMA_)' > "$_env_tmp" 2>/dev/null || true
  
  if [ -s "$_env_tmp" ]; then
    . "$_env_tmp" 2>/dev/null || true
  fi
  rm -f "$_env_tmp"
fi

# Per-seeder wall-clock cap for STANDALONE seeders. They run sequentially, so a
# single upstream that hangs (e.g. a slow NOAA/NSIDC fetch that doesn't honour its
# own AbortSignal and keeps the node process alive for an hour) would burn the rest
# of the window and starve every later seeder — under a wrapping systemd/cron job
# timeout it drops everything after the hung one. Capping each seeder bounds that
# blast radius. Default 1800s (30min): above any standalone seeder's real runtime
# yet below the pathological hangs (60min+), so it kills only runaway runs.
# Override with SEED_TIMEOUT=<seconds>, or SEED_TIMEOUT=0 to disable.
#
# Bundle seeders (seed-bundle-*.mjs) are EXEMPT from this cap: scripts/_bundle-runner.mjs
# already hard-caps every section with its own wall-clock timer (SIGTERM→SIGKILL on
# the section's child PID — immune to the DNS-hang blind spot) and runs sections
# sequentially, so a bundle's *legitimate* total can exceed SEED_TIMEOUT (e.g.
# resilience-recovery's Import-HHI section alone budgets 30min). Wrapping a bundle in
# the outer cap would false-kill it mid-run and orphan the in-flight section child.
SEED_TIMEOUT="${SEED_TIMEOUT:-1800}"

# Resolve once whether the outer cap is usable (timeout(1) present and a positive
# numeric budget). Non-numeric/empty SEED_TIMEOUT → test errors → disabled (plain node).
if command -v timeout >/dev/null 2>&1 && [ "${SEED_TIMEOUT:-0}" -gt 0 ] 2>/dev/null; then
  timeout_enabled=true
else
  timeout_enabled=false
fi

# Bundle seeders self-bound per section — never wrap them in the outer cap.
is_bundle() {
  case "$1" in
    *seed-bundle-*) return 0 ;;
    *) return 1 ;;
  esac
}

# Whether THIS seeder is wrapped by the outer timeout.
caps_seed() {
  [ "$timeout_enabled" = true ] && ! is_bundle "$1"
}

run_seed() {
  node_file="$1"
  output_file="$2"
  
  # Native Windows Node does not understand MSYS paths such as /c/Users/...
  # and resolves them as C:\c\Users\.... Convert only when cygpath is present.
  if command -v cygpath >/dev/null 2>&1; then
    node_file="$(cygpath -w "$node_file")"
  fi

  if caps_seed "$1"; then
    # -k: if it ignores SIGTERM, SIGKILL it 30s later so the run can move on.
    timeout -k 30 "$SEED_TIMEOUT" node "$node_file" > "$output_file" 2>&1
  else
    node "$node_file" > "$output_file" 2>&1
  fi
}

ok=0 fail=0 skip=0 timedout=0

echo "[*] Running seeders in parallel (batch size: $PARALLEL_COUNT)..."
echo ""

# Prioritized seeders (those with API keys set in docker-compose.override.yml)
# Run these FIRST to maximize data collection with available credentials
PRIORITY_SEEDERS="
  seed-fire-detections.mjs
  seed-aisstream-positions.mjs
  seed-aisstream-trades.mjs
  seed-aviation.mjs
  seed-aviationstack.mjs
  seed-bigmac.mjs
  seed-eia-weekly-petroleum.mjs
  seed-acled-conflict.mjs
  seed-cloudflare-radar.mjs
  seed-groq-assessment.mjs
  seed-openrouter-assessment.mjs
  seed-finnhub-equity.mjs
  seed-fred.mjs
  seed-fred-series.mjs
"

# Temp directory for output files
TEMP_DIR=$(mktemp -d)
trap "rm -rf $TEMP_DIR" EXIT

# Function to process a batch of seeders
process_batch() {
  local batch_num=$1
  local start_idx=$2
  local end_idx=$3
  local is_priority=$4
  
  echo "[$(date +%H:%M:%S)] Batch $batch_num started ($(($end_idx - $start_idx + 1)) seeders)..."
  
  local batch_pids=""
  local batch_files=""
  local count=0
  
  # Launch up to PARALLEL_COUNT seeders in parallel
  local idx=$start_idx
  while [ $idx -le $end_idx ] && [ $count -lt $PARALLEL_COUNT ]; do
    local f="$idx"
    if [ -f "$f" ]; then
      local name="$(basename "$f")"
      local output_file="$TEMP_DIR/$(basename "$f" .mjs).log"
      
      run_seed "$f" "$output_file" &
      local pid=$!
      batch_pids="$batch_pids $pid"
      batch_files="$batch_files:$f:$output_file:$pid"
      count=$((count + 1))
    fi
    idx=$((idx + 1))
  done
  
  # Wait for all seeders in batch to complete
  for pid in $batch_pids; do
    wait $pid 2>/dev/null || true
  done
  
  # Process results
  echo "$batch_files" | tr ':' '\n' | while read -r f; do
    [ -z "$f" ] && continue
    read -r output_file || break
    read -r pid || break
    
    [ -z "$output_file" ] && continue
    
    name="$(basename "$f")"
    last=$(tail -1 "$output_file" 2>/dev/null)
    rc=$?
    
    if [ -f "$output_file" ]; then
      rc=$(tail -1 "$output_file" | grep -q . && echo 0 || echo 1)
    fi
    
    # Determine status
    if echo "$last" | grep -qi "skip\|not set\|missing.*key\|not found"; then
      echo "SKIP: $name ($last)"
    elif [ $rc -eq 0 ] && echo "$last" | grep -qi "ok\|done\|complete"; then
      echo "OK: $name"
    else
      echo "FAIL: $name ($last)"
    fi
  done
}

# Get all seed files
all_seeders=$(ls "$SCRIPT_DIR"/seed-*.mjs 2>/dev/null)
priority_set=""
for p in $PRIORITY_SEEDERS; do
  priority_set="$priority_set|$p"
done

echo "[→] Priority seeders (with API keys):"
batch=1
pids=""
count=0

for f in $all_seeders; do
  name="$(basename "$f")"
  # Check if in priority list
  if echo "$priority_set" | grep -q "|$name"; then
    output_file="$TEMP_DIR/$(basename "$f" .mjs).log"
    
    printf "  → %s ... " "$name"
    run_seed "$f" "$output_file" &
    pid=$!
    pids="$pids $pid"
    count=$((count + 1))
    
    # When we hit batch size, wait for completion
    if [ $count -ge $PARALLEL_COUNT ]; then
      for p in $pids; do
        wait $p 2>/dev/null || true
      done
      
      # Print results
      for ff in $(echo "$priority_set" | tr '|' '\n' | grep -v '^$'); do
        fp="$SCRIPT_DIR/$ff"
        if [ -f "$fp" ]; then
          log_file="$TEMP_DIR/$(basename "$fp" .mjs).log"
          if [ -f "$log_file" ]; then
            last=$(tail -1 "$log_file" 2>/dev/null)
            if echo "$last" | grep -qi "skip\|not set\|missing.*key\|not found"; then
              printf "SKIP\n"
              skip=$((skip + 1))
            elif grep -q "OK\|Done.*0ms" "$log_file" 2>/dev/null; then
              printf "OK\n"
              ok=$((ok + 1))
            else
              printf "FAIL\n"
              fail=$((fail + 1))
            fi
          fi
        fi
      done
      
      pids=""
      count=0
      batch=$((batch + 1))
    fi
  fi
done

# Wait for any remaining priority seeders
if [ -n "$pids" ]; then
  for p in $pids; do
    wait $p 2>/dev/null || true
  done
fi

echo ""
echo "[→] Remaining seeders (batch processing):"

# Process remaining seeders in batches
batch=1
pids=""
count=0
files_in_batch=""

for f in $all_seeders; do
  name="$(basename "$f")"
  # Skip if already in priority list
  if ! echo "$priority_set" | grep -q "|$name"; then
    output_file="$TEMP_DIR/$(basename "$f" .mjs).log"
    
    run_seed "$f" "$output_file" &
    pid=$!
    pids="$pids $pid"
    files_in_batch="$files_in_batch $f"
    count=$((count + 1))
    
    # When we hit batch size, wait for completion and show results
    if [ $count -ge $PARALLEL_COUNT ]; then
      echo "  [$(date +%H:%M:%S)] Batch $batch: waiting for $count seeders..."
      
      for p in $pids; do
        wait $p 2>/dev/null || true
      done
      
      # Print results for this batch
      for ff in $files_in_batch; do
        name="$(basename "$ff")"
        log_file="$TEMP_DIR/$(basename "$ff" .mjs).log"
        printf "  → %s ... " "$name"
        
        if [ -f "$log_file" ]; then
          last=$(tail -1 "$log_file" 2>/dev/null)
          if echo "$last" | grep -qi "skip\|not set\|missing.*key\|not found"; then
            printf "SKIP\n"
            skip=$((skip + 1))
          elif grep -q "Done.*}$" "$log_file" 2>/dev/null || grep -q "^  Verified" "$log_file"; then
            printf "OK\n"
            ok=$((ok + 1))
          else
            printf "FAIL\n"
            fail=$((fail + 1))
          fi
        else
          printf "FAIL (no log)\n"
          fail=$((fail + 1))
        fi
      done
      
      pids=""
      files_in_batch=""
      count=0
      batch=$((batch + 1))
    fi
  fi
done

# Wait for any remaining seeders
if [ -n "$pids" ]; then
  echo "  [$(date +%H:%M:%S)] Final batch: waiting for $count seeders..."
  
  for p in $pids; do
    wait $p 2>/dev/null || true
  done
  
  # Print results for final batch
  for ff in $files_in_batch; do
    name="$(basename "$ff")"
    log_file="$TEMP_DIR/$(basename "$ff" .mjs).log"
    printf "  → %s ... " "$name"
    
    if [ -f "$log_file" ]; then
      last=$(tail -1 "$log_file" 2>/dev/null)
      if echo "$last" | grep -qi "skip\|not set\|missing.*key\|not found"; then
        printf "SKIP\n"
        skip=$((skip + 1))
      elif grep -q "Done.*}$" "$log_file" 2>/dev/null || grep -q "^  Verified" "$log_file"; then
        printf "OK\n"
        ok=$((ok + 1))
      else
        printf "FAIL\n"
        fail=$((fail + 1))
      fi
    else
      printf "FAIL (no log)\n"
      fail=$((fail + 1))
    fi
  done
fi

echo ""
echo "Done: $ok ok, $skip skipped, $fail failed"
echo ""
echo "Tip: To clear Redis and re-run all seeders in one go, use:"
echo "  ./scripts/run-seeders.sh --flush"
echo ""
echo "Tip: To adjust parallel batch size (default 20), use:"
echo "  ./scripts/run-seeders.sh --flush --parallel 10"
echo ""

if [ $fail -gt 0 ]; then
  exit 1
fi
