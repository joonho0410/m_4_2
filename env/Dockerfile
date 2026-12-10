FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends procps psmisc htop iproute2 ca-certificates && rm -rf /var/lib/apt/lists/*
RUN useradd -m -s /bin/bash agent
USER agent
WORKDIR /home/agent
# 사전 준비 사항: 디렉터리 / 키 파일
RUN mkdir -p /home/agent/agent_home/upload_files /home/agent/agent_home/api_keys /home/agent/agent_home/logs \
 && printf 'agent_api_key_test' > /home/agent/agent_home/api_keys/secret.key
COPY --chown=agent:agent agent_env.sh /home/agent/.agent_env
RUN echo 'source ~/.agent_env' >> /home/agent/.bashrc && echo 'source ~/.agent_env' >> /home/agent/.bash_profile
