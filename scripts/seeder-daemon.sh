#!/bin/bash
# Seeder loop runner - runs seeders every 15 minutes indefinitely
# Usage: ./scripts/seeder-daemon.sh
# Background it: nohup ./scripts/seeder-daemon.sh &

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/seeder-logs"

mkdir -p "$LOG_DIR"

INTERVAL=900  # 15 minutes in seconds
LOGFILE="$LOG_DIR/daemon-$(date +%Y%m%d).log"

echo "[$(date)] Seeder daemon started. Running seeders every 15 minutes." | tee -a "$LOGFILE"
echo "[$(date)] Logs: $LOGFILE" | tee -a "$LOGFILE"

while true; do
  echo "" | tee -a "$LOGFILE"
  echo "[$(date)] Running seeders batch..." | tee -a "$LOGFILE"
  
  # Run seeders with --flush
  bash "$SCRIPT_DIR/run-seeders.sh" --flush >> "$LOGFILE" 2>&1
  rc=$?
  
  if [ $rc -eq 0 ]; then
    echo "[$(date)] Seeders completed successfully." | tee -a "$LOGFILE"
  else
    echo "[$(date)] Seeders completed with exit code $rc." | tee -a "$LOGFILE"
  fi
  
  # Sleep for 15 minutes
  echo "[$(date)] Sleeping for 15 minutes until next run..." | tee -a "$LOGFILE"
  sleep $INTERVAL
done
