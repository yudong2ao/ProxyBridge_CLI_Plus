# ProxyBridge CLI 一键转为 Windows 系统服务脚本 (基于 NSSM)
# 兼容 Windows PowerShell 5.1+，需管理员权限运行

$ErrorActionPreference = "Stop"

# 1. 自动检查并请求管理员权限
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "当前非管理员权限，正在请求提权运行..." -ForegroundColor Yellow
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"" + $PSCommandPath + "`""
    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs
    exit 0
}

$BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$CliExe = Join-Path $BaseDir "ProxyBridge_CLI.exe"
$ProfilePath = Join-Path $BaseDir "Default.pbprofile"
$LocalNssm = Join-Path $BaseDir "nssm.exe"
$LogDir = Join-Path $BaseDir "logs"
$LogFile = Join-Path $LogDir "service.log"
$ServiceName = "ProxyBridgeCLIService"
$DisplayName = "ProxyBridge CLI Service"

if (-not (Test-Path $CliExe)) {
    Write-Host "[错误] 未找到 $CliExe" -ForegroundColor Red
    Read-Host "按回车键退出"
    exit 1
}
if (-not (Test-Path $ProfilePath)) {
    Write-Host "[错误] 未找到配置文件 $ProfilePath" -ForegroundColor Red
    Read-Host "按回车键退出"
    exit 1
}

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host " 正在准备将 ProxyBridge_CLI 注册为 Windows 系统服务" -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan

# 2. 清理可能冲突的驱动服务、旧进程、Run 自启与计划任务
Write-Host "[1/5] 检查并停用可能冲突的代理服务与进程..."
foreach ($procName in @("ProxyBridge", "ProxyBridge_CLI")) {
    $procs = Get-Process -Name $procName -ErrorAction SilentlyContinue
    if ($procs) {
        Write-Host "  - 停止运行中的进程: $procName"
        Stop-Process -Name $procName -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }
}

foreach ($conflictSvc in @("ProxyBridgeSvc", "ProxiFyreService")) {
    $svc = Get-Service -Name $conflictSvc -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -eq "Running") {
            Write-Host "  - 停止互斥服务: $conflictSvc"
            Stop-Service -Name $conflictSvc -Force -ErrorAction SilentlyContinue
        }
        Write-Host "  - 将互斥服务设为手动启动: $conflictSvc"
        Set-Service -Name $conflictSvc -StartupType Manual -ErrorAction SilentlyContinue
    }
}

$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
if (Test-Path $runKey) {
    $runProp = Get-ItemProperty -Path $runKey -Name "ProxyBridge" -ErrorAction SilentlyContinue
    if ($runProp) {
        Write-Host "  - 清理注册表旧自启项: HKCU\...\Run\ProxyBridge"
        Remove-ItemProperty -Path $runKey -Name "ProxyBridge" -ErrorAction SilentlyContinue
    }
}

$oldTask = Get-ScheduledTask -TaskName "ProxyBridge_Silent_Autostart" -ErrorAction SilentlyContinue
if ($oldTask) {
    Write-Host "  - 移除旧版计划任务: ProxyBridge_Silent_Autostart"
    Unregister-ScheduledTask -TaskName "ProxyBridge_Silent_Autostart" -Confirm:$false -ErrorAction SilentlyContinue
}

# 3. 查找或通过 winget 安装 NSSM，并拷贝到本目录防止路径失效
Write-Host "[2/5] 查找或安装 NSSM..."
function Find-NssmBinary {
    if (Test-Path $LocalNssm) {
        return $LocalNssm
    }
    $cmd = Get-Command "nssm.exe" -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Path $cmd.Source)) {
        $item = Get-Item $cmd.Source
        if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            return $cmd.Source
        }
    }
    $searchRoots = @(
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"),
        "C:\ProgramData\chocolatey\lib",
        "C:\Program Files\nssm",
        "C:\tools"
    )
    foreach ($root in $searchRoots) {
        if (Test-Path $root) {
            $found = Get-ChildItem -Path $root -Recurse -Filter "nssm.exe" -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match "win64" } |
                Select-Object -First 1
            if (-not $found) {
                $found = Get-ChildItem -Path $root -Recurse -Filter "nssm.exe" -ErrorAction SilentlyContinue |
                    Select-Object -First 1
            }
            if ($found) {
                return $found.FullName
            }
        }
    }
    return $null
}

$foundNssm = Find-NssmBinary
if (-not $foundNssm) {
    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if (-not $winget) {
        Write-Host "[错误] 未找到 NSSM，且系统无 winget.exe，请手动将 64 位 nssm.exe 放到 $BaseDir 后重试。" -ForegroundColor Red
        Read-Host "按回车键退出"
        exit 1
    }
    Write-Host "  - 正在通过 winget 安装 NSSM.NSSM..."
    & winget.exe install --id NSSM.NSSM -e --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[错误] winget 安装 NSSM 失败（退出码 $LASTEXITCODE）。请手动下载 nssm.exe 放到 $BaseDir。" -ForegroundColor Red
        Read-Host "按回车键退出"
        exit 1
    }
    $foundNssm = Find-NssmBinary
}

if (-not $foundNssm) {
    Write-Host "[错误] 安装后仍未定位到 nssm.exe，请手动放入 $BaseDir 后重试。" -ForegroundColor Red
    Read-Host "按回车键退出"
    exit 1
}

if ($foundNssm -ne $LocalNssm) {
    Copy-Item -Path $foundNssm -Destination $LocalNssm -Force
    Write-Host "  - 已复制 nssm.exe 至本地目录: $LocalNssm"
}

# 4. 移除已有的同名服务并重新安装配置
Write-Host "[3/5] 注册并配置服务 $ServiceName..."
if (-not (Test-Path $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
}

$existing = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "  - 检测到已有同名服务，先停止并清理重建..."
    & $LocalNssm stop $ServiceName | Out-Null
    Start-Sleep -Seconds 2
    & $LocalNssm remove $ServiceName confirm | Out-Null
    Start-Sleep -Seconds 1
}

& $LocalNssm install $ServiceName $CliExe
if ($LASTEXITCODE -ne 0) {
    Write-Host "[错误] nssm install 执行失败（退出码 $LASTEXITCODE）" -ForegroundColor Red
    Read-Host "按回车键退出"
    exit 1
}

$appArgs = "--profile `"" + $ProfilePath + "`" --verbose 1"
& $LocalNssm set $ServiceName AppParameters $appArgs | Out-Null
& $LocalNssm set $ServiceName AppDirectory $BaseDir | Out-Null
& $LocalNssm set $ServiceName DisplayName $DisplayName | Out-Null
& $LocalNssm set $ServiceName Description "ProxyBridge CLI 静默后台代理服务 (加载 Default.pbprofile)" | Out-Null
& $LocalNssm set $ServiceName Start SERVICE_AUTO_START | Out-Null
& $LocalNssm set $ServiceName ObjectName LocalSystem | Out-Null
& $LocalNssm set $ServiceName AppStdout $LogFile | Out-Null
& $LocalNssm set $ServiceName AppStderr $LogFile | Out-Null
& $LocalNssm set $ServiceName AppRotateFiles 1 | Out-Null
& $LocalNssm set $ServiceName AppRotateOnline 1 | Out-Null
& $LocalNssm set $ServiceName AppRotateBytes 1048576 | Out-Null
& $LocalNssm set $ServiceName AppExit Default Restart | Out-Null
& $LocalNssm set $ServiceName AppRestartDelay 5000 | Out-Null
& $LocalNssm set $ServiceName AppStopMethodConsole 5000 | Out-Null
& $LocalNssm set $ServiceName AppStopMethodWindow 0 | Out-Null
& $LocalNssm set $ServiceName AppStopMethodThreads 0 | Out-Null

# 5. 启动并校验状态
Write-Host "[4/5] 启动服务 $ServiceName..."
& $LocalNssm start $ServiceName
Start-Sleep -Seconds 2

Write-Host "[5/5] 校验服务运行状态..."
$finalSvc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($finalSvc -and $finalSvc.Status -eq "Running") {
    Write-Host ""
    Write-Host "[成功] $ServiceName 已安装为开机自启系统服务并正在运行！" -ForegroundColor Green
    Write-Host "  - 服务名称: $ServiceName"
    Write-Host "  - 配置文件: $ProfilePath"
    Write-Host "  - 日志位置: $LogFile"
    Write-Host ""
    Write-Host "提示：如果昨天的新版 ProxyBridge (C:\Program Files\ProxyBridge) 尚未卸载，建议通过系统设置或 uninst.exe 卸载，保持环境干净。" -ForegroundColor Gray
} else {
    Write-Host "[警告] 服务未处于 Running 状态，请检查日志: $LogFile" -ForegroundColor Red
}

Read-Host "按回车键退出"