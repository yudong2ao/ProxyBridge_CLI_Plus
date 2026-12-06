# ProxyBridge CLI 系统服务卸载脚本
# 兼容 Windows PowerShell 5.1+，需管理员权限运行

$ErrorActionPreference = "Stop"

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "当前非管理员权限，正在请求提权运行..." -ForegroundColor Yellow
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"" + $PSCommandPath + "`""
    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs
    exit 0
}

$BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$LocalNssm = Join-Path $BaseDir "nssm.exe"
$ServiceName = "ProxyBridgeCLIService"

$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "未检测到服务 $ServiceName，无需卸载。" -ForegroundColor Yellow
    Read-Host "按回车键退出"
    exit 0
}

Write-Host "正在停止服务 $ServiceName..."
if ($svc.Status -eq "Running") {
    if (Test-Path $LocalNssm) {
        & $LocalNssm stop $ServiceName | Out-Null
    } else {
        Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2
}

Write-Host "正在移除服务 $ServiceName..."
if (Test-Path $LocalNssm) {
    & $LocalNssm remove $ServiceName confirm
} else {
    & sc.exe delete $ServiceName
}

Start-Sleep -Seconds 1
$check = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $check) {
    Write-Host "[成功] 已彻底卸载服务 $ServiceName。" -ForegroundColor Green
} else {
    Write-Host "[提示] 服务可能处于待删除状态，重启或关闭占用后生效。" -ForegroundColor Yellow
}

Read-Host "按回车键退出"