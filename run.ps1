# 收音机 App Windows 启动器：拉起本地服务 + 用独立应用窗口打开
# 用法：双击 run.bat，或在 PowerShell 里执行：
#   powershell -ExecutionPolicy Bypass -File run.ps1
# 浏览器选择：环境变量 RADIO_BROWSER=auto|chrome|edge|firefox
#   默认 auto：先找 Chrome/Chromium/Brave，再找 Edge（Windows 10/11 自带）
$ErrorActionPreference = 'Stop'

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$portFile = Join-Path $dir 'data\.port'
$log = Join-Path $dir 'data\server.log'
$errLog = Join-Path $dir 'data\server.err.log'
$profileRoot = Join-Path $env:LOCALAPPDATA 'radio-app'

function Join-Safe([string]$base, [string]$rest) {
    if ([string]::IsNullOrEmpty($base)) { return $null }
    return (Join-Path $base $rest)
}

function Find-Exe($paths) {
    foreach ($p in $paths) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p }
    }
    return $null
}

# ---------- 选择浏览器 ----------
$pick = 'auto'
if ($env:RADIO_BROWSER) { $pick = $env:RADIO_BROWSER.Trim().ToLowerInvariant() }
if ($pick -eq '') { $pick = 'auto' }

$chrome = Find-Exe @(
    (Join-Safe $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
    (Join-Safe ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
    (Join-Safe $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'),
    (Join-Safe $env:ProgramFiles 'Chromium\Application\chrome.exe'),
    (Join-Safe $env:LOCALAPPDATA 'Chromium\Application\chrome.exe'),
    (Join-Safe $env:ProgramFiles 'BraveSoftware\Brave-Browser\Application\brave.exe')
)
$edge = Find-Exe @(
    (Join-Safe ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
    (Join-Safe $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
    (Join-Safe $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe')
)
$firefox = Find-Exe @(
    (Join-Safe $env:ProgramFiles 'Mozilla Firefox\firefox.exe'),
    (Join-Safe ${env:ProgramFiles(x86)} 'Mozilla Firefox\firefox.exe'),
    (Join-Safe $env:LOCALAPPDATA 'Mozilla Firefox\firefox.exe')
)

switch ($pick) {
    'auto' {
        if ($chrome) { $pick = 'chrome' }
        elseif ($edge) { $pick = 'edge' }
        elseif ($firefox) { $pick = 'firefox' }
    }
    'chromium' { $pick = 'chrome' }
    'google-chrome' { $pick = 'chrome' }
    'firefox-esr' { $pick = 'firefox' }
    { $_ -in @('chrome', 'edge', 'firefox') } { }
    default {
        Write-Host "RADIO_BROWSER 只能是 chrome / edge / firefox（当前：$env:RADIO_BROWSER）" -ForegroundColor Red
        exit 2
    }
}

if ($pick -eq 'chrome' -and -not $chrome) {
    Write-Host '未找到 Chrome / Chromium / Brave，无法启动界面（可设 RADIO_BROWSER=edge 用系统自带 Edge）' -ForegroundColor Red
    exit 1
}
if ($pick -eq 'edge' -and -not $edge) {
    Write-Host '未找到 Microsoft Edge，无法启动界面（可设 RADIO_BROWSER=chrome 或 firefox）' -ForegroundColor Red
    exit 1
}
if ($pick -eq 'firefox' -and -not $firefox) {
    Write-Host '未找到 Firefox，无法启动界面' -ForegroundColor Red
    exit 1
}

# ---------- 找 Python 3.8+ ----------
$pyExe = $null
$pyPrefix = @()
foreach ($cand in @(@('py', '-3'), @('python'), @('python3'))) {
    $name = $cand[0]
    $prefix = @($cand | Select-Object -Skip 1)
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if (-not $cmd) { continue }
    $ok = $false
    try {
        & $cmd.Source @prefix -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>$null | Out-Null
        $ok = ($LASTEXITCODE -eq 0)
    } catch { $ok = $false }
    if ($ok) { $pyExe = $cmd.Source; $pyPrefix = $prefix; break }
}
if (-not $pyExe) {
    Write-Host '未找到 Python 3.8+，请先从 https://www.python.org/downloads/ 安装（安装时勾选 Add python.exe to PATH）' -ForegroundColor Red
    exit 1
}

# ---------- 复用已在运行的服务 ----------
$port = ''
if (Test-Path -LiteralPath $portFile) {
    $p = Get-Content -LiteralPath $portFile -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { $p = $p.Trim() }
    if ($p -and $p -match '^\d+$') {
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 -Uri "http://127.0.0.1:$p/api/ping"
            if ($resp.StatusCode -eq 200) { $port = $p }
        } catch { }
    }
}

$startedServer = $null
if (-not $port) {
    $dataDir = Join-Path $dir 'data'
    if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Path $dataDir | Out-Null }
    Remove-Item -LiteralPath $log, $errLog -Force -ErrorAction SilentlyContinue
    $serverArgs = (@($pyPrefix) + @('-u', ('"' + (Join-Path $dir 'server.py') + '"'))) -join ' '
    $startedServer = Start-Process -FilePath $pyExe -ArgumentList $serverArgs -WorkingDirectory $dir `
        -WindowStyle Hidden -PassThru -RedirectStandardOutput $log -RedirectStandardError $errLog
    for ($i = 0; $i -lt 80; $i++) {
        Start-Sleep -Milliseconds 150
        if (Test-Path -LiteralPath $log) {
            $txt = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
            if ($txt -and $txt -match '"port"\s*:\s*(\d+)') { $port = $Matches[1]; break }
        }
        if ($startedServer.HasExited) { break }
    }
    if (-not $port) {
        Write-Host '服务启动失败，日志：' -ForegroundColor Red
        if (Test-Path -LiteralPath $errLog) { Get-Content -LiteralPath $errLog -Tail 20 | ForEach-Object { Write-Host $_ } }
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 20 | ForEach-Object { Write-Host $_ } }
        exit 1
    }
    Set-Content -LiteralPath $portFile -Value $port -Encoding Ascii
}

function Stop-RadioServer {
    if ($script:startedServer -and -not $script:startedServer.HasExited) {
        try { Stop-Process -Id $script:startedServer.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
    if ($script:startedServer) {
        Remove-Item -LiteralPath $portFile -Force -ErrorAction SilentlyContinue
    }
}

$url = "http://127.0.0.1:$port/"

try {
    if ($pick -eq 'firefox') {
        # 独立配置目录：自动播放白名单 + 隐藏标签栏/地址栏
        $ffProfile = Join-Path $profileRoot 'firefox'
        New-Item -ItemType Directory -Force -Path (Join-Path $ffProfile 'chrome') | Out-Null
        $userJs = Join-Path $ffProfile 'user.js'
        Set-Content -LiteralPath $userJs -Encoding Ascii -Value @(
            'user_pref("media.autoplay.default", 0);',
            'user_pref("media.autoplay.blocking_policy", 0);',
            'user_pref("media.autoplay.block-webaudio", false);',
            'user_pref("browser.shell.checkDefaultBrowser", false);',
            'user_pref("browser.aboutwelcome.enabled", false);',
            'user_pref("browser.startup.homepage_override.mstone", "ignore");',
            'user_pref("datareporting.policy.dataSubmissionEnabled", false);',
            'user_pref("datareporting.healthreport.uploadEnabled", false);',
            'user_pref("toolkit.telemetry.enabled", false);',
            'user_pref("browser.sessionstore.resume_from_crash", false);',
            'user_pref("browser.tabs.warnOnClose", false);',
            'user_pref("intl.locale.requested", "zh-CN");',
            'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);',
            'user_pref("browser.tabs.inTitlebar", 0);',
            'user_pref("browser.uidensity", 1);'
        )
        $userChrome = Join-Path $ffProfile 'chrome\userChrome.css'
        Set-Content -LiteralPath $userChrome -Encoding Ascii -Value @(
            '/* 电台应用窗口：去掉标签栏、地址栏和书签栏 */',
            '#TabsToolbar, #nav-bar, #PersonalToolbar, #toolbar-menubar {',
            '  visibility: collapse !important;',
            '  min-height: 0 !important; max-height: 0 !important;',
            '  padding: 0 !important; margin: 0 !important; border: 0 !important;',
            '}',
            '#navigator-toolbox { min-height: 0 !important; border-bottom: 0 !important; }'
        )
        $ffArgs = @('--no-remote', '--profile', ('"' + $ffProfile + '"'), '--width', '1420', '--height', '920', ('"' + $url + '"')) -join ' '
        $proc = Start-Process -FilePath $firefox -ArgumentList $ffArgs -PassThru
        $proc.WaitForExit()
    } else {
        $prof = Join-Path $profileRoot 'chrome'
        New-Item -ItemType Directory -Force -Path $prof | Out-Null
        # 清理上次被强制终止留下的单例锁，否则浏览器会直接退出
        Remove-Item -LiteralPath (Join-Path $prof 'SingletonLock'), (Join-Path $prof 'SingletonSocket'), (Join-Path $prof 'SingletonCookie') -Force -ErrorAction SilentlyContinue
        $browser = if ($pick -eq 'chrome') { $chrome } else { $edge }
        $browserLeaf = Split-Path -Leaf $browser
        $bArgs = @(
            ('"--app=' + $url + '"'),
            ('"--user-data-dir=' + $prof + '"'),
            '--window-size=1420,920',
            '--no-first-run',
            '--no-default-browser-check',
            '--disable-features=Translate,MediaRouter',
            '--autoplay-policy=no-user-gesture-required'
        ) -join ' '
        $proc = Start-Process -FilePath $browser -ArgumentList $bArgs -PassThru
        $proc.WaitForExit()
        # Chrome/Edge 的启动进程有时会先退出、由子进程接管；按配置目录再等真正的窗口关闭
        while ($true) {
            Start-Sleep -Milliseconds 900
            $alive = @(Get-CimInstance Win32_Process -Filter ("Name = '" + $browserLeaf + "'") -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($prof, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
            if ($alive.Count -eq 0) { break }
        }
    }
} finally {
    Stop-RadioServer
}
