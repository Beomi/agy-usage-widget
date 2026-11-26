#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BIN="$ROOT_DIR/build/Release/AgyUsageWidget.app/Contents/MacOS/AgyUsageWidget"

if [[ ! -x "$APP_BIN" ]]; then
  echo "Missing Release binary at $APP_BIN. Run ./scripts/build.sh first." >&2
  exit 1
fi

DURATION_SECONDS="${1:-65}"
INTERVAL_SECONDS=5

echo "==> Launching $APP_BIN for ${DURATION_SECONDS}s resource benchmark..."
"$APP_BIN" >/dev/null 2>&1 &
PID=$!

cleanup() {
  if kill -0 "$PID" 2>/dev/null; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

sleep 5

SAMPLES=0
SUM_FP_MB=0
PEAK_FP_MB=0
SUM_RSS_KB=0
SUM_CPU=0
PEAK_CPU=0

parse_footprint_mb() {
  local pid="$1"
  local fp_line
  fp_line="$(footprint -p "$pid" 2>/dev/null | grep -m1 "Footprint:" || true)"
  if [[ -z "$fp_line" ]]; then
    return 1
  fi
  echo "$fp_line" | awk '
    {
      for (i = 1; i <= NF; i++) {
        if ($i == "Footprint:") {
          val = $(i+1);
          unit = $(i+2);
          if (unit == "B") printf "%.2f", val / (1024.0 * 1024.0);
          else if (unit == "KB") printf "%.2f", val / 1024.0;
          else if (unit == "MB") printf "%.2f", val;
          else if (unit == "GB") printf "%.2f", val * 1024.0;
          exit 0;
        }
      }
      exit 1;
    }'
}

ELAPSED=0
while (( ELAPSED < DURATION_SECONDS )); do
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "Process exited unexpectedly during benchmark!" >&2
    exit 1
  fi

  LINE="$(ps -o rss=,pcpu= -p "$PID" | tr -s ' ')"
  RSS_KB="$(echo "$LINE" | awk '{print $1}')"
  CPU_PCT="$(echo "$LINE" | awk '{print $2}')"
  FP_MB="$(parse_footprint_mb "$PID" || true)"

  if [[ -z "$FP_MB" ]]; then
    echo "Failed to parse physical memory footprint via footprint -p $PID" >&2
    exit 1
  fi

  if [[ -n "$RSS_KB" && -n "$CPU_PCT" ]]; then
    SAMPLES=$((SAMPLES + 1))
    SUM_RSS_KB=$((SUM_RSS_KB + RSS_KB))
    SUM_FP_MB="$(awk -v s="$SUM_FP_MB" -v f="$FP_MB" 'BEGIN {printf "%.4f", s + f}')"
    PEAK_FP_MB="$(awk -v p="$PEAK_FP_MB" -v f="$FP_MB" 'BEGIN {if (f > p) printf "%.2f", f; else printf "%.2f", p}')"

    SUM_CPU="$(awk -v s="$SUM_CPU" -v c="$CPU_PCT" 'BEGIN {printf "%.4f", s + c}')"
    PEAK_CPU="$(awk -v p="$PEAK_CPU" -v c="$CPU_PCT" 'BEGIN {if (c > p) printf "%.2f", c; else printf "%.2f", p}')"

    RSS_MB="$(awk -v k="$RSS_KB" 'BEGIN {printf "%.2f", k / 1024.0}')"
    echo "  [+${ELAPSED}s] Footprint=${FP_MB} MB, CPU=${CPU_PCT}%, RSS(incl. shared dyld)=${RSS_MB} MB"
  fi

  sleep "$INTERVAL_SECONDS"
  ELAPSED=$((ELAPSED + INTERVAL_SECONDS))
done

AVG_FP_MB="$(awk -v s="$SUM_FP_MB" -v n="$SAMPLES" 'BEGIN {printf "%.2f", s / n}')"
AVG_RSS_MB="$(awk -v s="$SUM_RSS_KB" -v n="$SAMPLES" 'BEGIN {printf "%.2f", (s / n) / 1024.0}')"
AVG_CPU="$(awk -v s="$SUM_CPU" -v n="$SAMPLES" 'BEGIN {printf "%.2f", s / n}')"

echo ""
echo "==> Benchmark Summary ($SAMPLES samples over ${DURATION_SECONDS}s):"
echo "    Peak Physical Footprint : ${PEAK_FP_MB} MB (target < 50.00 MB)"
echo "    Avg  Physical Footprint : ${AVG_FP_MB} MB"
echo "    Avg  RSS (incl. shared) : ${AVG_RSS_MB} MB"
echo "    Peak CPU                : ${PEAK_CPU}%"
echo "    Avg  CPU                : ${AVG_CPU}% (target < 5.00%)"

PASS_MEM="$(awk -v m="$PEAK_FP_MB" 'BEGIN {print (m < 50.0) ? 1 : 0}')"
PASS_CPU="$(awk -v c="$AVG_CPU" 'BEGIN {print (c < 5.0) ? 1 : 0}')"

if [[ "$PASS_MEM" != "1" || "$PASS_CPU" != "1" ]]; then
  echo "FAIL: Resource threshold exceeded!" >&2
  exit 1
fi

echo "PASS: Within < 50 MB physical memory footprint and < 5% CPU targets."
