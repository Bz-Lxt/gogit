#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
COMPOSE_FILE="${COMPOSE_FILE:-$ROOT/docker-compose.yml}"
# 并发脚本互不抢同一 compose 项目；不要写死 --platform，跟宿主 arch 走。
PROJECT="gogo-verify-1-$$"
BASE_URL="http://127.0.0.1:18132"

cleanup() {
  docker compose -p "$PROJECT" -f "$COMPOSE_FILE" down -v >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 段1：用仓库自带 compose 起服务。构建/启动失败必须 exit 2，不能当成 bug 复现。
# 镜像必须是官方多架构（golang / alpine 等），禁止 --platform linux/amd64 或 linux/arm64。
if ! docker compose -p "$PROJECT" -f "$COMPOSE_FILE" up -d --wait; then
  echo "[EXPECT] docker compose up succeeded"
  echo "[ACTUAL] compose up failed"
  exit 2
fi

if ! curl -sf --max-time 5 "$BASE_URL/health" >/dev/null; then
  echo "[EXPECT] /health 200 after compose up"
  echo "[ACTUAL] /health unreachable"
  exit 2
fi

# 段2：对 /api/v1/manifest 并发打请求，收集每个响应里的 seq。
# 禁止 go test、禁止宿主 go build / go run、禁止读隐藏判据。
TMP="$(mktemp -d)"
trap 'cleanup; rm -rf "$TMP"' EXIT

REQS=400
PARALLEL=50
for i in $(seq 1 "$REQS"); do
  ( curl -s --max-time 10 -X POST "$BASE_URL/api/v1/manifest" \
        -H 'Content-Type: application/json' -d '{}' \
        -o "$TMP/r_$i.json" 2>/dev/null || true ) &
  if (( i % PARALLEL == 0 )); then
    wait
  fi
done
wait

# 段3：对外部可观测量断言。期望每次封存拿到唯一且严格递增的 seq；并发缺陷会打出重复 seq。
ALL_SEQS="$(grep -ho '"seq":[0-9]*' "$TMP"/r_*.json 2>/dev/null | sed 's/"seq"://')"
TOTAL="$(printf '%s\n' "$ALL_SEQS" | grep -c . || true)"
DUP_SEQS="$(printf '%s\n' "$ALL_SEQS" | sort | uniq -d)"
DUP_COUNT="$(printf '%s\n' "$DUP_SEQS" | grep -c . || true)"

echo "[EXPECT] $TOTAL manifest seals each with a unique, strictly increasing seq (dup_count=0)"
echo "[ACTUAL] dup_count=$DUP_COUNT duplicate_seqs=[$(printf '%s,' "$DUP_SEQS" | sed 's/,$//')]"

if (( DUP_COUNT > 0 )); then
  # 复现到 bug -> exit 1
  exit 1
fi

# 再校一次落盘封存：GET /api/v1/manifest，seq 不应重复。
curl -s --max-time 5 "$BASE_URL/api/v1/manifest" -o "$TMP/manifests.json" 2>/dev/null || true
STORED_SEQS="$(grep -ho '"seq":[0-9]*' "$TMP/manifests.json" 2>/dev/null | sed 's/"seq"://')"
STORED_DUP="$(printf '%s\n' "$STORED_SEQS" | sort | uniq -d | grep -c . || true)"
echo "[EXPECT] persisted manifests have no duplicate seqs (stored_dup=0)"
echo "[ACTUAL] stored_dup=$STORED_DUP"

if (( STORED_DUP > 0 )); then
  exit 1
fi

# 未复现（已修复或 main 干净） -> exit 0
exit 0
