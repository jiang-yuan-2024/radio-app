# 收音机 · CN Radio

一个跑在桌面上的国内 FM 电台播放器。开箱即用收录 2000+ 个中文电台，用独立的浏览器应用窗口呈现（默认 Chrome，也支持 Firefox），带实时频谱、分类筛选、收藏和睡眠定时。

没有 Electron、没有前端框架、没有外部 CDN —— 只有一个 Python 标准库写的本地服务和三个静态文件。

<img src="https://cdn.jsdelivr.net/gh/jiang-yuan-2024/radio-app@main/docs/screenshot.png" alt="界面截图">

## 特点

- **2000+ 电台**，按资讯、音乐、交通、文艺、经济等 13 类整理，含央广、省市台与网络电台
- **实时频谱** —— Web Audio 分析 + Canvas 绘制，靠本地同源代理绕过 CORS
- **多源自动切换** —— 每个台配多条上游地址，一条挂了自动换下一条，不中断
- **HLS 优先** —— 部分 mp3 直连会被 CDN 限速，HLS 分片走另一套通道，更稳
- **最近播放 / 我的收藏** 各占一栏，打开就是上次听过的那几台；收藏、播放历史、音量、睡眠定时状态存本地，重启不丢
- **暂停后继续即重连**：暂停时释放直播流连接，继续播放时直接重新连接当前音源（不续用已失效的旧连接），暂停多久再继续都能正常出声
- **自定义电台** —— 侧栏或手机标签条里「添加电台」，填名称和流地址（HLS / MP3 / AAC）即可收听，归到「自定义」分类
- **长按管理** —— 长按电台（桌面也可右键）弹出操作表：删除电台、从最近播放移除记录（只删记录不删台）；删掉的内置台可在侧栏一键恢复
- **桌面小部件（KDE Plasma）** —— 自带播放器，主程序没开也能直接播放/切台/收藏/看最近播放；主程序打开时自动联动并交接当前台
- **全屏播放页** —— 点底部播放条展开，大台标、上一台/下一台、收藏、音量都在一屏
- **长列表不卡** —— 两千多个台每次只铺 60 张，滚到底部空闲时续铺，滚动时不跟渲染抢帧
- **媒体键支持** —— Media Session API，系统播放键、耳机线控都能用
- **零依赖部署** —— 前端只用原生 JS，hls.js 本地内置，断网也能打开界面

## 快速开始

需要 Python 3.8+ 和一个浏览器：Chrome / Chromium / Edge / Brave，或 Firefox。

```bash
git clone https://github.com/jiang-yuan-2024/radio-app.git
cd radio-app
./run.sh
```

首次运行会在 8765 端口附近挑一个空闲端口启动本地服务，然后用 Chrome 的 `--app` 模式打开无边框窗口（没装 Chrome 系时自动改用 Firefox）。已经在运行的服务会被复用，不会重复拉起。

想用 Firefox 当显示/播放窗口：

```bash
RADIO_BROWSER=firefox ./run.sh
```

Firefox 会使用独立配置目录 `~/.local/share/radio-app/firefox`，脚本自动写入自动播放白名单和隐藏标签栏/地址栏的样式，看起来与 Chrome 无边框窗口一致。想让桌面图标默认走 Firefox，把 `~/.local/share/applications/radio-app.desktop` 的 `Exec=` 改成 `env RADIO_BROWSER=firefox /path/to/radio-app/run.sh` 即可（`RADIO_BROWSER` 取值 `chrome` / `firefox`）。

### Windows

需要 Python 3.8+（安装时勾选 Add python.exe to PATH）和 Edge 或 Chrome —— Windows 10/11 自带 Edge，没装 Chrome 也能用。

双击 `run.bat`（或在 PowerShell 里执行 `powershell -ExecutionPolicy Bypass -File run.ps1`）。启动器会在后台拉起本地服务，再用 Chrome / Edge 的 `--app` 模式打开独立窗口；关掉窗口后服务自动停止。浏览器按 Chrome / Chromium / Brave → Edge → Firefox 的顺序自动选，也可以指定：

```bat
set RADIO_BROWSER=edge
run.bat
```

行为与 Linux 的 `run.sh` 一致：已在运行的服务会被复用，端口记在 `data\.port`，浏览器配置目录在 `%LOCALAPPDATA%\radio-app`，服务日志在 `data\server.log`。

不想用启动器也可以手动来：

```bash
python3 server.py          # 前台启动，打印端口
# 然后浏览器打开 http://127.0.0.1:8765/
```

Windows 用上面的 `run.bat` / `run.ps1`；macOS 暂无专用启动脚本，直接 `python3 server.py` 后用浏览器打开 `http://127.0.0.1:8765/` 即可（`server.py` 本身跨平台）。

## 安卓版

同一套前端和同一份 `server.py`，用 [Chaquopy](https://chaquo.com/chaquopy/) 把 CPython 打进 APK，WebView 加载 `127.0.0.1`。多源回退、m3u8 重写、限速规避这些逻辑全部原样复用，没有第二套实现。

- 下载：[Releases](https://github.com/jiang-yuan-2024/radio-app/releases) 或仓库 `dist/` 里的 `cnradio-1.5-arm64-v8a.apk`（约 15 MB）
- 要求：Android 7.0+（minSdk 24），arm64 设备
- 后台播放：前台服务保活，锁屏继续播，通知栏有播放/暂停；暂停会释放流连接，点播放（含通知栏按钮）时重新连接当前音源，暂停久了再继续也不会中断
- 手机布局：屏幕宽度 ≤720px 时自动切换——侧栏收成抽屉（点左上角菜单或按返回键收起），分类变成顶部横向标签条，电台改为单列紧凑列表（台标缩到桌面版的 1/4，一屏能看十一二个台）；桌面版布局完全不受影响
- 手机上点底部播放条展开全屏播放页，向下滑动或按返回键收起

<p>
<img src="https://cdn.jsdelivr.net/gh/jiang-yuan-2024/radio-app@main/docs/mobile-list.png" width="300" alt="手机列表">
<img src="https://cdn.jsdelivr.net/gh/jiang-yuan-2024/radio-app@main/docs/mobile-now.png" width="300" alt="手机播放页">
</p>

自己构建（需要 JDK 17 + Android SDK，不必装 Android Studio）：

```bash
export JAVA_HOME=/path/to/jdk17
export ANDROID_HOME=/path/to/android-sdk
cd android
../gradle-8.9/bin/gradle assembleRelease
```

首次构建会下载 AGP、Kotlin、Chaquopy 与 Python 3.12 目标包，约 1 GB。`keystore/*.jks` 不入库，自己生成一个即可；没有 keystore 时会自动回落到 debug 签名：

```bash
keytool -genkeypair -noprompt -keystore android/keystore/radio.jks -alias radio \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -storepass radiocn2026 -keypass radiocn2026 -dname "CN=CNRadio"
```

`data/` 和 `static/` 只有仓库根这一份，构建时由 `syncPythonSrc` 任务同步进 `app/src/main/python`，不要手动改那边的副本。

## 桌面小部件（KDE Plasma）

给 KDE Plasma 桌面做的 320×336 小部件，和系统监控那几块摆在一起尺寸一致。

```bash
./tools/install_plasmoid.sh
```

装好后在桌面空白处右键 → 添加小部件 → 搜索「收音机」拖到桌面即可（需要 Plasma 6）。

- 两种工作方式，自动切换：
  - **主程序不在时自己播**：用 Plasmashell 自带的 QtMultimedia 直接播放流（蜻蜓 HLS → 蜻蜓 mp3 → 官方直连源，失败自动换下一个），不依赖 Python 服务，也不用开主程序窗口；电台表打包在部件里（`stations.json` + `official.json` 生成的 `contents/ui/stations-data.js`），收藏/最近播放/上次收听通过桥接脚本读写主程序同一份 `data/state.json`
  - **主程序在线时联动**：仍走 `/api/now` 轮询 + `/api/cmd` 下发指令，由主程序的浏览器窗口播放并执行（原来的行为，频谱、管理界面都在主窗口里）
- 实时显示：当前台标（无封面时用台名首字和渐变色占位）、台名、分类、状态点（直播中 / 已暂停 / 连接中 / 未播放）
- 暂停时保留界面状态；继续播放直接重连当前音源（主程序里与小部件离线自播都是如此），长时间暂停后恢复也不会卡死或无声
- 控制：播放/暂停、上一台、下一台、收藏；底部「最近」显示最近听过的 6 个台，点缩略图直接切台；点台标也能播放/暂停
- 选台：右下角放大镜按钮打开「选择电台」面板，可按「全部 / 收藏 / 最近 / 各分类」筛选，也能搜索电台名或分类，点一下即切台（在线、离线都可用）
- 小部件正在播时打开主程序：本地播放自动停下，把当前台交给主程序接着播；主程序关掉后小部件回到离线显示「上次收听」，不会自动出声
- 右键菜单有「选择电台…」和「打开收音机完整界面」（随时启动主程序）；主程序在线时点标题「收音机」把窗口提到前面
- 依赖系统里有 QtMultimedia QML 模块（Ubuntu/Debian：`qml6-module-qtmultimedia`，KDE Plasma 6 桌面一般已随系统装上）
- 电台数据更新后重新生成部件内置表：`python3 tools/build_widget_data.py`
- 注意：小部件自播跑在 plasmashell 进程里，重启 plasmashell 时声音会停；主程序在线时由浏览器窗口播放，不受影响

<img src="https://cdn.jsdelivr.net/gh/jiang-yuan-2024/radio-app@main/docs/desktop-widget.png" width="260" alt="桌面小部件">

## 工作原理

```
浏览器窗口 (Chrome --app / Firefox)
      │  fetch /api/stations 、/api/state
      │  <audio> / hls.js  ← /stream 、/hls
      ▼
本地服务 server.py (127.0.0.1)
      │  静态文件 + JSON API + 音频流代理
      ▼
各台上游流 (mp3 / HLS)
```

三个细节值得一说：

**为什么要有本地代理。** 上游流不返回 CORS 头，浏览器里拿不到音频数据做频谱分析；同源代理之后 Web Audio 才能读到 PCM。代理层同时承担 HLS 的 m3u8 重写 —— 把分片地址改写成 `/hls?id=…&u=…`，让跨域 HLS 台也能播。

**为什么先回 200 再推流。** 有些上游只握手不推流，客户端会一直空转。代理会先读到第一块真实数据，确认有内容了才回 200。

**为什么 watchdog 存在。** 播放开始后 9 秒内 `readyState` 还是 0，就判定这条源挂了，自动切下一条，用户无感。

## 数据

`data/stations.json` 是预生成的电台清单（约 700 KB），每台包含名称、分类、简介、台标和一组上游地址。数据来自两个公开接口的快照：

- 蜻蜓 FM 的分类频道接口（主力，覆盖省市县级频率）
- [radio-browser.info](https://www.radio-browser.info/) 的中国区电台（补充网络台与独立电台）

`data/official.json` 收录了 346 个电台的 390 条直连地址，作为蜻蜓线路全挂时的兜底，日常播放不会用到。这些地址来自三方实测可播的公开清单（[china-radio](https://github.com/haoweigem/china-radio)、[xiandial](https://github.com/podcatcher962/xiandial)）与电台自有 CDN，按台名严格匹配并入，并逐条验证过 m3u8 与首个分片：

- 央广 / 央视官方分发 87 条（`satellitepull.cnr.cn`、`ngcdn*.cnr.cn`）
- 喜马拉雅 CDN 57 条（`live.xmcdn.com`，裸 AAC 分片，hls.js 可直接解）
- 蜻蜓 CDN 59 条（与主线路不同节点，作二级兜底）
- 地方台自有 / 省台融媒 19 条（`sxrtv`、`hebyun`、`iqilu`、`hndt` 等）

匹配只认严格同名（含「央广·」「CNR-」等前缀归一），不做子串模糊匹配——宁可漏，不可串台。

重新生成清单：

```bash
python3 build_data.py      # 合并 data/qtfm.json 与 radio-browser 数据
```

补充分直连源：

```bash
python3 tools/merge_official.py candidates.json --dry-run   # 先看匹配到哪些
python3 tools/merge_official.py candidates.json             # 测活后写入
```

候选清单是 `[{"n": "台名", "u": "流地址"}]` 的数组。脚本会做台名严格匹配、跳过已有源、逐条验证 m3u8 与首个分片，只追加不覆盖。

## 目录结构

```
radio-app/
├── run.sh              启动器：拉起服务 + 打开浏览器应用窗口（Chrome / Firefox）
├── run.ps1             Windows 启动器（PowerShell）：拉起服务 + 打开 Chrome / Edge / Firefox 应用窗口
├── run.bat             Windows 双击入口（调用 run.ps1）
├── server.py           本地服务：静态文件 / JSON API / 音频与 HLS 代理
├── build_data.py       从抓取数据生成 stations.json
├── tools/
│   ├── merge_official.py  合并外部清单的直连源（匹配 + 测活 + 只追加）
│   ├── build_widget_data.py 生成小部件内置的电台表 stations-data.js
│   └── install_plasmoid.sh 安装 / 更新 KDE 桌面小部件
├── desktop-widget/      KDE Plasma 小部件源码（com.github.jiang.radio-widget）
│   └── contents/
│       ├── ui/main.qml          小部件界面 + 离线自播播放器
│       ├── ui/stations-data.js  内置电台表（build_widget_data.py 生成）
│       └── scripts/radio-bridge.py 离线时读写 data/state.json
├── icon.svg            应用图标（源文件）
├── docs/
│   ├── screenshot.png  桌面端截图
│   ├── mobile-list.png 手机端列表
│   ├── mobile-now.png  手机端播放页
│   └── desktop-widget.png 桌面小部件
├── android/            安卓壳（Kotlin + Chaquopy + WebView）
│   ├── app/src/main/java/com/radiocn/app/
│   │   ├── MainActivity.kt      启动 Python 服务并加载 WebView
│   │   └── PlaybackService.kt   前台服务保活 + 通知栏控制
│   └── app/src/main/python/
│       └── entry.py    安卓入口（server.py 由构建任务同步进来）
├── data/
│   ├── stations.json   电台清单（预生成）
│   ├── official.json   直连兜底源（346 台 / 390 条）
│   ├── qtfm.json       接口快照
│   └── state.json      收藏/播放历史/音量（运行时生成，已忽略）
└── static/
    ├── index.html
    ├── style.css
    ├── app.js          播放器逻辑
    └── vendor/hls.min.js
```

## 说明

本项目只做播放器界面和本地转发，**不存储、不转播、不下载任何音频内容**。所有音频流的版权归各电台及播出平台所有，播放时浏览器直接向版权方的服务器请求。电台地址可能随时变更或失效，若某个台播不出来，多半是上游换了地址。

仅供个人学习和自用。请遵守当地法律法规与各平台的服务条款，不要用于批量抓取或再分发。

## License

MIT
