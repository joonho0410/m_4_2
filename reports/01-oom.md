# [Bug] OOM Crash - 힙 메모리 누수로 MEMORY_LIMIT 도달 시 MemoryGuard가 프로세스를 SIGKILL로 자체 종료

| 항목 | 내용 |
|---|---|
| Labels | `bug`, `memory-leak`, `severity: critical` |
| 대상 | `agent-leak-app` (arm64, PyInstaller 패키징 Python 앱) |
| 환경 | Docker `ubuntu:24.04` (aarch64), 8 vCPU / 3.9 GiB, 실행 계정 `agent`(uid 1001) |
| 재현 조건 | `MEMORY_LIMIT=256` (CPU_MAX_OCCUPY=50, MULTI_THREAD_ENABLE=false) |
| 재현율 | 100% (로그를 보존한 실행: 256MB 1회, 128MB 1회. 사전 탐색에서도 256MB로 2회 동일 재현) |
| 원본 로그 | `runs/oom_0_mem128/`, `runs/oom_1_mem256/`, `runs/oom_2_mem300/`, `runs/oom_3_mem400/`, `runs/oom_4_mem512/` |

---

## 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 기동된 지 **약 34초** 뒤 아무 응답 없이 사라진다. 종료 코드는 **137(=128+9, SIGKILL)** 이다.
- **언제**: 부트 체크 6단계를 모두 통과하고 `[MemoryWorker]`가 동작하기 시작한 직후부터 메모리가 계속 늘어난다. 힙이 `MEMORY_LIMIT`을 넘는 순간 종료된다.
- **어떤 조건에서**: `MEMORY_LIMIT`이 256MB 이하일 때(부트 화면에 `[ WARNING: Recommend Over 256MB ]` 표시). 다른 환경변수는 정상값으로 두었다.
- **어떻게 관측되었나**: monitor.sh에서 물리 메모리(RSS)가 **3초마다 25MB씩 선형 증가**했다. 그러는 동안 CPU는 0~2%로 조용했다. 종료 직전 마지막 로그는 `[CRITICAL] [MemoryGuard] ... Self-terminating process` 였다.
- **영향**: 서비스(포트 15034)가 예고 없이 중단된다. SIGKILL이라 종료 처리(graceful shutdown)도 일어나지 않는다. 앱에서 종료 원인을 알 수 있는 단서는 로그 2줄뿐이다.

## 2. Evidence & Logs (증거 자료)

### 2-1. monitor.sh 관제 로그 — 메모리 선형 상승 → 프로세스 소멸 (`runs/oom_1_mem256/monitor.log`)

```
[2026-12-10 08:36:40] PROCESS:agent-leak-app PID:30 CPU:1.0% MEM:1.1% RSS:41MB  VSZ:46MB  THREADS:1 STAT:SN
[2026-12-10 08:36:43] PROCESS:agent-leak-app PID:30 CPU:1.0% MEM:1.7% RSS:66MB  VSZ:71MB  THREADS:1 STAT:SN
[2026-12-10 08:36:47] PROCESS:agent-leak-app PID:30 CPU:2.0% MEM:2.3% RSS:91MB  VSZ:96MB  THREADS:1 STAT:SN
[2026-12-10 08:36:50] PROCESS:agent-leak-app PID:30 CPU:1.0% MEM:3.0% RSS:116MB VSZ:121MB THREADS:1 STAT:SN
[2026-12-10 08:36:53] PROCESS:agent-leak-app PID:30 CPU:2.0% MEM:3.6% RSS:141MB VSZ:146MB THREADS:1 STAT:SN
[2026-12-10 08:36:56] PROCESS:agent-leak-app PID:30 CPU:0.0% MEM:4.2% RSS:166MB VSZ:171MB THREADS:1 STAT:SN
[2026-12-10 08:37:00] PROCESS:agent-leak-app PID:30 CPU:0.0% MEM:4.9% RSS:191MB VSZ:196MB THREADS:1 STAT:SN
[2026-12-10 08:37:03] PROCESS:agent-leak-app PID:30 CPU:0.0% MEM:5.5% RSS:216MB VSZ:221MB THREADS:1 STAT:SN
[2026-12-10 08:37:06] PROCESS:agent-leak-app PID:30 CPU:0.0% MEM:6.2% RSS:241MB VSZ:246MB THREADS:1 STAT:SN
[2026-12-10 08:37:09] PROCESS:agent-leak-app PID:30 CPU:0.0% MEM:6.8% RSS:266MB VSZ:271MB THREADS:1 STAT:SN
[2026-12-10 08:37:13] PROCESS:agent-leak-app STATUS:NOT_RUNNING          <-- 프로세스 소멸
```

```
RSS(MB)  0        50       100      150      200      250   256(LIMIT)
08:36:40 ████████                                              41
08:36:47 ██████████████████                                    91
08:36:53 ████████████████████████████                         141
08:37:00 ██████████████████████████████████████               191
08:37:06 ████████████████████████████████████████████████     241
08:37:09 █████████████████████████████████████████████████████ 266 → 08:37:11 SIGKILL
```

- 증가율: **약 25MB / 3초 ≈ 8.3MB/s**. 기울기가 일정한 직선형이다.
- `MEM%`는 컨테이너 VM 전체 메모리(3.9GiB) 대비 비율이라 1.1% → 6.8%로 작게 보인다. 판단 기준으로는 절댓값인 **RSS**를 썼다.
- `VSZ ≈ RSS + 5MB`: 가상 주소 공간만 예약한 것이 아니라 **실제로 물리 페이지를 사용(touch)한 메모리**가 늘었다는 뜻이다.
- 같은 시간 CPU는 0~2%, 스레드는 1개였다. CPU 연산 때문이 아니라 **할당만 계속 쌓이는 패턴**이다.

### 2-2. 프로그램 실행 로그 — 종료 직전 핵심 구간 (`runs/oom_1_mem256/agent_app.log`)

```
2026-12-10 08:36:39,632 [INFO] [SafetyGuard] Process priority lowered (nice=10).
2026-12-10 08:36:39,633 [INFO] Agent listening at port 15034
2026-12-10 08:36:41,660 [INFO] [MemoryWorker] Current Heap: 25MB
2026-12-10 08:36:44,696 [INFO] [MemoryWorker] Current Heap: 50MB
   ... (3초마다 +25MB)
2026-12-10 08:37:08,932 [INFO] [MemoryWorker] Current Heap: 250MB
2026-12-10 08:37:11,958 [INFO] [MemoryWorker] Current Heap: 275MB
2026-12-10 08:37:11,959 [CRITICAL] [MemoryGuard] Memory limit exceeded (275MB >= 256MB) / (Recommend Over 256MB)
2026-12-10 08:37:11,960 [CRITICAL] [MemoryGuard] Self-terminating process 30 to prevent system instability.
```

부트 단계 콘솔 출력(`runs/oom_1_mem256/app.out`)에서 이미 위험 신호가 나와 있었다.

```
[6/6] Verifying Mission Environment       [OK]
   ... MEMORY_LIMIT=256MB, CPU_MAX_OCCUPY=50%, MULTI_THREAD_ENABLE=False
 [ MEMORY ] Limit: 256MB 		[ WARNING: Recommend Over 256MB ]
```

실행 결과(`runs/oom_1_mem256/result.txt`):

```
START: 2026-12-10 08:36:39
END:   2026-12-10 08:37:16
EXIT_CODE: 137 (signal 9: KILL)
SURVIVAL_SECONDS: 34.0
```

> 참고: 과제 예시의 `>>> [SYSTEM] SELF-TERMINATED ... <<<` 배너는 이 환경에서 출력되지 않았다. `PYTHONUNBUFFERED=1`로 실행해 콘솔 출력이 버퍼에 남아 유실될 가능성은 없앴다.
> 그러니 마지막 2줄 `[CRITICAL]` 로그를 남긴 직후 SIGKILL을 받았다고 본다. SIGKILL은 프로세스가 가로채거나(catch) 처리할 수 없으므로 종료 배너를 찍을 틈이 없다.

### 2-3. 시스템 도구 출력 (`runs/oom_1_mem256/snapshots.log`)

`ps -ef` — PyInstaller 부트로더(부모 28)와 실제 Python 워커(자식 30)를 확인했다. 메모리는 **자식 PID 30**에서 증가한다.

```
agent       28    21  0 08:36 ?   00:00:00 /opt/app/agent-leak-app-arm64     <-- 부트로더
agent       30    28  0 08:36 ?   00:00:00 /opt/app/agent-leak-app-arm64     <-- 실제 워커
```

`ps -L` / `top -H` — 10초 간격 스냅샷. 스레드 1개, `S`(sleep) 상태, NI=10이다. **RES**와 **시스템 used 메모리**가 같은 폭으로 늘었다.

| 시각 | ps RSS (KB) | top RES | top %MEM | 시스템 `MiB Mem used` | 시스템 `free` |
|---|---|---|---|---|---|
| 08:36:40 | 16,760 | 16,760 | 0.4 | 505.3 | 3069.0 |
| 08:36:51 | 119,248 | 119,248 | 3.0 | 605.8 | 2968.5 |
| 08:37:01 | 196,060 | 196,060 | 4.9 | 688.6 | 2885.7 |
| 08:37:11 | 272,872 | 272,872 | 6.8 | 763.0 | 2811.3 |

```
  PID  PPID   LWP STAT  NI %CPU   RSS WCHAN                      TIME COMMAND
   30    28    30 SN    10  0.5 272872 do_select             00:00:00 agent-leak-app-
  PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
   30 agent     30  10  278384 272872   8568 S   0.0   6.8   0:00.16 agent-lea+
```

- 30초 동안 프로세스 RES는 +256MB, 시스템 `used`는 +258MB 늘었다. **시스템 메모리 증가분이 거의 전부 이 프로세스에서 나왔다.**
- 누적 CPU 시간(`TIME+`)은 0.16초에 불과하다. 계산은 거의 하지 않고 메모리만 잡고 있다.

## 3. Root Cause Analysis (원인 분석)

### 3-1. 근본 원인: MemoryWorker의 힙 메모리 누수

1. `[MemoryWorker]`는 약 3초마다 25MB를 새로 할당한다. 할당한 객체의 참조를 놓지 않기 때문에, Python GC(참조 카운트 기반)가 회수할 대상이 되지 못한다.
   - 근거: `Current Heap` 로그 값이 줄지 않고 단조 증가한다. RSS도 같은 폭(25MB)으로 계속 오른다.
2. 이렇게 할당된 메모리는 실제로 쓰인(touch) 페이지라서 커널이 물리 프레임을 배정한다. RSS(Resident Set Size)가 늘어나는 이유다.
   - 근거: VSZ와 RSS가 거의 같은 값으로 함께 증가한다. 예약만 하고 쓰지 않은 가상 메모리였다면 VSZ만 커졌을 것이다.
3. 힙이 `MEMORY_LIMIT`을 넘으면 앱 내부 보호 정책 `MemoryGuard`가 **자기 자신에게 SIGKILL**을 보낸다.
   - 근거: 로그 `Self-terminating process 30`의 PID가 `ps`로 본 워커 PID(30)와 같다. 종료 코드 137 = 128 + 9(SIGKILL)이다.
4. MemoryGuard는 할당이 **끝난 뒤** 검사한다. 그래서 한도를 한 단위(25MB) 넘긴 뒤에야 감지한다(`275MB >= 256MB`). 실제 최대 사용량은 `MEMORY_LIMIT + 할당 1회분`까지 올라갈 수 있다.

즉 이 종료는 **"크래시"가 아니라 의도된 보호 조치**이다. 진짜 결함은 **해제되지 않는 메모리(누수)** 다. MEMORY_LIMIT은 누수가 얼마나 쌓였을 때 죽을지, 그 시점만 정한다.

### 3-2. 관련 OS 동작 원리

- **프로세스 메모리 구조**: 프로세스의 가상 주소 공간은 Text(코드) / Data·BSS / **Heap**(동적 할당, 위로 자람) / mmap 영역 / Stack으로 나뉜다.
  Python 객체는 힙에 할당된다. 큰 버퍼(glibc 기준 128KB 이상)는 `mmap`으로 별도 영역에 잡힌다. 어느 쪽이든 **참조가 남아 있으면 해제되지 않는다.**
- **가상 메모리와 RSS**: `malloc`/`mmap`은 가상 주소만 예약하고, 실제 물리 프레임은 페이지에 처음 쓸 때(page fault) 배정된다(demand paging).
  RSS가 VSZ를 따라 같이 오른다는 것은 할당 즉시 데이터를 채우고 있다는 뜻이다.
- **누수가 시스템 전체에 미치는 영향**: 여유 메모리(free/available)가 줄면 커널은 먼저 page cache를 회수하고, 그다음 swap-out을 한다.
  이 과정에서 **같은 호스트의 다른 프로세스까지 느려진다**(디스크 I/O 증가, 스래싱).
  그래도 메모리가 부족하면 커널의 **OOM Killer**가 `oom_score`가 가장 높은 프로세스(대개 메모리를 가장 많이 쓰는 프로세스)를 SIGKILL로 강제 종료한다.
  이번 실험의 증가율(8.3MB/s)이면 가드가 없을 때 이 VM(가용 약 3.2GB)의 여유 메모리를 **약 6~7분 안에 소진**한다.
- **MemoryGuard의 의미**: 커널 OOM Killer가 개입하기 전에 앱이 **스스로 먼저 죽어서** 피해를 자기 프로세스로 한정하는 장치다.
  cgroup memory limit(`docker run --memory`)이나 systemd `MemoryMax=`와 같은 역할을 앱 레벨에서 한다고 볼 수 있다.
- **SIGKILL(9)의 특성**: 핸들러로 잡거나 무시할 수 없다. 그래서 `finally`, `atexit`, 소켓 정리, 마지막 로그 플러시가 하나도 실행되지 않는다.
  관측된 종료 코드 137은 셸 관례상 128 + 시그널 번호다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치 내용

환경변수 파일(`~/.agent_env`, `.bash_profile`에서 `source`)의 `MEMORY_LIMIT`을 바꿔 가며 재실행했다. 다른 변수는 고정했다.

```bash
# Before
export MEMORY_LIMIT=256
# After
export MEMORY_LIMIT=512     # 300, 400도 함께 검증
```

### 4-2. Before & After 비교

| 실행 | MEMORY_LIMIT | 부트 판정 | 결과 | 종료 코드 | 생존 시간 | 최대 RSS |
|---|---|---|---|---|---|---|
| ① | 128MB | WARNING | MemoryGuard 자체 종료 (`150MB >= 128MB`) | 137 (SIGKILL) | **17.5초** | 141MB |
| ② **Before** | **256MB** | WARNING | MemoryGuard 자체 종료 (`275MB >= 256MB`) | 137 (SIGKILL) | **34.0초** | 266MB |
| ③ | 300MB | OK | 한도 도달 시 캐시 정리 후 계속 동작 (7회 반복) | — (관찰 종료) | **300초 이상** | 291MB |
| ④ | 400MB | OK | 한도 도달 시 캐시 정리 후 계속 동작 (6회 반복) | — (관찰 종료) | **300초 이상** | 391MB |
| ⑤ **After** | **512MB** | OK | 한도 도달 시 캐시 정리 후 계속 동작 (4회 반복) | — (관찰 종료) | **300초 이상** | 516MB |

> ③~⑤는 300초 동안 살아 있는 것을 확인한 뒤 실험 하네스가 SIGTERM으로 직접 정지시켰다. 앱이 스스로 죽은 것이 아니다.
> 생존 시간은 하네스가 프로세스 기동부터 종료 감지까지 잰 값이다(2초 폴링이라 최대 약 2초 오차). 앱 로그 기준으로 `MemoryWorker` 첫 할당부터 `[CRITICAL]`까지는 128MB **15.2초**, 256MB **30.3초**로, 마찬가지로 정확히 2배 관계다.

**① vs ② — 한도가 2배면 생존 시간도 2배 (17.5초 → 34.0초)**
누수 속도가 일정(8.3MB/s)하므로 `생존 시간 ≈ MEMORY_LIMIT ÷ 누수 속도`가 성립한다. 같은 누수에서 한도만 바꾸면 사망 시점만 뒤로 밀린다.

**② vs ③·④ — 권장치(256MB 초과)로 올리자 강제 종료 대신 메모리를 회수하는 흐름으로 바뀜**
MEMORY_LIMIT=300MB 실행의 관제 로그(`runs/oom_2_mem300/monitor.log`)를 보면 RSS가 톱니 모양으로 오르내린다.

```
[2026-12-10 08:37:43] CPU:5.9% MEM:6.2% RSS:241MB
[2026-12-10 08:37:46] CPU:5.0% MEM:6.8% RSS:266MB
[2026-12-10 08:37:50] CPU:4.0% MEM:7.4% RSS:291MB   <-- 한도 직전
[2026-12-10 08:37:53] CPU:3.0% MEM:0.4% RSS:16MB    <-- 캐시 정리 후 급감
[2026-12-10 08:37:59] CPU:3.0% MEM:1.7% RSS:66MB    <-- 다시 누적 시작
[2026-12-10 08:38:09] CPU:1.0% MEM:3.6% RSS:141MB
```

```
2026-12-10 08:37:52,907 [WARNING] [MemoryWorker] Memory Usage Reached Limit (300MB). Starting cleanup...
2026-12-10 08:37:52,918 [INFO] [System] Memory Cache Flushed. Process Stabilized.
>>> [SYSTEM] MEMORY RECOVERED (Cache Cleared) <<<
```

```
RSS
300 ┤   /|      /|      /|      /|      /|      /|      /|     ← MEMORY_LIMIT=300 : 약 38.4초 주기로 정리
    │  / |     / |     / |     / |     / |     / |     / |
    │ /  |    /  |    /  |    /  |    /  |    /  |    /  |
 16 ┤/   |___/   |___/   |___/   |___/   |___/   |___/   |___   (300초 동안 CRITICAL 0건, 프로세스 생존)
    └──────────────────────────────────────────────────────────▶ t
256 ┤          /X  SIGKILL                                       ← MEMORY_LIMIT=256 : 34초 만에 사망
```

| 지표 (관찰 300초 기준) | MEMORY_LIMIT=256 | MEMORY_LIMIT=300 | MEMORY_LIMIT=400 | MEMORY_LIMIT=512 |
|---|---|---|---|---|
| `[CRITICAL] [MemoryGuard]` 로그 | 2건 → 종료 | 0건 | 0건 | 0건 |
| `Memory Cache Flushed` 횟수 | 0 | 7 | 6 | 4 |
| 정리 주기 | — | 약 38.4초 | 약 50.5초 | 약 65.7초 |
| 최대 RSS | 266MB | 291MB | 391MB | 516MB |

### 4-3. 결론과 근본 해결을 위한 제안

- **임시 조치의 효과**: MEMORY_LIMIT을 256MB → 512MB로 올리자 생존 시간이 **34.0초 → 300초 이상**(관찰 종료 시점까지 MemoryGuard 종료 0건)으로 늘었다. 256MB 이하에서는 한도에 비례해 사망 시점만 늦춰졌고, 256MB를 넘기자 강제 종료가 사라졌다.
- **임시 조치의 한계**: 누수는 그대로 있다. 모든 실행에서 힙이 3초에 25MB씩 쌓이는 패턴은 똑같았다. 한도를 올리면 **피크 메모리만 커져** 같은 호스트의 다른 프로세스가 쓸 여유가 줄어든다.
  주기적으로 캐시 전체를 비우는 동작도 결국 누수를 사후에 정리하는 것일 뿐이다.
- **근본 해결 제안**
  1. MemoryWorker가 만든 데이터를 처리 후 `del`/`pop` 등으로 참조를 끊도록 수정한다. 캐시가 필요하면 `functools.lru_cache(maxsize=...)`나 TTL 캐시처럼 **크기 상한이 있는 자료구조**를 쓴다.
  2. `tracemalloc` 스냅샷 비교나 `objgraph`로 누수 지점(어떤 코드 위치에서 할당한 객체가 남는지)을 찾는다.
  3. 앱 내부 가드와 별도로 OS 레벨 상한(`docker run --memory`, systemd `MemoryMax=`)을 걸어 이중으로 방어한다.
     SIGKILL 대신 SIGTERM으로 먼저 정상 종료를 시도하도록 가드 정책을 바꾸면 종료 원인 로그와 리소스 정리도 남길 수 있다.
  4. monitor.sh에 RSS 증가율 경보(예: 1분 동안 +100MB)를 추가해 사망 전에 미리 감지한다.
