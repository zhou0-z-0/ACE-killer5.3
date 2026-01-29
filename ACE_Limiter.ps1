# ACE 反作弊进程资源限制脚本 v3.0
# 目标：最大限度限制磁盘IO，同时确保ACE进程存活不被误判

# ========== 自动提升管理员权限 ==========
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "正在请求管理员权限..." -ForegroundColor Yellow
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

# 配置文件
$script:ConfigFile = "$PSScriptRoot\ACE_Limiter_Config.json"

# 默认配置（激进但安全）
$script:Config = @{
    TargetProcesses = @("SGuard64", "SGuardSvc64", "ACE-Guard", "SGuardwnd", "ACE-Base")
    CPUPriority = "Idle"           # 最低CPU优先级
    IOPriority = 0                 # 最低IO优先级（极低）
    MaxCPUCores = 1                # 只用1个核心
    CheckIntervalSeconds = 5       # 频繁检查
    EnableLogging = $true
    LogPath = "$env:TEMP\ACE_Limiter.log"
}

# 加载配置
function Load-Config {
    if (Test-Path $script:ConfigFile) {
        try {
            $loaded = Get-Content $script:ConfigFile -Raw | ConvertFrom-Json
            $script:Config.CPUPriority = $loaded.CPUPriority
            $script:Config.IOPriority = $loaded.IOPriority
            $script:Config.MaxCPUCores = $loaded.MaxCPUCores
            $script:Config.CheckIntervalSeconds = $loaded.CheckIntervalSeconds
            if ($loaded.TargetProcesses) { $script:Config.TargetProcesses = $loaded.TargetProcesses }
            Write-Host "[✓] 已加载上次配置" -ForegroundColor Green
            return $true
        } catch {
            Write-Host "[!] 配置文件损坏，将使用默认配置" -ForegroundColor Yellow
        }
    }
    return $false
}

# 保存配置
function Save-Config {
    try {
        $script:Config | ConvertTo-Json | Set-Content $script:ConfigFile -Encoding UTF8
        Write-Host "[✓] 配置已保存" -ForegroundColor Green
    } catch {
        Write-Host "[!] 保存配置失败" -ForegroundColor Red
    }
}

# 用户交互配置
function Get-UserConfig {
    Clear-Host
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "   ACE 限制器 v3.0 - 配置向导" -ForegroundColor Green
    Write-Host "   目标：保护SSD + 确保ACE存活" -ForegroundColor Green
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host ""
    
    # CPU优先级
    Write-Host "【1/4】设置 CPU 优先级" -ForegroundColor Yellow
    Write-Host "  1 = Idle (最低，推荐！几乎不占CPU)" -ForegroundColor White
    Write-Host "  2 = BelowNormal (低于正常)" -ForegroundColor Gray
    Write-Host "  3 = Normal (正常，不限制)" -ForegroundColor DarkGray
    $priority = Read-Host "请选择 [1-3，默认1]"
    switch ($priority) {
        "2" { $script:Config.CPUPriority = "BelowNormal" }
        "3" { $script:Config.CPUPriority = "Normal" }
        default { $script:Config.CPUPriority = "Idle" }
    }
    Write-Host "  → 已设置：$($script:Config.CPUPriority)" -ForegroundColor Green
    Write-Host ""
    
    # IO优先级
    Write-Host "【2/4】设置 磁盘IO 优先级 (重点保护SSD)" -ForegroundColor Yellow
    Write-Host "  0 = Very Low (极低，推荐！大幅减少磁盘写入)" -ForegroundColor White
    Write-Host "  1 = Low (低)" -ForegroundColor Gray
    Write-Host "  2 = Normal (正常)" -ForegroundColor DarkGray
    Write-Host "  3 = High (高，不限制)" -ForegroundColor DarkGray
    $io = Read-Host "请选择 [0-3，默认0]"
    $script:Config.IOPriority = if ($io -match '^[0-3]$') { [int]$io } else { 0 }
    Write-Host "  → 已设置：$(@('Very Low','Low','Normal','High')[$script:Config.IOPriority])" -ForegroundColor Green
    Write-Host ""
    
    # CPU核心数
    $totalCores = [Environment]::ProcessorCount
    Write-Host "【3/4】设置 最多使用的CPU核心数 (系统共 $totalCores 核)" -ForegroundColor Yellow
    Write-Host "  1 = 只用1核 (推荐！最省资源)" -ForegroundColor White
    Write-Host "  2 = 使用2核 (性能平衡)" -ForegroundColor Gray
    Write-Host "  4 = 使用4核 (较宽松)" -ForegroundColor DarkGray
    $cores = Read-Host "请输入核心数 [1-$totalCores，默认1]"
    $script:Config.MaxCPUCores = if ($cores -match '^\d+$' -and [int]$cores -le $totalCores -and [int]$cores -ge 1) { 
        [int]$cores 
    } else { 
        1 
    }
    Write-Host "  → 已设置：$($script:Config.MaxCPUCores) 个核心" -ForegroundColor Green
    Write-Host ""
    
    # 检查间隔
    Write-Host "【4/4】设置 检查间隔（秒）" -ForegroundColor Yellow
    Write-Host "  较小值 = 更及时限制，但占用更多资源" -ForegroundColor Gray
    Write-Host "  推荐：5-8秒" -ForegroundColor Gray
    $interval = Read-Host "请输入间隔秒数 [3-60，默认5]"
    $script:Config.CheckIntervalSeconds = if ($interval -match '^\d+$' -and [int]$interval -ge 3 -and [int]$interval -le 60) { 
        [int]$interval 
    } else { 
        5 
    }
    Write-Host "  → 已设置：$($script:Config.CheckIntervalSeconds) 秒" -ForegroundColor Green
    Write-Host ""
    
    # 确认
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "【配置汇总】" -ForegroundColor Yellow
    Write-Host "  CPU优先级：$($script:Config.CPUPriority)" -ForegroundColor White
    Write-Host "  IO优先级： $(@('Very Low (极低)','Low (低)','Normal (正常)','High (高)')[$script:Config.IOPriority])" -ForegroundColor White
    Write-Host "  CPU核心：  $($script:Config.MaxCPUCores) 个" -ForegroundColor White
    Write-Host "  检查间隔： $($script:Config.CheckIntervalSeconds) 秒" -ForegroundColor White
    Write-Host "  目标进程： $($script:Config.TargetProcesses -join ', ')" -ForegroundColor White
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "提示：配置会自动保存，下次启动直接使用" -ForegroundColor Gray
    Write-Host ""
    
    $confirm = Read-Host "确认并启动？[Y/n]"
    if ($confirm -eq "n" -or $confirm -eq "N") {
        Write-Host "已取消" -ForegroundColor Yellow
        Start-Sleep -Seconds 2
        exit
    }
    
    Save-Config
}

# 日志函数
function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "HH:mm:ss"
    $logMessage = "[$timestamp][$Level] $Message"
    
    $color = switch ($Level) {
        "ERROR" { "Red" }
        "WARN"  { "Yellow" }
        "OK"    { "Green" }
        "SAFE"  { "Magenta" }
        default { "Cyan" }
    }
    Write-Host $logMessage -ForegroundColor $color
    
    if ($script:Config.EnableLogging) {
        $fullLog = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $logMessage"
        Add-Content -Path $script:Config.LogPath -Value $fullLog -ErrorAction SilentlyContinue
    }
}

# 设置IO优先级（Windows API）
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public class ProcessIOPriority {
    [DllImport("ntdll.dll", SetLastError = true)]
    public static extern int NtSetInformationProcess(
        IntPtr processHandle,
        int processInformationClass,
        ref int processInformation,
        int processInformationLength
    );
    
    public static bool SetIOPriority(IntPtr handle, int priority) {
        try {
            int ioPriority = priority;
            return NtSetInformationProcess(handle, 33, ref ioPriority, 4) == 0;
        } catch { return false; }
    }
}
"@ -ErrorAction SilentlyContinue

# 计算CPU亲和性掩码（PS5.1兼容写法）
function Get-AffinityMask {
    param([int]$MaxCores)
    $total = [Environment]::ProcessorCount
    $use = [Math]::Min($MaxCores, $total)
    if ($total -le 2) { return [IntPtr]1 }
    
    $mask = 0
    for ($i = 0; $i -lt $use; $i++) {
        $mask = $mask -bor (1 -shl ($total - 1 - $i))
    }
    return [IntPtr]$mask
}

# 检查进程健康
function Test-ProcessAlive {
    param($Process)
    try {
        $Process.Refresh()
        return (-not $Process.HasExited) -and ($null -ne $Process.Handle)
    } catch {
        return $false
    }
}

# 限制进程（激进但安全）
function Limit-Process {
    param($Process)
    
    $name = $Process.ProcessName
    $pid = $Process.Id
    
    # 预检查：进程必须健康
    if (-not (Test-ProcessAlive -Process $Process)) {
        Write-Log "跳过不健康进程 $name (PID:$pid)" "WARN"
        return
    }
    
    $anyChange = $false
    
    # === 第1步：设置IO优先级 ===
    try {
        $handle = $Process.Handle
        if ([ProcessIOPriority]::SetIOPriority($handle, $script:Config.IOPriority)) {
            $ioName = @("Very Low","Low","Normal","High")[$script:Config.IOPriority]
            Write-Log "磁盘IO → $ioName | $name (PID:$pid)" "OK"
            $anyChange = $true
        }
    } catch {
        Write-Log "IO设置失败: $name - $($_.Exception.Message)" "WARN"
    }
    
    Start-Sleep -Milliseconds 50
    if (-not (Test-ProcessAlive -Process $Process)) {
        Write-Log "[严重] 进程在IO限制后退出: $name" "ERROR"
        return
    }
    
    # === 第2步：设置CPU亲和性 ===
    try {
        $affinity = Get-AffinityMask -MaxCores $script:Config.MaxCPUCores
        if ($Process.ProcessorAffinity -ne $affinity) {
            $Process.ProcessorAffinity = $affinity
            Write-Log "CPU核心 → 最后$($script:Config.MaxCPUCores)个 | $name (PID:$pid)" "OK"
            $anyChange = $true
        }
    } catch {
        Write-Log "亲和性设置失败: $name - $($_.Exception.Message)" "WARN"
    }
    
    Start-Sleep -Milliseconds 50
    if (-not (Test-ProcessAlive -Process $Process)) {
        Write-Log "[严重] 进程在亲和性限制后退出: $name" "ERROR"
        return
    }
    
    # === 第3步：设置CPU优先级 ===
    try {
        $targetPriority = [System.Diagnostics.ProcessPriorityClass]::$($script:Config.CPUPriority)
        if ($Process.PriorityClass -ne $targetPriority) {
            $Process.PriorityClass = $targetPriority
            Write-Log "CPU优先级 → $($script:Config.CPUPriority) | $name (PID:$pid)" "OK"
            $anyChange = $true
        }
    } catch {
        Write-Log "优先级设置失败: $name - $($_.Exception.Message)" "WARN"
    }
    
    Start-Sleep -Milliseconds 100
    if (Test-ProcessAlive -Process $Process) {
        if ($anyChange) {
            Write-Log "[安全确认] $name 运行正常 ✓" "SAFE"
        }
    } else {
        Write-Log "[严重警告] $name 已退出！请降低限制强度" "ERROR"
    }
}

# 主监控循环
function Start-Monitoring {
    Clear-Host
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  ACE 限制器 v3.0 已启动" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Log "目标: 最大限度保护SSD + 确保ACE存活"
    Write-Log "CPU优先级: $($script:Config.CPUPriority)"
    Write-Log "IO优先级: $(@('Very Low','Low','Normal','High')[$script:Config.IOPriority]) (数值: $($script:Config.IOPriority))"
    Write-Log "CPU核心数: $($script:Config.MaxCPUCores)"
    Write-Log "检查间隔: $($script:Config.CheckIntervalSeconds)秒"
    Write-Log "监控进程: $($script:Config.TargetProcesses -join ', ')"
    if ($script:Config.EnableLogging) {
        Write-Log "日志位置: $($script:Config.LogPath)"
    }
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "提示：按 Ctrl+C 停止监控" -ForegroundColor Yellow
    Write-Host "提示：如果ACE频繁退出，请重新运行并降低限制" -ForegroundColor Yellow
    Write-Host ""
    
    $processed = @{}
    $loopCount = 0
    
    while ($true) {
        $foundAny = $false
        
        foreach ($procName in $script:Config.TargetProcesses) {
            $processes = Get-Process -Name $procName -ErrorAction SilentlyContinue
            
            foreach ($proc in $processes) {
                $foundAny = $true
                
                if (-not $processed.ContainsKey($proc.Id)) {
                    Write-Host ""
                    Write-Log "发现新进程: $procName (PID:$($proc.Id))" "INFO"
                    Limit-Process -Process $proc
                    $processed[$proc.Id] = $true
                }
            }
        }
        
        $currentPIDs = (Get-Process -Name $script:Config.TargetProcesses -ErrorAction SilentlyContinue).Id
        $processed.Keys | Where-Object { $_ -notin $currentPIDs } | ForEach-Object {
            $processed.Remove($_)
        }
        
        $loopCount++
        if ($loopCount -ge 20) {
            $loopCount = 0
            $total = @((Get-Process -Name $script:Config.TargetProcesses -ErrorAction SilentlyContinue)).Count
            if ($total -gt 0) {
                Write-Host ""
                Write-Log "[健康检查] ACE进程正常运行中 ($total 个进程)" "SAFE"
            }
        }
        
        if (-not $foundAny) {
            Write-Host "." -NoNewline -ForegroundColor DarkGray
        }
        
        Start-Sleep -Seconds $script:Config.CheckIntervalSeconds
    }
}

# ========== 主程序 ==========
Clear-Host
$hasConfig = Load-Config
if (-not $hasConfig) { Get-UserConfig } else {
    Write-Host ""
    Write-Host "发现已保存的配置，是否使用？" -ForegroundColor Yellow
    Write-Host "  [Y] 使用上次配置并启动" -ForegroundColor White
    Write-Host "  [N] 重新配置" -ForegroundColor Gray
    $choice = Read-Host "请选择 [Y/n]"
    if ($choice -eq "n" -or $choice -eq "N") { Get-UserConfig }
}
try { Start-Monitoring } catch {
    Write-Log "程序异常: $($_.Exception.Message)" "ERROR"
    Write-Host ""
    Write-Host "按任意键退出..." -ForegroundColor Yellow
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}
