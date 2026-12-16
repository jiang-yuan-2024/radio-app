#!/usr/bin/env bash
# 收音机 App 启动器：拉起本地服务 + 用独立窗口打开
# 浏览器选择：RADIO_BROWSER=chrome|firefox（默认自动：先找 Chrome 系，再找 Firefox）
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT_FILE="$DIR/data/.port"
LOG="$DIR/data/server.log"
PROFILE_ROOT="$HOME/.local/share/radio-app"
CHROME_PROFILE="$PROFILE_ROOT/chrome"
FF_PROFILE="$PROFILE_ROOT/firefox"

# ---------- 选择浏览器 ----------
PICK="${RADIO_BROWSER:-auto}"
PICK="$(printf '%s' "$PICK" | tr '[:upper:]' '[:lower:]')"
case "$PICK" in
  auto|"") PICK="chrome" ;;
  chromium|chrome|google-chrome) PICK="chrome" ;;
  firefox|firefox-esr) PICK="firefox" ;;
  *) echo "RADIO_BROWSER 只能是 chrome 或 firefox（当前：$RADIO_BROWSER）" >&2; exit 2 ;;
esac

CHROME=""
FF=""
if [ "$PICK" = "chrome" ]; then
  for c in google-chrome google-chrome-stable chromium brave-browser microsoft-edge; do
    if command -v "$c" >/dev/null 2>&1; then CHROME="$c"; break; fi
  done
  # 没装 Chrome 系就回退到 Firefox（仅在 auto 模式下）
  if [ -z "$CHROME" ] && { [ -z "${RADIO_BROWSER:-}" ] || [ "${RADIO_BROWSER:-}" = "auto" ]; }; then
    PICK="firefox"
  fi
fi
if [ "$PICK" = "firefox" ]; then
  for f in firefox firefox-esr; do
    if command -v "$f" >/dev/null 2>&1; then FF="$f"; break; fi
  done
  [ -z "$FF" ] && { echo "未找到 Firefox，无法启动界面" >&2; exit 1; }
else
  [ -z "$CHROME" ] && { echo "未找到 Chrome/Chromium，无法启动界面（可设 RADIO_BROWSER=firefox）" >&2; exit 1; }
fi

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
  if [ -n "${FF_PID:-}" ]; then
    kill "$FF_PID" 2>/dev/null || true
  fi
  if [ "$started_server" = "1" ] && [ -n "${SERVER_PID:-}" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    rm -f "$PORT_FILE"
  fi
}
trap cleanup EXIT

# ---------- Firefox 独立配置：自动播放 + 隐藏标签栏/地址栏 ----------
write_firefox_profile() {
  mkdir -p "$FF_PROFILE/chrome"
  cat > "$FF_PROFILE/user.js" <<'PREFS'
user_pref("media.autoplay.default", 0);
user_pref("media.autoplay.blocking_policy", 0);
user_pref("media.autoplay.block-webaudio", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.startup.page", 0);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("datareporting.healthreport.uploadEnabled", false);
user_pref("toolkit.telemetry.enabled", false);
user_pref("browser.sessionstore.resume_from_crash", false);
user_pref("browser.tabs.warnOnClose", false);
user_pref("browser.newtabpage.enabled", false);
user_pref("intl.locale.requested", "zh-CN");
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("browser.tabs.inTitlebar", 0);
user_pref("browser.uidensity", 1);
PREFS
  cat > "$FF_PROFILE/chrome/userChrome.css" <<'CSS'
/* 电台应用窗口：去掉标签栏、地址栏和书签栏，只留系统标题栏 */
#TabsToolbar, #nav-bar, #PersonalToolbar, #toolbar-menubar {
  visibility: collapse !important;
  min-height: 0 !important;
  max-height: 0 !important;
  padding: 0 !important;
  margin: 0 !important;
  border: 0 !important;
}
#navigator-toolbox {
  min-height: 0 !important;
  border-bottom: 0 !important;
}
CSS
}

# 同 profile 的收音机 Firefox 是否已经在运行（按启动时记下的 pid 判断，避免误匹配别的进程）
firefox_running() {
  local pid
  [ -f "$FF_PROFILE/.radio-pid" ] || return 1
  pid="$(cat "$FF_PROFILE/.radio-pid" 2>/dev/null || true)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 1
  tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -qF -- "--profile $FF_PROFILE"
}

if [ "$PICK" = "firefox" ]; then
  write_firefox_profile
  # 已开着一个收音机 Firefox 窗口：不重复弹错误，直接复用
  if firefox_running; then
    echo "收音机已在运行"
    cleanup
    trap - EXIT
    exit 0
  fi
  "$FF" \
    --no-remote \
    --new-instance \
    --profile "$FF_PROFILE" \
    --width 1420 \
    --height 920 \
    "http://127.0.0.1:$PORT/" \
    >/dev/null 2>&1 &
  FF_PID=$!
  echo "$FF_PID" > "$FF_PROFILE/.radio-pid"
  wait "$FF_PID" || true
  FF_PID=""
  rm -f "$FF_PROFILE/.radio-pid"
else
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
fi

cleanup
trap - EXIT
