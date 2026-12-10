#!/bin/bash
# cpu_metric_check.sh - 외부에서 실제 CPU 부하를 걸었을 때 앱의 "Current Load" 값이 반응하는지 확인
# usage: cpu_metric_check.sh <N_BURNERS>
N="${1:-8}"
for i in $(seq 1 "$N"); do yes > /dev/null & done
sleep 2
echo "=== burners started: $N x 'yes'"; top -b -n 1 | sed -n '1,5p'
/opt/scripts/run_case.sh cpu_6_stress_occ100 120 MEMORY_LIMIT=512 CPU_MAX_OCCUPY=100 MULTI_THREAD_ENABLE=false
pkill -x yes
