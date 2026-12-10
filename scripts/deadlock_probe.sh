#!/bin/bash
# deadlock_probe.sh - 데드락 상태의 프로세스를 시간 간격을 두고 2회 측정해 "진행 없음"을 확인
# usage: deadlock_probe.sh <LOG_FILE_OF_APP> <GAP_SECONDS>
LOG="$1"; GAP="${2:-30}"
W="$(pgrep -n agent-leak-app)"; P="$(ps -o ppid= -p "$W" | tr -d ' ')"
probe() {
  echo "===== $(date '+%F %T')  (worker PID=$W, parent PID=$P)"
  echo "--- ps -ef | grep agent-leak-app"; ps -ef | grep '[/]opt/app/agent-leak-app'
  echo "--- pstree -p $P"; pstree -p "$P"
  echo "--- ps -L (thread별 상태/WCHAN/CPU시간)"; ps -L -o pid,lwp,stat,pcpu,rss,wchan:22,time,comm -p "$W"
  echo "--- /proc/$W/task/*: thread별 컨텍스트 스위치 횟수와 상태"
  for t in /proc/$W/task/*; do
    printf "TID %-6s state=%-14s wchan=%-18s vol_ctxt=%-6s nonvol_ctxt=%s\n" "$(basename $t)" \
      "$(awk '/^State/{print $2$3}' $t/status)" "$(cat $t/wchan)" \
      "$(awk '/^voluntary_ctxt/{print $2}' $t/status)" "$(awk '/^nonvoluntary_ctxt/{print $2}' $t/status)"
  done
  echo "--- /proc/$W/stat utime+stime(ticks): $(awk '{print $14+$15}' /proc/$W/stat)"
  echo "--- app log: $(stat -c 'size=%s bytes, mtime=%y' "$LOG")"
  echo "--- last log line: $(tail -1 "$LOG")"
  echo "--- listening sockets"; ss -ltnp 2>/dev/null | grep -E 'State|15034'
}
probe; sleep "$GAP"; probe
