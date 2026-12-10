# [Bug] Deadlock - 멀티스레드 모드에서 두 워커가 서로의 락을 기다리며 프로세스가 무응답(Hang) 상태로 정지

| 항목 | 내용 |
|---|---|
| Labels | `bug`, `concurrency`, `deadlock`, `severity: critical` |
| 대상 | `agent-leak-app` (arm64, PyInstaller 패키징 Python 앱) |
| 환경 | Docker `ubuntu:24.04` (aarch64), 8 vCPU / 3.9 GiB, 실행 계정 `agent`(uid 1001) |
| 재현 조건 | `MULTI_THREAD_ENABLE=true` (MEMORY_LIMIT=512, CPU_MAX_OCCUPY=50) |
| 재현율 | 100% (사전 탐색 2회 + 본 실험 2회, 모두 같은 지점에서 정지) |
| 원본 로그 | `runs/dl_1_mt_true/`, `runs/dl_3_probe/probe.log`, `runs/dl_2_mt_false/`(비교군) |

---

## 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 기동 후 **약 9초 만에 모든 동작을 멈춘다.** 그런데 **프로세스는 종료되지 않고 PID가 계속 살아 있다.**
  CPU 0%, 메모리 변화 없음, 로그 기록 없음 상태가 관찰 종료(약 2분)까지 이어졌다.
- **언제**: 두 워커 스레드가 각각 자원 하나씩 락을 잡은 뒤, 상대가 가진 자원을 요청하는 순간 이후로 로그가 끊긴다.
- **어떤 조건에서**: `MULTI_THREAD_ENABLE=true`일 때. 부트 화면에 이미 경고가 나왔다.
  ```
   [ THREAD ] Concurrency: True 		[ WARNING ]
   >>> SYSTEM WARNING: POTENTIAL DEADLOCK IN CONCURRENT MODE.
  ```
- **왜 위험한가**: OOM·CPU 케이스와 달리 **프로세스가 죽지 않아 크래시 알림이 없다.** 게다가 **포트 15034는 여전히 LISTEN 상태**라서 "프로세스 존재" 또는 "포트 열림"만 보는 헬스 체크로는 정상으로 보인다.
  실제로는 아무 작업도 처리하지 못하는 **조용한 장애(Silent Hang)** 다.

## 2. Evidence & Logs (증거 자료)

### 2-1. PID 존재 증거 — `ps -ef | grep agent-leak-app`, `pstree` (`runs/dl_3_probe/probe.log`)

정지 후 30초 간격으로 두 번 측정했다. 두 번 모두 프로세스가 살아 있다.

```
===== 2026-12-10 09:04:43  (worker PID=12219, parent PID=12217)
--- ps -ef | grep agent-leak-app
agent    12217 12208  0 09:04 ?        00:00:00 /opt/app/agent-leak-app-arm64     <-- PyInstaller 부트로더
agent    12219 12217  0 09:04 ?        00:00:00 /opt/app/agent-leak-app-arm64     <-- 실제 Python 워커
--- pstree -p 12217
agent-leak-app-(12217)---agent-leak-app-(12219)-+-{agent-leak-app-}(12220)
                                                `-{agent-leak-app-}(12221)
```

워커 프로세스 12219는 메인 스레드와 워커 스레드 2개(12220, 12221), **총 3개 스레드**로 구성된다.

### 2-2. CPU/MEM 정체 증거 — `ps -L`, `top -H`, monitor.sh

**`ps -L` — 3개 스레드 모두 `futex_wait_queue`에서 잠든 상태(S)** (`runs/dl_3_probe/probe.log`)

```
  PID   LWP STAT %CPU   RSS WCHAN                      TIME COMMAND
12219 12219 SNl   0.0 16760 futex_wait_queue       00:00:00 agent-leak-app-     <-- 메인 스레드
12219 12220 SNl   0.0 16760 futex_wait_queue       00:00:00 agent-leak-app-     <-- Worker-Thread-1
12219 12221 SNl   0.0 16760 futex_wait_queue       00:00:00 agent-leak-app-     <-- Worker-Thread-2
```

**`top -H` — 약 2분 동안 스레드별 CPU 누적 시간(TIME+)이 한 틱도 늘지 않음** (`runs/dl_1_mt_true/snapshots.log`)

```
top - 09:00:21 up 31 min,  0 user,  load average: 0.85, 0.63, 0.37
Threads:   3 total,   0 running,   3 sleeping,   0 stopped,   0 zombie
  PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
10379 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.03 agent-lea+
10430 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.00 agent-lea+
10431 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.00 agent-lea+

top - 09:02:10 up 33 min,  0 user,  load average: 1.02, 0.80, 0.46          <-- 1분 49초 후
Threads:   3 total,   0 running,   3 sleeping,   0 stopped,   0 zombie
  PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
10379 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.03 agent-lea+    <-- 동일
10430 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.00 agent-lea+    <-- 동일
10431 agent     30  10  169928  16748   8556 S   0.0   0.4   0:00.00 agent-lea+    <-- 동일
```

**monitor.sh — 35회 측정 내내 같은 값** (`runs/dl_1_mt_true/monitor.log`)

```
[2026-12-10 09:00:17] PROCESS:agent-leak-app PID:10379 CPU:0.0% MEM:0.4% RSS:16MB VSZ:165MB THREADS:3 STAT:SNl
[2026-12-10 09:00:20] PROCESS:agent-leak-app PID:10379 CPU:0.0% MEM:0.4% RSS:16MB VSZ:165MB THREADS:3 STAT:SNl
   ... (09:00:17 ~ 09:02:07, 35개 샘플 전부 CPU:0.0% RSS:16MB VSZ:165MB THREADS:3 STAT:SNl)
[2026-12-10 09:02:12] PROCESS:agent-leak-app STATUS:NOT_RUNNING          <-- 하네스가 120초 후 SIGTERM으로 정지
```

**`/proc/<pid>/task/*/status` — 30초 동안 컨텍스트 스위치 횟수 변화 0** (`runs/dl_3_probe/probe.log`)

| TID | 역할 | 상태 | WCHAN | voluntary_ctxt_switches 09:04:43 | 09:05:13 (+30초) |
|---|---|---|---|---|---|
| 12219 | 메인 | S (sleeping) | futex_wait_queue | 204 | **204** |
| 12220 | Worker-Thread-1 | S (sleeping) | futex_wait_queue | 27 | **27** |
| 12221 | Worker-Thread-2 | S (sleeping) | futex_wait_queue | 31 | **31** |
| (프로세스) | utime+stime | | | 3 tick | **3 tick** |
| (로그 파일) | `agent_app.log` | | | 1517 bytes | **1517 bytes** (mtime 09:04:37) |

voluntary context switch는 스레드가 스스로 잠들 때마다 1씩 늘어난다. 30초 동안 한 번도 늘지 않았다는 것은 **세 스레드가 그동안 한 번도 깨어나지 않았다**는 뜻이다.
`time.sleep()`으로 쉬는 스레드라면 주기적으로 깨어나므로 이 값이 계속 증가한다.

**포트는 여전히 열려 있음**

```
State  Recv-Q Send-Q Local Address:Port  Peer Address:PortProcess
LISTEN 0      1            0.0.0.0:15034      0.0.0.0:*    users:(("agent-leak-app-",pid=12219,fd=4))
```

### 2-3. 마지막 로그 지점 (`runs/dl_1_mt_true/agent_app.log`, 전체 15줄)

```
2026-12-10 09:00:09,652 [INFO] Agent listening at port 15034
2026-12-10 09:00:11,664 [WARNING] [AgentWorker] Initializing concurrent transaction processors...
2026-12-10 09:00:11,666 [WARNING] [System] CAUTION: Strict resource locking is enabled.
2026-12-10 09:00:16,697 [INFO] [Worker-Thread-1] Process Started. Attempting to lock [Shared_Memory_A]...
2026-12-10 09:00:16,698 [INFO] [AgentWorker][Worker-Thread-2] Process Started. Attempting to lock [Socket_Pool_B]...
2026-12-10 09:00:16,699 [INFO] [AgentWorker] Waiting for worker threads to complete transactions...
2026-12-10 09:00:16,699 [INFO] [AgentWorker][Worker-Thread-1] LOCK ACQUIRED: [Shared_Memory_A]. (Holding...)
2026-12-10 09:00:16,700 [INFO] [AgentWorker][Worker-Thread-2] LOCK ACQUIRED: [Socket_Pool_B]. (Holding...)
2026-12-10 09:00:16,701 [INFO] [AgentWorker][Worker-Thread-1] Processing critical data in Memory A...
2026-12-10 09:00:16,701 [INFO] [AgentWorker][Worker-Thread-2] Establishing network connections in Pool B...
2026-12-10 09:00:18,718 [INFO] [AgentWorker][Worker-Thread-2] Need resource [Shared_Memory_A] to write logs.
2026-12-10 09:00:18,718 [INFO] [AgentWorker][Worker-Thread-1] Need resource [Socket_Pool_B] to finish job.
2026-12-10 09:00:18,719 [INFO] [AgentWorker][Worker-Thread-2] WAITING for [Shared_Memory_A]... (Status: BLOCKED)
2026-12-10 09:00:18,719 [INFO] [AgentWorker][Worker-Thread-1] WAITING for [Socket_Pool_B]... (Status: BLOCKED)
                                                         <-- 이후 하네스가 SIGTERM으로 정지시킨 09:02:09경까지 약 110초 동안 로그 0줄
```

## 3. Root Cause Analysis (원인 분석)

### 3-1. 로그로 재구성한 타임라인

| 시각 | Worker-Thread-1 | Worker-Thread-2 | 메인 스레드 |
|---|---|---|---|
| 09:00:16.699 | `Shared_Memory_A` **획득** (Holding) | | 워커 완료 대기 시작 (`Waiting for worker threads...`) |
| 09:00:16.700 | | `Socket_Pool_B` **획득** (Holding) | |
| 09:00:16.70x | Memory A 처리 중 (약 2초) | Pool B 연결 중 (약 2초) | |
| 09:00:18.718 | `Socket_Pool_B` 필요 | `Shared_Memory_A` 필요 | |
| 09:00:18.719 | **B를 기다리며 BLOCKED** (A는 계속 보유) | **A를 기다리며 BLOCKED** (B는 계속 보유) | 계속 대기 |
| 이후 | 영원히 대기 | 영원히 대기 | 영원히 대기 |

### 3-2. 순환 대기 그래프 (Resource Allocation Graph)

```
          보유(Holding)                       요청(WAITING)
 [Shared_Memory_A] ───────▶ Worker-Thread-1 ───────▶ [Socket_Pool_B]
         ▲                                                   │
         │ 요청(WAITING)                          보유(Holding)│
         │                                                   ▼
         └──────────────────── Worker-Thread-2 ◀─────────────┘

 Thread-1 → B(Thread-2 소유) → Thread-2 → A(Thread-1 소유) → Thread-1   ⇒ 사이클 = 교착상태
 메인 스레드 → join(Thread-1, Thread-2) : 끝나지 않는 워커를 기다리므로 함께 정지
```

### 3-3. 교착상태 4대 조건이 모두 성립함을 로그로 확인

| 조건 | 의미 | 이 장애의 근거 |
|---|---|---|
| **상호 배제** (Mutual Exclusion) | 자원을 한 번에 한 스레드만 쓸 수 있다 | `CAUTION: Strict resource locking is enabled.`, `LOCK ACQUIRED ... (Holding...)` — 배타적 락 |
| **점유 대기** (Hold and Wait) | 자원을 가진 채 다른 자원을 기다린다 | Thread-1은 A를 **보유한 채** `Need resource [Socket_Pool_B]` → `WAITING`. Thread-2도 B를 보유한 채 A를 기다림 |
| **비선점** (No Preemption) | 다른 스레드가 가진 락을 강제로 뺏을 수 없다 | 두 스레드 모두 락을 놓는 로그가 없다. 약 2분 동안 타임아웃/재시도 로그도 없다. 락 획득을 **타임아웃 없이 무한 대기**한다 |
| **순환 대기** (Circular Wait) | 대기 관계가 원(cycle)을 이룬다 | Thread-1 → B(Thread-2 소유), Thread-2 → A(Thread-1 소유). **락 획득 순서가 서로 반대**(1: A→B, 2: B→A) |

네 조건이 동시에 성립하므로 외부 개입 없이는 절대 풀리지 않는다.
이는 **식사하는 철학자 문제**에서 모든 철학자가 왼쪽 포크를 든 채 오른쪽 포크를 기다리며 굶는 상황과 같은 구조다. 여기서는 철학자 2명, 포크 2개다.

### 3-4. 관련 OS 동작 원리 — 왜 "CPU 0%로 조용히" 멈추는가

- **락 대기는 바쁜 대기(spin)가 아니라 잠든 대기(block)다.** Python `threading.Lock`은 내부적으로 pthread mutex/세마포어를 쓴다.
  락이 이미 잡혀 있으면 리눅스 **futex(fast userspace mutex)** 시스템 콜로 커널 대기 큐에 들어가 잠든다(`WCHAN=futex_wait_queue`, 상태 `S`).
  락 소유자가 락을 풀며 `FUTEX_WAKE`를 호출해야만 깨어나는데, 소유자 역시 잠들어 있으므로 **아무도 깨워 주지 않는다.**
- 잠든 스레드는 스케줄러의 런큐에 올라가지 않는다. 그래서 **CPU 사용률 0%, CPU 시간·컨텍스트 스위치 횟수 정지, 메모리 할당 없음, 로그 출력 없음**이 함께 나타난다.
  CPU 100%로 도는 무한 루프(livelock/spin)와 구별되는 데드락의 전형적 지문이다.
- **`futex_wait` 하나만으로는 데드락의 증거가 되지 않는다.** 정상 실행(MULTI_THREAD_ENABLE=false)에서도 메인 스레드는 `join()` 때문에 `futex_wait_queue`에 있다(4-2 참고).
  데드락의 판단 근거는 **"모든 작업 스레드가 락 대기 중 + 시간이 지나도 진행 지표(CPU 시간, ctxt switch, 로그)가 전혀 변하지 않음 + 마지막 로그가 서로 상대 자원을 기다림"** 의 조합이다.
- **프로세스는 살아 있고 커널 입장에서는 정상**이다. 커널은 "락을 기다리는 스레드"와 "데이터를 기다리는 스레드"를 구분하지 않는다. 그래서 OOM Killer나 Watchdog 같은 자동 보호 장치도 동작하지 않는다.
  이번 실험에서는 `kill -TERM <PID>`로 정상 종료됐다(종료 코드 143). 상태가 `S`(interruptible sleep)라서 시그널로 깨울 수 있기 때문이다. `D` 상태(uninterruptible)였다면 SIGKILL조차 즉시 듣지 않았을 것이다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치 내용

환경변수 파일(`~/.agent_env`)의 `MULTI_THREAD_ENABLE`을 끄고 재실행했다. 다른 변수는 고정했다.

```bash
# Before
export MULTI_THREAD_ENABLE=true
# After
export MULTI_THREAD_ENABLE=false
```

### 4-2. Before & After 비교 (각 120초 관찰)

| 지표 | Before: `true` (`dl_1_mt_true`) | After: `false` (`dl_2_mt_false`) |
|---|---|---|
| 부트 판정 | `Concurrency: True [ WARNING ]`, `POTENTIAL DEADLOCK IN CONCURRENT MODE` | `Concurrency: False [ OK ]` |
| 선택된 시나리오 | 동시 트랜잭션 처리 (`Strict resource locking`) | `Scenario Selected: [Healthy System Monitoring]` |
| 로그 줄 수 (120초) | **15줄** (기동 9초 후 정지) | **106줄** (종료 직전까지 계속 기록) |
| 마지막 로그 | `09:00:18` `WAITING for [Socket_Pool_B]... (Status: BLOCKED)` | `09:04:16` `[MemoryWorker] Current Heap: 450MB` (정지 2초 전) |
| 프로세스 상태 | 살아 있음 (PID 존재) | 살아 있음 (PID 존재) |
| 스레드 상태 | 3개 모두 `futex_wait_queue` | 메인 `futex_wait_queue`(join 대기), 워커 2개 `do_select`(sleep 후 주기적으로 깨어남) |
| 스레드 CPU 누적 시간 | 0:00.03 / 0:00.00 / 0:00.00 → **변화 없음** | 0:00.02 / 0:00.03 / 0:00.03 → **0:00.04 / 0:00.57 / 0:01.09** |
| monitor.sh CPU | 35회 모두 0.0% | 0~6% 사이에서 변동 |
| RSS | 16MB 고정 | 16MB ~ 516MB 증감 (MemoryWorker 동작) |
| 결론 | **교착상태 (무응답)** | **정상 동작** |

After 실행의 스레드 스냅샷(`runs/dl_2_mt_false/snapshots.log`): 워커 스레드는 `do_select`(sleep)에서 주기적으로 깨어나 일한다.

```
  PID   LWP STAT  NI %CPU   RSS WCHAN                      TIME COMMAND
11298 11298 SNl   10  0.0 452268 futex_wait_queue      00:00:00 agent-leak-app-    <-- 메인: 워커 join 대기 (정상)
11298 11327 SNl   10  0.5 452268 do_select             00:00:00 agent-leak-app-    <-- 워커: 작업 중
11298 11328 SNl   10  1.0 452268 do_select             00:00:00 agent-leak-app-    <-- 워커: 작업 중
```

After 실행 로그 발췌(`runs/dl_2_mt_false/agent_app.log`):

```
2026-12-10 09:02:18,178 [INFO] >>> Scenario Selected: [Healthy System Monitoring]
2026-12-10 09:02:18,180 [INFO] [Scheduler] Task Scheduler Initialized.
2026-12-10 09:02:19,001 [INFO] [Scheduler] All tasks completed.
   ... (MemoryWorker / CpuWorker 로그가 3초 간격으로 계속 기록)
2026-12-10 09:04:14,941 [INFO] [CpuWorker] Current Load: 23.53%
2026-12-10 09:04:16,376 [INFO] [MemoryWorker] Current Heap: 450MB
```

### 4-3. 결론과 근본 해결을 위한 제안

- **임시 조치의 효과**: `MULTI_THREAD_ENABLE=false`로 동시 락 경쟁 경로 자체를 타지 않게 하자 교착상태가 사라졌다(Before: 9초 후 영구 정지 → After: 120초 동안 정상 로그 기록).
  다만 이는 **동시성을 포기하고 문제 경로를 우회**한 것이다. 멀티스레드 처리량이 필요해지면 같은 장애가 재발한다.
- **근본 해결 제안** — 4대 조건 중 하나만 깨도 교착상태는 발생하지 않는다.
  1. **순환 대기 제거 (가장 권장)**: 모든 스레드가 **같은 전역 순서**로 락을 획득하게 한다. 예: 항상 `Shared_Memory_A` → `Socket_Pool_B`.
     Thread-2도 A를 먼저 잡게 하면 사이클이 생길 수 없다.
  2. **비선점 조건 완화**: `lock.acquire(timeout=5)`로 대기 시간을 제한한다. 실패하면 보유한 락을 **모두 반납**하고 백오프 후 재시도한다.
  3. **점유 대기 제거**: 필요한 자원을 한 번에 원자적으로 획득하게 한다(두 자원을 감싸는 상위 락 하나). 또는 다음 락이 필요하기 전에 현재 락을 먼저 해제하도록 임계 구역을 쪼갠다.
  4. **관제 보강**: 프로세스 존재/포트 확인만 하는 헬스 체크는 이 장애를 못 잡는다. 다음 같은 **진행 기반(liveness) 체크**를 추가해야 한다.
     - 앱 로그 mtime이 N초 이상 갱신되지 않으면 경보
     - `/proc/<pid>/task/*/status`의 `voluntary_ctxt_switches`가 N초간 변하지 않으면 경보
     - 실제 요청을 보내 응답 시간을 측정
     - 진단에는 `py-spy dump --pid <PID>`(Python 스택 덤프)나 `faulthandler.dump_traceback_later()`가 어느 줄에서 어떤 락을 기다리는지 보여 준다.
