#Requires -Version 5.1
<#
  为当前终端会话开启 PowerShell 转录（Transcript）。

  行为：
    - 日志目录 = <仓库根>\logs，仓库根由本脚本位置推导（..\ 上一级）
    - 文件名   = yyyy-M-d.log，例如 2026-12-4.log（月/日不补零）
    - 追加写入：同一天多次开会话，内容累积到同一个文件
    - 若主文件已被另一个终端占用，退化为 yyyy-M-d-2.log … -9.log，保证不丢日志

  由 .vscode/settings.json 的 terminal profile 在每次新开终端时自动调用。
  手动启用：在 PowerShell 里执行  & <repo>\scripts\start-log.ps1
#>

$ErrorActionPreference = 'Stop'

# 幂等：VS Code 的 terminal profile 与 PowerShell 的 $PROFILE 可能都会调用本脚本，
# 同一会话里重复 Start-Transcript 会报错并退化到 -2.log，这里直接跳过。
try {
    $existing = Get-Transcript -ErrorAction Stop
    if ($existing -and $existing.Count -gt 0) { return }
} catch {
    # 老版本没有 Get-Transcript，忽略即可
}

# 仓库根 = scripts\ 的上一级
$root = Split-Path -Parent $PSScriptRoot
$logDir = Join-Path $root 'logs'
if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
}

# 月/日不补零，与用户要求的 2026-12-4.log 一致
$stamp = Get-Date -Format 'yyyy-M-d'

$started = $false

# 主文件
try {
    Start-Transcript -Path (Join-Path $logDir "$stamp.log") -Append | Out-Null
    Write-Host "[log] recording -> logs\$stamp.log" -ForegroundColor DarkGray
    $started = $true
} catch {
    # 已被同一天的另一个终端占用：退化到带序号的副本
    for ($i = 2; $i -le 9; $i++) {
        $alt = Join-Path $logDir "$stamp-$i.log"
        try {
            Start-Transcript -Path $alt -Append | Out-Null
            Write-Host "[log] main log busy, this session -> logs\$stamp-$i.log" -ForegroundColor DarkYellow
            $started = $true
            break
        } catch {
            # 继续试下一个序号
        }
    }
}

if (-not $started) {
    Write-Host "[log] cannot create log file (too many concurrent terminals?)" -ForegroundColor Red
}


