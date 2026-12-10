#!/bin/bash
# monitor.sh - 대상 프로세스의 CPU/MEM/스레드/상태를 주기적으로 기록하는 관제 스크립트
# usage: monitor.sh [PROCESS_PATTERN] [INTERVAL_SEC] [LOG_FILE]
PATTERN="${1:-agent-leak-app}"
INTERVAL="${2:-5}"
LOG_FILE="${3:-${AGENT_LOG_DIR:-.}/monitor.log}"

log() { echo "$1" | tee -a "$LOG_FILE"; }

while true; do
  TS="$(date '+%Y-%m-%d %H:%M:%S')"
  # 프로세스 이름(comm) 기준 매칭. PyInstaller 바이너리는 부트로더(부모)+실제 워커(자식) 2개가 뜨므로
  # 가장 최근에 생성된(-n) 자식 = 실제 파이썬 워커 프로세스를 관제 대상으로 삼는다.
  PID=""
  for p in $(pgrep "$PATTERN"); do   # 좀비(Z) 프로세스는 제외
    [ "$(ps -o stat= -p "$p" | cut -c1)" != "Z" ] && PID="$p"
  done
  DISK="$(df -h / | awk 'NR==2{print $4}')"
  if command -v ufw >/dev/null 2>&1; then FW="$(ufw status 2>/dev/null | awk 'NR==1{print $2}')"; else FW="n/a"; fi
  if [ -z "$PID" ]; then
    log "[$TS] PROCESS:$PATTERN STATUS:NOT_RUNNING DISK:$DISK FIREWALL:$FW"
  else
    # top 2회 샘플링 중 두 번째 값 = 직전 구간의 순간 CPU 사용률
    read -r CPU MEM <<<"$(top -b -n 2 -d 1 -p "$PID" | awk -v p="$PID" '$1==p{c=$9;m=$10} END{print c, m}')"
    read -r RSS VSZ NLWP STAT <<<"$(ps -o rss=,vsz=,nlwp=,stat= -p "$PID")"
    log "[$TS] PROCESS:$PATTERN PID:$PID CPU:${CPU}% MEM:${MEM}% RSS:$((RSS/1024))MB VSZ:$((VSZ/1024))MB THREADS:$NLWP STAT:$STAT DISK:$DISK FIREWALL:$FW"
  fi
  sleep "$INTERVAL"
done
