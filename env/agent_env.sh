# agent-leak-app 실행 환경변수 (기본값; 실험 시 실행 직전에 개별 덮어씀)
export AGENT_HOME=/home/agent/agent_home
export AGENT_PORT=15034
export AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files
export AGENT_KEY_PATH=$AGENT_HOME/api_keys
export AGENT_LOG_DIR=$AGENT_HOME/logs
export MEMORY_LIMIT=${MEMORY_LIMIT:-256}
export CPU_MAX_OCCUPY=${CPU_MAX_OCCUPY:-80}
export MULTI_THREAD_ENABLE=${MULTI_THREAD_ENABLE:-false}
