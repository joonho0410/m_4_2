#!/bin/bash
# run_case.sh - 실험 1회 실행 하네스 (컨테이너 내부, 일반 사용자로 실행)
# usage: run_case.sh <CASE_NAME> <MAX_SECONDS> [ENV=VALUE ...]
# 결과: ~/runs/<CASE_NAME>/{app.out, agent_app.log, monitor.log, snapshots.log, result.txt}
set -u
source ~/.agent_env
CASE="$1"; MAX="$2"; shift 2
DIR="$HOME/runs/$CASE"; rm -rf "$DIR"; mkdir -p "$DIR"; cd "$DIR"
export AGENT_LOG_DIR="$DIR" PYTHONUNBUFFERED=1
for kv in "$@"; do export "$kv"; done
echo "ENV: MEMORY_LIMIT=$MEMORY_LIMIT CPU_MAX_OCCUPY=$CPU_MAX_OCCUPY MULTI_THREAD_ENABLE=$MULTI_THREAD_ENABLE" | tee result.txt

START=$(date +%s.%N); echo "START: $(date '+%F %T')" >> result.txt
/opt/app/${APP_BIN:-agent-leak-app-arm64} > app.out 2>&1 &
APP=$!
sleep 1
/opt/scripts/monitor.sh agent-leak-app 2 "$DIR/monitor.log" > /dev/null 2>&1 &
MON=$!

snap() {  # 시스템 도구 스냅샷: ps -L(스레드별 상태/wchan), top -H
  local W; W="$(pgrep -n agent-leak-app)"; [ -z "$W" ] && return
  { echo "===== $(date '+%F %T') ====="
    ps -ef | grep '[/]opt/app/agent-leak-app'
    ps -L -o pid,ppid,lwp,stat,ni,pcpu,rss,wchan:22,time,comm -p "$W"
    top -H -b -n 1 -p "$W" | sed -n '1,5p;7,20p'
  } >> snapshots.log
}

i=0
while kill -0 $APP 2>/dev/null; do
  NOW=$(date +%s); EL=$((NOW-${START%.*}))
  [ $((i % 5)) -eq 0 ] && snap
  if [ "$EL" -ge "$MAX" ]; then echo "TIMEOUT: still alive after ${MAX}s -> stopping (SIGTERM, then SIGKILL)" >> result.txt
     snap; kill -TERM $APP 2>/dev/null; sleep 3; pkill -KILL -x agent-leak-app- 2>/dev/null; break; fi
  sleep 2; i=$((i+1))
done
wait $APP 2>/dev/null; RC=$?
END=$(date +%s.%N)
sleep 3; kill $MON 2>/dev/null
ALIVE=$(awk -v a="$START" -v b="$END" 'BEGIN{printf "%.1f", b-a}')
SIG=""; [ $RC -gt 128 ] && SIG=" (signal $((RC-128)): $(kill -l $((RC-128))))"
{ echo "END:   $(date '+%F %T')"; echo "EXIT_CODE: $RC$SIG"; echo "SURVIVAL_SECONDS: $ALIVE"; } >> result.txt
cat result.txt
