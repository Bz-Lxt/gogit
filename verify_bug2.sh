#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
COMPOSE_FILE="${COMPOSE_FILE:-$ROOT/docker-compose.yml}"
# 并发脚本互不抢同一 compose 项目；不要写死 --platform，跟宿主 arch 走。
PROJECT="gogo-verify-2-$$"
BASE_URL="http://127.0.0.1:18132"

cleanup() {
  docker compose -p "$PROJECT" -f "$COMPOSE_FILE" down -v >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 段1 用仓库自带 compose 起服务。构建/启动失败必须 exit 2，不能当成 bug 复现。
# 镜像必须是官方多架构（golang / alpine 等），禁止 --platform linux/amd64 或 linux/arm64。
if ! docker compose -p "$PROJECT" -f "$COMPOSE_FILE" up -d --wait; then
  echo "[EXPECT] docker compose up succeeded"
  echo "[ACTUAL] compose up failed"
  exit 2
fi

if ! curl -sf --max-time 10 "$BASE_URL/health" >/dev/null; then
  echo "[EXPECT] /health 200 after compose up"
  echo "[ACTUAL] /health unreachable"
  exit 2
fi

# 段2 走容器对外入口复现：在 main 上新增一个文件并提交，得到「相对父提交新增了文件」的提交。
# 禁止 go test、禁止宿主 go build / go run、禁止读隐藏判据。
TMP="$(mktemp -d)"
trap 'cleanup; rm -rf "$TMP"' EXIT

curl -s --max-time 10 -X PUT "$BASE_URL/api/v1/files" \
  -H 'Content-Type: application/json' \
  -d '{"path":"verify_probe.txt","content":"probe\n"}' \
  -o "$TMP/put.json" 2>/dev/null || true

curl -s --max-time 10 -X POST "$BASE_URL/api/v1/index/add" \
  -H 'Content-Type: application/json' \
  -d '{"paths":["verify_probe.txt"]}' \
  -o "$TMP/add.json" 2>/dev/null || true

if ! curl -sf --max-time 10 -X POST "$BASE_URL/api/v1/commits" \
  -H 'Content-Type: application/json' \
  -d '{"message":"add verify probe","author":"V <v@v>"}' \
  -o "$TMP/commit.json" 2>/dev/null; then
  echo "[EXPECT] POST /api/v1/commits created a non-root commit that added a file"
  echo "[ACTUAL] commit failed: $(cat "$TMP/commit.json" 2>/dev/null)"
  exit 2
fi

HASH="$(grep -oE '"hash":"[0-9a-f]+"' "$TMP/commit.json" | head -1 | sed -E 's/"hash":"([0-9a-f]+)"/\1/')"
if [ -z "$HASH" ]; then
  echo "[EXPECT] commit response carries a data.hash"
  echo "[ACTUAL] no hash in: $(cat "$TMP/commit.json" 2>/dev/null)"
  exit 2
fi

# 对照：GET /api/v1/commits/{hash} 读同一提交，应当正常（不经过对象查看路径）。
COMMIT_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE_URL/api/v1/commits/$HASH" 2>/dev/null || true)"
echo "[EXPECT] GET /api/v1/commits/{hash} returns 200"
echo "[ACTUAL] http_code=$COMMIT_CODE"

# 段3 对外部可观测量断言：缺陷下 GET /api/v1/objects/{hash} 收不到响应（空回复，连接被重置）。
: > "$TMP/inspect.json"
CODE="$(curl -s -o "$TMP/inspect.json" -w '%{http_code}' --max-time 10 "$BASE_URL/api/v1/objects/$HASH" 2>/dev/null || true)"
BODY_BYTES="$(wc -c < "$TMP/inspect.json" 2>/dev/null | tr -d ' ' || true)"
[ -n "$BODY_BYTES" ] || BODY_BYTES=0
echo "[EXPECT] GET /api/v1/objects/{hash} returns 200 with the commit object"
echo "[ACTUAL] http_code=$CODE body_bytes=$BODY_BYTES"

if [ "$CODE" = "200" ]; then
  # 未复现（已修复或 main 干净） -> exit 0
  exit 0
fi

# 复现到 bug -> exit 1
exit 1
