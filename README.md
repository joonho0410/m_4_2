# agent-leak-app 장애 분석 (OOM / CPU / Deadlock)

제공된 `agent-leak-app` 바이너리를 리눅스 컨테이너에서 실행하며 3가지 장애(OOM Crash, CPU 과점유, Deadlock)를 재현하고,
관제 데이터(`monitor.sh`)·실행 로그·시스템 도구(`ps`, `top`, `pstree`) 출력을 근거로 GitHub Issue 형식의 리포트를 작성했다.

## 결과물

| # | 리포트 | 장애 유형 | 조정 환경변수 |
|---|---|---|---|
| 1 | [reports/01-oom.md](reports/01-oom.md) | Memory Leak → MemoryGuard 강제 종료 (SIGKILL) | `MEMORY_LIMIT` |
| 2 | [reports/02-cpu.md](reports/02-cpu.md) | CPU 과점유 → Watchdog 보호 종료 (SIGTERM) | `CPU_MAX_OCCUPY` |
| 3 | [reports/03-deadlock.md](reports/03-deadlock.md) | 스레드 간 순환 대기 → 무응답 (Hang) | `MULTI_THREAD_ENABLE` |

모든 리포트의 수치는 `runs/` 아래 원본 로그에서 그대로 발췌했다.

## 실행 환경

| 항목 | 값 |
|---|---|
| 호스트 | macOS (Apple Silicon, arm64) + Docker Desktop 28.3 |
| 컨테이너 | `ubuntu:24.04` (aarch64), `--init`, 8 vCPU / 3.9 GiB RAM (Docker VM) |
| 바이너리 | `agent-app-leak/agent-leak-app-arm64` (PyInstaller로 패키징된 Python 앱) — 과제 제공물이라 저장소에는 포함하지 않음. 재현하려면 해당 경로에 직접 배치 |
| 실행 계정 | 일반 사용자 `agent` (uid 1001) — root 실행 시 부트 실패 |

사전 준비 사항(환경변수, 디렉터리, `secret.key`)은 [env/Dockerfile](env/Dockerfile)과 [env/agent_env.sh](env/agent_env.sh)에 정의했다.

```
AGENT_HOME=/home/agent/agent_home
AGENT_PORT=15034
AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files
AGENT_KEY_PATH=$AGENT_HOME/api_keys          # secret.key 내용: agent_api_key_test
AGENT_LOG_DIR=$AGENT_HOME/logs               # 실험 시에는 runs/<케이스>/ 로 지정
MEMORY_LIMIT / CPU_MAX_OCCUPY / MULTI_THREAD_ENABLE  # 실험마다 변경
```

## 스크립트

| 파일 | 역할 |
|---|---|
| [scripts/monitor.sh](scripts/monitor.sh) | 대상 프로세스의 CPU%(top 순간값), MEM%, RSS, VSZ, 스레드 수, 프로세스 상태, 디스크 여유를 2초 주기로 기록 |
| [scripts/run_case.sh](scripts/run_case.sh) | 실험 1회 실행: 앱 기동 → monitor.sh 기동 → 10초마다 `ps -ef`/`ps -L`/`top -H` 스냅샷 → 종료 코드·생존 시간 기록 |
| [scripts/run_all.sh](scripts/run_all.sh) | 전체 실험 매트릭스 (OOM 4회, CPU 5회, Deadlock 2회) |
| [scripts/deadlock_probe.sh](scripts/deadlock_probe.sh) | 데드락 상태를 30초 간격으로 2회 측정: `ps -ef`, `pstree`, `ps -L`, 스레드별 `/proc/<pid>/task/*` 상태·WCHAN·컨텍스트 스위치, 로그 파일 크기, LISTEN 소켓 |
| [scripts/cpu_metric_check.sh](scripts/cpu_metric_check.sh) | `yes` 8개로 실제 CPU를 포화시킨 상태에서 CPU 시나리오를 실행해, 앱의 `Current Load`가 실제 CPU 부하에 반응하는지 검증 |

### 재현 방법

```bash
docker build -t agent-lab env/
docker run -d --init --name agent-lab \
  -v "$PWD/agent-app-leak:/opt/app:ro" -v "$PWD/scripts:/opt/scripts:ro" -v "$PWD/runs:/home/agent/runs" \
  agent-lab sleep infinity
docker exec agent-lab bash -lc '/opt/scripts/run_all.sh'
```

보조 실험(본 매트릭스 외):

| 케이스 | 목적 |
|---|---|
| `runs/oom_0_mem128/` | MEMORY_LIMIT=128 — 한도와 생존 시간의 비례 관계 확인 (별도 컨테이너에서 실행) |
| `runs/cpu_x86_occ100/` | x86 바이너리(amd64 에뮬레이션)로 CPU 시나리오 교차 확인 (`APP_BIN=agent-leak-app-x86`) |
| `runs/cpu_2_occ80a_procstat.log` | CPU 시나리오 중 `/proc/<pid>/stat` utime 0.5초 간격 샘플링 |
| `runs/cpu_6_stress_occ100/` | 시스템 CPU 100% 포화 상태에서 CPU 시나리오 실행 |
| `runs/dl_3_probe/probe.log` | 데드락 상태 심층 측정 + `kill -TERM` 복구 확인 |

케이스별 산출물: `runs/<케이스>/`

| 파일 | 내용 |
|---|---|
| `app.out` | 콘솔(stdout/stderr) 출력 전체 — 부트 시퀀스, 배너 포함 |
| `agent_app.log` | 앱이 `AGENT_LOG_DIR`에 직접 남긴 로그 |
| `monitor.log` | monitor.sh 관제 로그 |
| `snapshots.log` | `ps -ef`, `ps -L`(스레드별 상태·WCHAN), `top -H` 스냅샷 |
| `result.txt` | 환경변수, 시작/종료 시각, 종료 코드(시그널), 생존 시간 |

### 관찰 중 주의할 점

- **프로세스가 2개 뜬다.** PyInstaller onefile 바이너리라서 부트로더(부모, `do_wait`에서 대기)가 실제 Python 워커(자식)를 띄운다.
  메모리·CPU·스레드는 모두 **자식 프로세스** 쪽에서 관측되므로 monitor.sh는 가장 최근에 생성된(좀비 제외) 프로세스를 관제한다.
- `pkill -f agent-leak-app`은 명령줄에 같은 문자열을 가진 셸·monitor.sh까지 죽인다. 프로세스 이름 기준(`pgrep`/`pkill -x`)이나 PID로 다룬다.
- **시나리오는 환경변수 조합으로 결정된다.** `MEMORY_LIMIT ≤ 256` → 메모리 누수 후 MemoryGuard 종료, `CPU_MAX_OCCUPY > 50` → CpuWorker가 50% 초과 시 Watchdog 종료,
  `MULTI_THREAD_ENABLE=true` → 락 교착상태, 셋 다 정상값이면 `Healthy System Monitoring`(스케줄러 데모 + 메모리 정리/CPU 쿨다운 반복)이 실행된다.
- **CPU 시나리오의 부하는 앱 내부 지표다.** `Current Load`가 50%를 넘어도 `top`/`/proc` 기준 실제 CPU는 0~4%였고, 외부에서 CPU를 100% 포화시켜도 지표가 반응하지 않았다(리포트 2 참고).
- 앱은 `nice=10`으로 우선순위를 스스로 낮춘다(`[SafetyGuard] Process priority lowered`, `ps`의 NI=10).
- 출력이 파이프/파일로 리다이렉트되면 Python stdout이 블록 버퍼링되어, 시그널로 죽을 때 마지막 콘솔 출력이 유실될 수 있다.
  그래서 `PYTHONUNBUFFERED=1`로 실행했다. `agent_app.log`(logging 핸들러)는 이 설정과 상관없이 매 줄 기록된다.
