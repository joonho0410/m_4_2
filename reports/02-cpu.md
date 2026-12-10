# [Bug] CPU Latency - CpuWorker 부하가 Watchdog 임계치(50%)를 넘으면 SIGTERM으로 보호 종료됨

| 항목 | 내용 |
|---|---|
| Labels | `bug`, `cpu`, `watchdog`, `severity: major` |
| 대상 | `agent-leak-app` (arm64, PyInstaller 패키징 Python 앱). 비교용으로 x86 바이너리도 실행 |
| 환경 | Docker `ubuntu:24.04` (aarch64), 8 vCPU / 3.9 GiB, 실행 계정 `agent`(uid 1001) |
| 재현 조건 | `CPU_MAX_OCCUPY=80` (MEMORY_LIMIT=512, MULTI_THREAD_ENABLE=false) |
| 재현율 | 100% (CPU_MAX_OCCUPY 60/80/80/100 및 x86 100, 외부 부하 상태 100 — 6회 모두 재현) |
| 원본 로그 | `runs/cpu_1_occ100/` ~ `runs/cpu_6_stress_occ100/`, `runs/cpu_x86_occ100/`, `runs/cpu_2_occ80a_procstat.log` |

---

## 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 기동 후 **약 30초** 만에 종료된다. 종료 코드는 **143(=128+15, SIGTERM)** 이다.
  종료 직전 로그는 `[CRITICAL] [CpuWorker] CPU Threshold Violated!` 한 줄이다.
- **언제**: `[CpuWorker]`가 시작되면 `Current Load`가 3초마다 계단식으로 오른다(5% → 12% → … → 52%). 이 값이 **처음으로 50%를 넘는 순간** 종료된다.
- **어떤 조건에서**: `CPU_MAX_OCCUPY`가 50보다 클 때(부트 화면에 `[ WARNING: Recommend Under 50% ]` 표시).
  60, 80, 100 어느 값이든 **같은 지점(50% 초과)에서** 종료된다.
- **특이 사항**: 앱 로그의 `Current Load`는 50% 이상까지 치솟았다. 그런데 OS 도구(`top`, `ps`, `/proc`)로 측정한 이 프로세스의 실제 CPU 사용률은 **0~4%** 에 머물렀다(2-3 참고).
  즉 Watchdog이 감시하는 "CPU 부하"는 **앱이 내부에서 계산하는 지표**이고, OS가 측정하는 CPU 시간과는 다르다.

## 2. Evidence & Logs (증거 자료)

### 2-1. 프로그램 실행 로그 — 부하 상승 → 임계치 위반 (`runs/cpu_2_occ80a/agent_app.log`)

```
2026-12-10 08:53:13,420 [INFO] [SafetyGuard] Process priority lowered (nice=10).
2026-12-10 08:53:13,420 [INFO] Agent listening at port 15034
2026-12-10 08:53:15,438 [INFO] [CpuWorker] Started. Maximum CPU Limit: 80%
2026-12-10 08:53:15,439 [INFO] [CpuWorker] Current Load: 5.00%
2026-12-10 08:53:18,565 [INFO] [CpuWorker] Current Load: 12.37%
2026-12-10 08:53:24,816 [INFO] [CpuWorker] Current Load: 21.63%
2026-12-10 08:53:31,078 [INFO] [CpuWorker] Current Load: 30.20%
2026-12-10 08:53:37,334 [INFO] [CpuWorker] Current Load: 34.45%
2026-12-10 08:53:43,583 [INFO] [CpuWorker] Current Load: 42.83%
2026-12-10 08:53:46,713 [INFO] [CpuWorker] Current Load: 52.12%       <-- 처음으로 50% 초과
2026-12-10 08:53:46,817 [CRITICAL] [CpuWorker] CPU Threshold Violated! (52.120000000000005%).
```

```
Current Load (앱 내부 지표)
 60% ┤                                          ● 52.12  → CRITICAL → SIGTERM
 50% ┤ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─  Watchdog 임계치(50%)
 40% ┤                                     ● 42.83
 30% ┤                    ● 30.20  ● 33.58 ● 34.45 ● 36.40
 20% ┤          ● 21.63 ● 21.86
 10% ┤ ● 12.37 ● 13.08
  0% ┤● 5.00
     └──────────────────────────────────────────────▶ 3초 간격
```

실행 결과(`runs/cpu_2_occ80a/result.txt`):

```
START: 2026-12-10 08:53:13
END:   2026-12-10 08:53:50
EXIT_CODE: 143 (signal 15: TERM)
```

부트 단계 경고(`runs/cpu_2_occ80a/app.out`):

```
 [ CPU    ] Limit: 80%  		[ WARNING: Recommend Under 50% ]
```

> 과제 예시의 `[SYSTEM] WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM)` 배너는 이 환경에서 출력되지 않았다(`PYTHONUNBUFFERED=1`로 버퍼 유실 가능성은 없앰).
> 마지막 로그는 `CPU Threshold Violated!`이고, 약 0.1초 뒤 프로세스가 SIGTERM(143)으로 끝났다.
> 그 시점에 실험 하네스는 시그널을 보내지 않았고(타임아웃 300초 전), 컨테이너 안에는 이 앱을 종료시킬 다른 프로세스가 없다. 따라서 **앱 내부 Watchdog이 보낸 SIGTERM**으로 판단한다.

### 2-2. 여러 설정에서 반복 측정 — 임계치는 CPU_MAX_OCCUPY와 무관하게 50%

생존 시간은 앱 로그 타임스탬프 기준이다(`CpuWorker Started` → `CRITICAL`).

| 실행 | CPU_MAX_OCCUPY | 위반 직전 Load | 위반 시 Load | 생존 시간 | 종료 코드 |
|---|---|---|---|---|---|
| `cpu_4_occ60` | 60 | 45.91% | **50.27%** | 28.2초 | 143 |
| `cpu_2_occ80a` | 80 | 42.83% | **52.12%** | 31.4초 | 143 |
| `cpu_3_occ80b` | 80 | 49.93% | **59.82%** | 31.3초 | 143 |
| `cpu_1_occ100` | 100 | 48.30% | **55.73%** | 28.3초 | 143 |
| `cpu_x86_occ100` (x86 바이너리) | 100 | 47.41% | **56.84%** | 28.3초 | 143 |

- 위반 시 Load는 모두 **50% 초과**, 직전 Load는 모두 **50% 이하**다. CPU_MAX_OCCUPY(60/80/100)에 도달하기 훨씬 전에 종료됐다.
- 그러므로 Watchdog 임계치는 **50%로 고정**되어 있고(부트 경고 `Recommend Under 50%`와 일치), `CPU_MAX_OCCUPY`는 CpuWorker가 **부하를 어디까지 끌어올릴지 정하는 상한**이다.
  상한이 50을 넘으면 부하가 언젠가 50을 넘을 수밖에 없으므로 종료가 확정된다.

### 2-3. monitor.sh / top / ps / `/proc` — OS가 보는 이 프로세스의 CPU

monitor.sh(`runs/cpu_2_occ80a/monitor.log`): 앱이 Load 5% → 52%를 보고하는 동안 OS 기준 CPU는 0~4%다.

```
[2026-12-10 08:53:14] PROCESS:agent-leak-app PID:7236 CPU:1.0% MEM:0.4% RSS:16MB THREADS:1 STAT:SN
[2026-12-10 08:53:20] PROCESS:agent-leak-app PID:7236 CPU:2.0% MEM:0.4% RSS:16MB THREADS:1 STAT:SN
[2026-12-10 08:53:30] PROCESS:agent-leak-app PID:7236 CPU:3.0% MEM:0.4% RSS:16MB THREADS:1 STAT:SN
[2026-12-10 08:53:33] PROCESS:agent-leak-app PID:7236 CPU:4.0% MEM:0.4% RSS:16MB THREADS:1 STAT:SN   <-- OS 기준 최고점
[2026-12-10 08:53:43] PROCESS:agent-leak-app PID:7236 CPU:0.0% MEM:0.4% RSS:16MB THREADS:1 STAT:SN
[2026-12-10 08:53:46] PROCESS:agent-leak-app PID:7236 CPU:% MEM:% RSS:0MB THREADS: STAT:            <-- 측정 도중 프로세스 종료
[2026-12-10 08:53:50] PROCESS:agent-leak-app STATUS:NOT_RUNNING
```

`top -H` / `ps -L` 스냅샷(`runs/cpu_2_occ80a/snapshots.log`): 시스템 전체 100% idle, 누적 CPU 시간 0.29초, NI=10.

```
%Cpu(s):  0.0 us,  0.0 sy,  0.0 ni,100.0 id,  0.0 wa,  0.0 hi,  0.0 si,  0.0 st
  PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
 7236 agent     30  10   23368  16884   8564 S   0.0   0.4   0:00.29 agent-lea+
```

`/proc/7236/stat` 0.5초 간격 샘플링(`runs/cpu_2_occ80a_procstat.log`): 마지막 11초 동안(Load 34% → 52% 구간) utime이 17 → 29 tick(1 tick = 10ms) 증가했다.
**0.12초 / 11초 ≈ 1.1%** 이므로, 실제 CPU를 태우는 부하가 아니다.

### 2-4. 검증 실험 — 실제 CPU 부하를 걸어도 앱의 Load 값은 반응하지 않음 (`runs/cpu_6_stress_occ100/`)

`yes > /dev/null` 8개로 8 vCPU를 100% 점유한 상태에서 같은 시나리오(CPU_MAX_OCCUPY=100)를 실행했다(`scripts/cpu_metric_check.sh`).

```
=== burners started: 8 x 'yes'
Tasks:  13 total,   9 running,   4 sleeping,   0 stopped,   0 zombie
%Cpu(s): 25.0 us, 75.0 sy,  0.0 ni,  0.0 id,  0.0 wa,  0.0 hi,  0.0 si,  0.0 st     <-- 시스템 idle 0%
```

| 시점 | 평상시 (`cpu_1_occ100`) | 시스템 100% 부하 (`cpu_6_stress_occ100`) |
|---|---|---|
| 시작 | 5.00% | 5.00% |
| +3초 | 6.49% | 11.01% |
| +6초 | 10.09% | 13.54% |
| +9초 | 10.84% | 21.41% |
| 위반 시 | 55.73% (28.3초) | 54.40% (40.9초) |

시스템이 완전히 포화되어도 Load는 5%에서 시작해 비슷한 속도로 오르다가 50%를 넘을 때 종료됐다. **앱의 `Current Load`는 OS의 실제 CPU 사용률을 측정한 값이 아니라 CpuWorker가 내부에서 만들어 내는 부하 지표**라는 결론이다.
(위반까지의 단계 수는 실행마다 10~14회로 약간씩 다르다. 상승폭이 매번 무작위로 정해지는 것으로 보인다.)

## 3. Root Cause Analysis (원인 분석)

### 3-1. 근본 원인

1. **CpuWorker가 부하를 점진적으로 올리는 구조**다. 3초마다 Load를 약 0.2~10%p씩(무작위 폭으로) 올리고, 설정된 상한(`CPU_MAX_OCCUPY`)에 닿으면 쿨다운(감소)으로 전환한다.
   - 근거: CPU_MAX_OCCUPY=50 실행에서 `Peak reached (50.00%). Starting cooldown...` → `Cooldown complete (5.00%). Resuming load increase...` 가 반복된다.
2. **Watchdog은 Load가 50%를 넘으면 시스템 보호를 위해 프로세스를 SIGTERM으로 종료**한다.
   - 근거: 위반 시 Load가 50.27~59.82%로 모두 50% 초과다. 종료 코드는 모두 143(SIGTERM)이다.
3. 따라서 `CPU_MAX_OCCUPY > 50`이면 **상한(목표)이 안전 임계치보다 높게 잡힌 설정 오류**가 된다. 부하가 상한을 향해 오르다 반드시 50%를 먼저 넘고, Watchdog이 종료시킨다.
   이 종료는 프로그램 오류(크래시)가 아니라 **과점유 방지 정책에 따른 의도된 보호 조치**다.
   - 근거: `[CRITICAL]` 이외에 Traceback이나 예외 로그가 없다. 종료 방식도 정상 종료 요청인 SIGTERM이다(OOM의 SIGKILL과 다름).
4. 이 프로그램의 "CPU 과점유"는 **시뮬레이션된 내부 지표**다. 실제 OS CPU 사용률은 0~4%였고, 외부에서 CPU를 100% 포화시켜도 지표가 반응하지 않았다(2-3, 2-4).
   그래서 이 리포트의 "급상승 구간"은 **앱 로그의 Load 곡선**으로 식별했다. 시스템 전체가 아니라 이 프로세스의 지표라는 점은 OS 도구로 교차 확인했다.

### 3-2. 관련 OS 동작 원리 — CPU 과점유가 시스템 지연을 만드는 이유

- **CPU 스케줄링과 타임 슬라이스**: 리눅스 CFS(Completely Fair Scheduler)는 실행 가능한(Runnable) 스레드들이 CPU 시간을 가중치 비율로 나눠 쓰게 한다.
  어떤 프로세스가 바쁜 루프로 CPU를 계속 요구하면 런큐(run queue)가 길어진다. 그러면 다른 프로세스가 **CPU를 배정받기까지 기다리는 시간(스케줄링 지연)** 이 늘어난다.
  웹 서버라면 요청 처리 스레드가 늦게 깨어나 **응답 지연(latency)** 으로 이어진다.
- **지표로 보는 법**: `top`의 `%Cpu(s)`(us/sy/id), 프로세스별 `%CPU`, `load average`(런큐에서 기다리는 평균 작업 수)가 기준이다.
  `load average`가 코어 수를 넘으면 대기가 생긴다는 신호다. 2-4 실험에서 `yes` 8개를 돌렸을 때 `Tasks: 9 running`, `id 0.0`이 바로 그 상태다.
- **nice 값과 가중치**: 이 앱은 시작하자마자 스스로 `nice=10`으로 우선순위를 낮춘다(`[SafetyGuard] Process priority lowered (nice=10)`, `ps`의 NI=10, `top`의 PR=30).
  CFS에서 nice 0의 가중치는 1024, nice 10은 110이다. CPU 경쟁이 생기면 이 앱은 nice 0 프로세스 대비 약 1/9 비율만 받는다. **다른 서비스의 응답성을 지키려는 1차 방어선**이다.
- **Watchdog의 역할**: 일정 임계치를 넘는 과점유를 감지하면 프로세스를 끊어 **시스템 전체 지연을 막는 2차 방어선**이다.
  OS 레벨에서는 cgroup `cpu.max`(쿼터 기반 스로틀링), systemd `CPUQuota=`, 쿠버네티스 CPU limit이 비슷한 역할을 한다.
  다만 OS의 쿼터는 프로세스를 죽이지 않고 **느리게 만들고(throttle)**, 이 앱의 Watchdog은 **종료시킨다**는 차이가 있다.
- **SIGTERM(15) vs SIGKILL(9)**: SIGTERM은 프로세스가 핸들러를 등록해 정리 작업(커넥션 종료, 로그 플러시)을 할 수 있는 "정중한" 종료 요청이다.
  MemoryGuard(SIGKILL)와 달리 Watchdog은 SIGTERM을 쓴다. 다만 이 앱은 별도 핸들러가 없는 것으로 보인다. 기본 동작(즉시 종료)으로 끝나서 배너도 남지 않았다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치 내용

환경변수 파일(`~/.agent_env`)의 `CPU_MAX_OCCUPY`를 Watchdog 임계치 이하로 낮췄다. 다른 변수는 고정했다.

```bash
# Before
export CPU_MAX_OCCUPY=80
# After
export CPU_MAX_OCCUPY=50
```

### 4-2. Before & After 비교

| 지표 | Before: CPU_MAX_OCCUPY=80 (2회) | After: CPU_MAX_OCCUPY=50 (`cpu_5_occ50`) |
|---|---|---|
| 부트 판정 | `WARNING: Recommend Under 50%` | `OK` |
| Load 최고치 | 52.12% / 59.82% (임계치 초과) | **50.00%** (상한에서 정지) |
| 상한 도달 후 동작 | Watchdog 위반 → 종료 | `Peak reached (50.00%). Starting cooldown...` → 5%까지 감소 후 재상승 |
| `[CRITICAL]` 로그 | 1건 → 종료 | **0건** |
| 종료 코드 | 143 (SIGTERM) | — (관찰 종료 시점까지 생존) |
| 생존 시간 | **31.4초 / 31.3초** | **300초 이상** (하네스가 정지) |
| 부하 사이클 | — | 상승 → 50% → 쿨다운 → 5%, 약 60초 주기로 5회 반복 |

After 실행 로그(`runs/cpu_5_occ50/agent_app.log`):

```
2026-12-10 08:55:33,272 [INFO] [CpuWorker] Current Load: 48.68%
2026-12-10 08:55:35,393 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-10 08:55:36,407 [INFO] [CpuWorker] Current Load: 50.00%
2026-12-10 08:55:39,538 [INFO] [CpuWorker] Current Load: 47.71%
   ...
2026-12-10 08:56:12,948 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
2026-12-10 08:56:41,098 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-10 08:57:09,274 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
```

```
Load
 50% ┤ ─ ─ ─ ─/\─ ─ ─ ─ ─ ─/\─ ─ ─ ─ ─ ─/\─ ─ ─ ─   Watchdog 임계치 (넘지 않음)
     │       /  \         /  \         /  \
     │      /    \       /    \       /    \
  5% ┤_____/      \_____/      \_____/      \___    CPU_MAX_OCCUPY=50 : 300초 이상 생존
     └────────────────────────────────────────────▶ t
 80 ─────────/X SIGTERM (31초)                       CPU_MAX_OCCUPY=80
```

### 4-3. 결론과 근본 해결을 위한 제안

- **임시 조치의 효과**: `CPU_MAX_OCCUPY`를 80 → 50으로 낮추자 Watchdog 종료가 사라졌다. 생존 시간은 **약 31초 → 300초 이상**으로 늘었다.
  60/80/100 모두 종료되고 50만 생존했으므로, 안전한 설정 범위는 **CPU_MAX_OCCUPY ≤ 50**이다.
- **근본 해결 제안**
  1. **설정 검증 강화**: 부트 시퀀스는 `CPU_MAX_OCCUPY` 범위로 10~100을 허용하지만 Watchdog은 50에서 끊는다. 이 불일치가 설정 실수를 장애로 만든다.
     부트 단계에서 `CPU_MAX_OCCUPY > Watchdog 임계치`를 `[FAIL]`로 막거나, 상한을 임계치 이하로 자동 보정해야 한다.
  2. **종료 대신 스로틀링**: 임계치에 가까워지면 CpuWorker가 스스로 속도를 줄이는(백프레셔) 방식이 낫다.
     OS 레벨 cgroup `cpu.max` / systemd `CPUQuota=`로 상한을 강제하면 서비스 중단 없이 과점유를 막을 수 있다.
  3. **SIGTERM 핸들러 등록**: 종료가 불가피하면 `signal.signal(SIGTERM, handler)`로 종료 사유 배너, 진행 중 작업, 소켓을 정리한 뒤 종료해야 한다. 운영자가 원인을 바로 알 수 있다.
  4. **관제 지표 일치**: Watchdog 판단 기준을 OS가 측정한 프로세스 CPU 시간(`/proc/<pid>/stat`의 utime+stime 증가율, `psutil.Process().cpu_percent()`)과 맞춰야 한다.
     그래야 monitor.sh 같은 외부 관제 도구와 앱 내부 판단이 같은 숫자를 보게 된다.
