#!/usr/bin/env bash
# SonarQube 掃描（Linux / macOS）。Windows 請用 scan.ps1。
# 用法：./scan.sh --token <squ_...> [--host http://localhost:9000]
set -euo pipefail

TOKEN=""
HOST_URL="http://localhost:9000"
while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--token) TOKEN="$2"; shift 2;;
    --host)     HOST_URL="$2"; shift 2;;
    *) echo "未知參數: $1"; exit 1;;
  esac
done
[[ -z "$TOKEN" ]] && { echo "用法: ./scan.sh --token <squ_...>"; exit 1; }

echo "檢查 SonarQube..."
status=$(curl -s "$HOST_URL/api/system/status" | jq -r '.status' 2>/dev/null || echo "")
if [[ "$status" != "UP" ]]; then
  echo "SonarQube 非 UP（狀態: ${status:-連不到}）。請先在 SonarQube home 執行 docker compose up -d 並等待啟動。"
  exit 1
fi
echo "SonarQube UP"

echo "執行 scanner..."
docker run --rm \
  --network sonarnet \
  -e SONAR_HOST_URL=http://sonarqube:9000 \
  -e SONAR_TOKEN="$TOKEN" \
  -v "$PWD:/usr/src" \
  sonarsource/sonar-scanner-cli:latest

pk=""
if [[ -f sonar-project.properties ]]; then
  pk=$(sed -nE 's/^[[:space:]]*sonar\.projectKey[[:space:]]*=[[:space:]]*(.+)/\1/p' sonar-project.properties | tr -d '\r' | tail -1)
fi
echo ""
echo "Scan complete. Open $HOST_URL/dashboard?id=$pk"
