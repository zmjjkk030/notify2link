#requires -Version 5.1
<#
.SYNOPSIS
  验证 iDroid 里的 127.0.0.1 能不能打到宿主 Android 的监听端口。

.DESCRIPTION
  整套方案（宿主通知 → iDroid 本地通知）只靠一个前提成立：
  iDroid 的 guest socket 直通宿主网络栈，所以 guest 里连 127.0.0.1:8765
  命中的是宿主上监听 8765 的那个进程。

  这个脚本不装任何 app、不需要 root，只用 adb：
    1. 宿主上起一个 nc 监听 8765，日志写到 /data/local/tmp/idroid-lb.log
    2. 先用 adb shell 自己连一次 —— 证明探针本身是好的
    3. 让你在 iDroid 里用浏览器访问 http://127.0.0.1:8765/
    4. 宿主收到连接/数据 → 直通成立

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\loopback-check.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\loopback-check.ps1 -Port 8765 -WaitSeconds 120
#>
param(
    [string]$Adb = 'adb',
    [int]$Port = 8765,
    [int]$WaitSeconds = 120
)

$ErrorActionPreference = 'Continue'
$script:failed = $false
$script:adbExe = $null

function Say([string]$text, [string]$color = 'Gray') {
    Write-Host $text -ForegroundColor $color
}
function Ok([string]$text) { Say "[ OK ] $text" 'Green' }
function Fail([string]$text) { Say "[FAIL] $text" 'Red'; $script:failed = $true }
function Step([string]$text) { Say ''; Say "=== $text ===" 'Cyan' }

# ---------------------------------------------------------------- adb

function Resolve-Adb([string]$hint) {
    foreach ($c in @($hint,
                     (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'),
                     'C:\Users\罗骏骐\Downloads\platform-tools-latest-windows\platform-tools\adb.exe')) {
        if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    $cmd = Get-Command $hint -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

# 在设备上跑一段 sh，返回去掉首尾空白的 stdout
function Shell([string]$sh) {
    $raw = & $script:adbExe shell $sh 2>&1
    return (($raw -join "`n").Replace("`r", "")).Trim()
}

# ---------------------------------------------------------------- 监听脚本（推到手机上跑）

$listener = @'
#!/system/bin/sh
# 宿主侧探针：每收到一行写进日志，PC 侧轮询它。
PORT="$1"
MODE="$2"
LOG=/data/local/tmp/idroid-lb.log
PIDF=/data/local/tmp/idroid-lb.pid
: > "$LOG"
echo $$ > "$PIDF"
case "$MODE" in
  loopback) SBIND="-s 127.0.0.1" ;;
  *)        SBIND="" ;;
esac
echo "listener up pid=$$ port=$PORT mode=$MODE" >> "$LOG"
while true; do
  nc -l $SBIND -p "$PORT" 2>>"$LOG" | while IFS= read -r line; do
    echo "RECV $line" >> "$LOG"
  done
  sleep 0.2
done
'@

# ---------------------------------------------------------------- 0

Step '0. 找 adb 和手机'
$script:adbExe = Resolve-Adb $Adb
if (-not $script:adbExe) { Fail '找不到 adb。传 -Adb "C:\path\to\adb.exe"，或把 platform-tools 加进 PATH。'; exit 2 }
Ok "adb = $script:adbExe"
Say ("       " + ((& $script:adbExe version 2>&1 | Select-Object -First 1) -join '')) 'DarkGray'

$deviceLines = @(& $script:adbExe devices 2>&1 | Where-Object { $_ -match '^\S+\s+device$' })
if ($deviceLines.Count -eq 0) {
    Fail @'
没有已授权的设备。请：
  1) 数据线连电脑（或 adb connect <手机IP>:<端口> 走无线调试）
  2) 手机上开「开发者选项 → USB 调试」
  3) 手机上点「允许 USB 调试」，勾上「一律允许」
  4) adb devices 里状态必须是 device，不能是 unauthorized / offline
'@
    exit 3
}
$serial = ($deviceLines[0] -split '\s+')[0]
if ($deviceLines.Count -gt 1) { Say "       检测到多台设备，只用第一台：$serial" 'Yellow' }
Ok "设备：$serial"
Say ("       " + (Shell 'getprop ro.product.model') + " / API " + (Shell 'getprop ro.build.version.sdk')) 'DarkGray'

Step '1. 基线：端口现在应该空着'
$portHex = ('{0:X4}' -f $Port)
$before = Shell "cat /proc/net/tcp 2>/dev/null | grep -i ':$portHex ' | head -5"
if ($before) {
    Say "       已经有进程占用 $Port：" 'Yellow'
    $before -split "`n" | ForEach-Object { Say ("       " + $_.Trim()) 'DarkGray' }
    Fail "端口 $Port 被占用了，先停掉（或换 -Port）"
    exit 4
}
Ok "端口 $Port 空闲"

Step '2. 手机上有没有 nc'
$nc = Shell 'command -v nc'
if (-not $nc) { $nc = (Shell 'toybox which nc') }
if (-not $nc) { Fail '手机上找不到 nc，这条测试做不了。改用「装 APK + 装 IPA」端到端验证。'; exit 5 }
Ok "nc = $nc"

# ---------------------------------------------------------------- 起监听

Step '3. 在宿主上起监听'
$tmp = Join-Path $env:TEMP 'idroid-lb-listen.sh'
[System.IO.File]::WriteAllText($tmp, $listener.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
& $script:adbExe push $tmp /data/local/tmp/idroid-lb-listen.sh 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Fail 'push 失败（设备存储只读/空间不足？）'; exit 6 }
Shell 'chmod 755 /data/local/tmp/idroid-lb-listen.sh' | Out-Null

function Start-Listener([string]$mode) {
    Shell 'rm -f /data/local/tmp/idroid-lb.log /data/local/tmp/idroid-lb.pid' | Out-Null
    Shell "nohup sh /data/local/tmp/idroid-lb-listen.sh $Port $mode </dev/null >/dev/null 2>&1 &" | Out-Null
    Start-Sleep -Seconds 2
    return [bool](Shell "cat /proc/net/tcp | grep -i ':$portHex ' | grep ' 0A '")
}

$mode = 'loopback'
if (-not (Start-Listener $mode)) {
    Say '       只绑 127.0.0.1 没起来，退到绑 0.0.0.0 再试（对本测试等价）' 'Yellow'
    $mode = 'any'
    if (-not (Start-Listener $mode)) {
        Fail '监听起不来。日志：'
        (Shell 'cat /data/local/tmp/idroid-lb.log') -split "`n" | ForEach-Object { Say ("       " + $_) 'DarkGray' }
        exit 7
    }
}
Ok "宿主已在 127.0.0.1:$Port 监听（bind 模式：$mode）"

# ---------------------------------------------------------------- 自测

Step '4. 自测探针：从 adb shell 连一次（同一个网络栈，必须通）'
Shell "echo probe-from-shell | nc 127.0.0.1 $Port" | Out-Null
Start-Sleep -Seconds 2
$selfLog = Shell 'cat /data/local/tmp/idroid-lb.log'
if ($selfLog -match 'RECV probe-from-shell') {
    Ok '自测通过：探针能收到数据，测试装置没问题'
} else {
    Fail '自测失败：连 adb shell 都连不上。日志：'
    $selfLog -split "`n" | ForEach-Object { Say ("       " + $_) 'DarkGray' }
    Say '       多半是 nc 语法不对（部分 toybox 不认 -s），或日志刷新有延迟' 'Yellow'
    exit 8
}

# ---------------------------------------------------------------- 关键一步

Step '5. 关键一步：在 iDroid 里访问宿主端口'
Say ''
Say "    现在去手机上操作，脚本在等（最多 $WaitSeconds 秒）：" 'White'
Say '      1) 打开 iDroid，进到里面的桌面'
Say '      2) 打开里面的 Safari（或任何能输网址的 app / 浏览器）'
Say "      3) 地址栏输入：  http://127.0.0.1:$Port/" 'Yellow'
Say '      4) 回车。页面报「无法连接 / 服务器无响应」是正常的 —— 我们只要那个请求打过来'
Say ''
Say '    没有浏览器的话，替代办法：'
Say '      · iDroid 里装好的「通知桥」IPA，点「连接」，看宿主日志有没有连接进来'
Say '      · 或者任何会发 HTTP 请求的 app（别用 App Store，那个要外网）'
Say ''

$deadline = (Get-Date).AddSeconds($WaitSeconds)
$verdict = 'timeout'
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    $log = Shell 'cat /data/local/tmp/idroid-lb.log 2>/dev/null'
    if ($log -match 'RECV (GET|POST|HEAD|OPTIONS)') { $verdict = 'http'; break }
    if ($log -match 'RECV ') { $verdict = 'data'; break }
    # 连上了但没发数据也算：TCP 握手已经穿过去了
    $est = Shell "cat /proc/net/tcp | grep -i ':$portHex ' | awk '{print `$4}' | grep -c '^01'"
    if ($est -and $est.Trim() -ne '0') { $verdict = 'established' }
    Write-Host '.' -NoNewline -ForegroundColor DarkGray
}
Say ''

# ---------------------------------------------------------------- 结论

Step '6. 结论'
$finalLog = Shell 'cat /data/local/tmp/idroid-lb.log 2>/dev/null'
if ($finalLog) {
    Say '       宿主收到：' 'DarkGray'
    $finalLog -split "`n" | Select-Object -Last 12 | ForEach-Object { Say ("       " + $_) 'DarkGray' }
} else {
    Say '       宿主什么也没收到' 'DarkGray'
}

Say ''
switch ($verdict) {
    'http'        { Ok 'PASS —— iDroid 里的 127.0.0.1 打到了宿主监听端口，整条链的支点成立。'
                    Say '       可以往下走：编 APK + 编 IPA。' 'Green' }
    'data'        { Ok 'PASS —— 收到了来自 iDroid 的数据（不是标准 HTTP，但连接确实穿过去了）。'
                    Say '       支点成立，可以往下走。' 'Green' }
    'established' { Ok 'PASS（弱证据）—— 出现过 ESTABLISHED 连接，TCP 握手穿过去了，但没读到数据。'
                    Say '       浏览器只做了预连接时会这样。再点一次刷新，或换路径访问确认。' 'Yellow' }
    default {
        Fail 'INCONCLUSIVE —— 宿主没收到任何来自 iDroid 的连接。先排除这三种可能：'
        Say '       a) 你在 iDroid 里其实没发起访问（第 4 步自测通过了，说明探针是好的）' 'Yellow'
        Say '       b) 那个浏览器走了代理，或者被沙箱拦了 127.0.0.1' 'Yellow'
        Say '       c) guest 和宿主不在同一个网络命名空间 → 直通不成立，方案要改' 'Yellow'
        Say ''
        Say '       判别 c) 的办法：iDroid 的 socket 会不会出现在宿主的 /proc/net/tcp 里' 'White'
        Say '         1) adb shell dumpsys package <iDroid包名> | grep userId' 'DarkGray'
        Say '         2) 在 iDroid 里随便联网操作一下' 'DarkGray'
        Say '         3) adb shell cat /proc/net/tcp  然后找 uid 等于第 1 步那个数字的行' 'DarkGray'
        Say '            有新行 → 同一个网络栈（那就不是 c，回去查 b）' 'DarkGray'
        Say '            完全没有 → 独立网络栈，直通不成立' 'DarkGray'
        Say ''
        Say '       如果是 c，改法（README「坑」最后一节已经写了）：' 'White'
        Say '         BridgeService 里把 InetAddress.getByName("127.0.0.1") 换成 null（绑 0.0.0.0），' 'DarkGray'
        Say '         iOS 端地址填手机在局域网里的 IP。' 'DarkGray'
    }
}

Step '7. 收尾'
$pidText = Shell 'cat /data/local/tmp/idroid-lb.pid 2>/dev/null'
if ($pidText -match '^\d+$') { Shell "kill $pidText 2>/dev/null" | Out-Null }
Shell 'pkill -f idroid-lb-listen 2>/dev/null; rm -f /data/local/tmp/idroid-lb.log /data/local/tmp/idroid-lb.pid /data/local/tmp/idroid-lb-listen.sh' | Out-Null
Ok '已停掉监听、清掉设备上的临时文件'
Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue

if ($verdict -eq 'timeout' -or $script:failed) { exit 1 }
exit 0
