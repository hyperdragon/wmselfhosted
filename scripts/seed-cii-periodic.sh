#!/bin/bash
# Wrapper to seed CII scores every 15 minutes
# Run from seeder-daemon or cron every 15 minutes

PROJECT_DIR="/run/media/averone/shibi/apps/worldmonitor"
REDIS_PASSWORD=$(grep 'REDIS_PASSWORD=' "$PROJECT_DIR/.env" 2>/dev/null | tail -1 | cut -d'=' -f2 | tr -d '"')

if [ -z "$REDIS_PASSWORD" ]; then
  # Try hardcoded password as fallback
  REDIS_PASSWORD="bfb8409fd6e2ead45466c5a3ab70b2423b261939a089cf5d96907fd64841c787"
fi

echo "[$(date)] Running CII comprehensive seeder..."

# Generate CII scores - capture stderr and stdout separately
OUTPUT=$(node "$PROJECT_DIR/scripts/seed-cii-comprehensive.mjs" 2>&1)
STATUS=$?

if [ $STATUS -ne 0 ]; then
  echo "[$(date)] ERROR: CII seeder failed"
  echo "$OUTPUT"
  exit 1
fi

# Extract JSON from output
JSON=$(echo "$OUTPUT" | grep -A 100000 '\[JSON_OUTPUT\]' | tail -n +2)

if [ -z "$JSON" ]; then
  echo "[$(date)] ERROR: No JSON output from CII seeder"
  exit 1
fi

# Show status
echo "$OUTPUT" | grep "^\[CII\]"

# Cache to Redis (both live and stale keys)
docker exec worldmonitor-redis redis-cli -a "$REDIS_PASSWORD" \
  SET "risk:scores:sebuf:v8" "$JSON" EX 600 > /dev/null 2>&1 && \
docker exec worldmonitor-redis redis-cli -a "$REDIS_PASSWORD" \
  SET "risk:scores:sebuf:stale:v8" "$JSON" EX 3600 > /dev/null 2>&1

if [ $? -eq 0 ]; then
  echo "[$(date)] CII scores cached successfully"
else
  echo "[$(date)] WARNING: Failed to cache CII scores to Redis"
  exit 1
fi
