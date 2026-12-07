#!/bin/sh
# 처음 한 번만 실행됨: n8n과 LiteLLM이 쓸 데이터베이스 생성
set -e
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<-EOSQL
  CREATE DATABASE n8n;
  CREATE DATABASE litellm;
EOSQL
