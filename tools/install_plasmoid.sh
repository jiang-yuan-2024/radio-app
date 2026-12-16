#!/usr/bin/env bash
# 安装 / 更新 KDE Plasma 桌面小部件「收音机」
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/desktop-widget/com.github.jiang.radio-widget"
DST="$HOME/.local/share/plasma/plasmoids/com.github.jiang.radio-widget"

mkdir -p "$(dirname "$DST")"
rm -rf "$DST"
cp -r "$SRC" "$DST"
echo "已安装到 $DST"

# 让 plasmashell 重新加载
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user restart plasma-plasmashell.service 2>/dev/null || true
fi
echo "如桌面上还没有小部件：桌面右键 → 添加小部件 → 搜索「收音机」。"
