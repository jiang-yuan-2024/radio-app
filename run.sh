#!/usr/bin/env bash
# 收音机 App 启动器：拉起本地服务 + 用 Chrome 应用窗口打开
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT_FILE="$DIR/data/.port"
LOG="$DIR/data/server.log"
CHROME_PROFILE="$HOME/.local/share/radio-app/chrome"

CHROME=""
for c in google-chrome google-chrome-stable chromium brave-browser microsoft-edge; do
  if command -v "$c" >/dev/null 2>&1; then CHROME="$c"; break; fi
done
[ -z "$CHROME" ] && { echo "未找到 Chrome/Chromium，无法启动界面" >&2; exit 1; }

started_server=0
PORT=""

# 复用已在运行的服务
if [ -f "$PORT_FILE" ]; then
  p="$(cat "$PORT_FILE" 2>/dev/null || true)"
  if [ -n "$p" ] && curl -sf --max-time 2 "http://127.0.0.1:$p/api/ping" >/dev/null 2>&1; then
    PORT="$p"
  fi
fi

if [ -z "$PORT" ]; then
  mkdir -p "$DIR/data"
  : > "$LOG"
  python3 "$DIR/server.py" >>"$LOG" 2>&1 &
  SERVER_PID=$!
  started_server=1
  for _ in $(seq 1 60); do
    if grep -q '"port"' "$LOG" 2>/dev/null; then
      PORT="$(sed -n 's/.*"port": *\([0-9]*\).*/\1/p' "$LOG" | head -1)"
      break
    fi
    sleep 0.15
  done
  if [ -z "$PORT" ]; then
    echo "服务启动失败，日志：" >&2; tail -20 "$LOG" >&2; exit 1
  fi
  echo "$PORT" > "$PORT_FILE"
fi

cleanup() {
  if [ "$started_server" = "1" ] && [ -n "${SERVER_PID:-}" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    rm -f "$PORT_FILE"
  fi
}
trap cleanup EXIT

mkdir -p "$CHROME_PROFILE"
# 清理上次被强制终止留下的单例锁，否则 Chrome 会直接退出
rm -f "$CHROME_PROFILE"/SingletonLock "$CHROME_PROFILE"/SingletonSocket "$CHROME_PROFILE"/SingletonCookie 2>/dev/null || true

"$CHROME" \
  --app="http://127.0.0.1:$PORT/" \
  --class=radio-app \
  --ozone-platform=x11 \
  --user-data-dir="$CHROME_PROFILE" \
  --window-size=1420,920 \
  --no-first-run \
  --no-default-browser-check \
  --disable-features=Translate,MediaRouter \
  --autoplay-policy=no-user-gesture-required \
  >/dev/null 2>&1 || true

cleanup
trap - EXIT
