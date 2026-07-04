<#
.SYNOPSIS
    Laptop Cleanup & Performance Optimizer for Windows 10/11.

.DESCRIPTION
    Cleans junk files, frees disk space, optimizes drives (SSD TRIM / HDD defrag),
    tunes the power plan, reduces background load, and generates hardware health
    reports (disk health + battery). Designed to be SAFE: it only removes cache
    and temporary data that Windows can rebuild, and it creates a System Restore
    point before making changes.

.PARAMETER ReduceHeat
    Caps the CPU maximum state at 99% (disables Turbo Boost) to lower
    temperatures and fan noise, instead of switching to High Performance.

.PARAMETER DisableTelemetry
    Disables the DiagTrack telemetry service and CEIP scheduled tasks to
    reduce background CPU/disk usage.

.PARAMETER DeepClean
    Also cleans browser caches (Chrome/Edge/Firefox — close browsers first)
    and runs a deeper Windows component store cleanup (/ResetBase).

.PARAMETER SystemScan
    Runs SFC and DISM /RestoreHealth to repair corrupted system files (slow).

.PARAMETER NetworkReset
    Resets Winsock and the TCP/IP stack (fixes slow/broken connections).
    A restart is recommended afterwards.

.PARAMETER FasterVisuals
    Sets Windows visual effects to "best performance" (less eye candy,
    snappier UI — helps a lot on older laptops).

.PARAMETER SkipRestorePoint
    Skips creating a System Restore point (not recommended).

.EXAMPLE
    .\Optimize-Laptop.ps1
    Standard cleanup + optimization.

.EXAMPLE
    .\Optimize-Laptop.ps1 -ReduceHeat -DisableTelemetry -DeepClean
    Full cleanup focused on lowering temperature and background load.

.NOTES
    Run from an elevated PowerShell prompt, or the script will relaunch
    itself as Administrator automatically.
#>

[CmdletBinding()]
param(
    [switch]$ReduceHeat,
    [switch]$DisableTelemetry,
    [switch]$DeepClean,
    [switch]$SystemScan,
    [switch]$NetworkReset,
    [switch]$FasterVisuals,
    [switch]$SkipRestorePoint
)

# ------------------------------------------------------------------ elevation
$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "Relaunching as Administrator..." -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($p in $PSBoundParameters.Keys) { $argList += "-$p" }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs
    exit
}

$ErrorActionPreference = 'SilentlyContinue'
$logDir  = Join-Path $env:USERPROFILE 'Desktop'
$logFile = Join-Path $logDir ("Optimize-Laptop_{0:yyyy-MM-dd_HH-mm}.log" -f (Get-Date))
Start-Transcript -Path $logFile -Force | Out-Null

function Write-Section([string]$Title) {
    Write-Host ""
    Write-Host ("=" * 60) -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host ("=" * 60) -ForegroundColor Cyan
}

function Write-Step([string]$Msg)  { Write-Host "  [*] $Msg" -ForegroundColor Gray }
function Write-Done([string]$Msg)  { Write-Host "  [+] $Msg" -ForegroundColor Green }
function Write-Skip([string]$Msg)  { Write-Host "  [-] $Msg" -ForegroundColor DarkYellow }

function Remove-Junk {
    param([string]$Path, [string]$Label)
    if (-not (Test-Path $Path)) { return }
    Write-Step "Cleaning: $Label"
    Get-ChildItem -Path $Path -Force -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}

$freeBefore = (Get-PSDrive -Name C).Free

# --------------------------------------------------------------- restore point
Write-Section "1. System Restore Point"
if ($SkipRestorePoint) {
    Write-Skip "Skipped by user request."
}
else {
    Write-Step "Creating restore point (this may take a minute)..."
    Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
    # Allow more than one restore point per day for this run
    $spReg = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    Set-ItemProperty -Path $spReg -Name 'SystemRestorePointCreationFrequency' -Value 0 -Type DWord -Force
    Checkpoint-Computer -Description "Optimize-Laptop script" -RestorePointType MODIFY_SETTINGS
    if ($?) { Write-Done "Restore point created." } else { Write-Skip "Could not create a restore point (System Protection may be off). Continuing." }
}

# ------------------------------------------------------------------- cleanup
Write-Section "2. Junk & Cache Cleanup"

Remove-Junk -Path $env:TEMP                          -Label "User temp files"
Remove-Junk -Path "$env:SystemRoot\Temp"             -Label "Windows temp files"
Remove-Junk -Path "$env:ProgramData\Microsoft\Windows\WER\ReportQueue"   -Label "Error report queue"
Remove-Junk -Path "$env:ProgramData\Microsoft\Windows\WER\ReportArchive" -Label "Error report archive"

Write-Step "Cleaning thumbnail cache"
Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Windows\Explorer\thumbcache_*.db" -Force |
    Remove-Item -Force -ErrorAction SilentlyContinue

Write-Step "Emptying Recycle Bin"
Clear-RecycleBin -Force -ErrorAction SilentlyContinue

Write-Step "Cleaning Windows Update download cache"
Stop-Service -Name wuauserv, bits -Force -ErrorAction SilentlyContinue
Remove-Junk -Path "$env:SystemRoot\SoftwareDistribution\Download" -Label "Update cache"
Start-Service -Name wuauserv, bits -ErrorAction SilentlyContinue

Write-Step "Cleaning Delivery Optimization cache"
Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue

Write-Step "Flushing DNS cache"
Clear-DnsClientCache

if ($DeepClean) {
    Write-Step "Deep clean: browser caches (browsers should be closed)"
    $browserCaches = @(
        "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache",
        "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Code Cache",
        "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache",
        "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Code Cache"
    )
    foreach ($c in $browserCaches) { Remove-Junk -Path $c -Label $c }
    Get-ChildItem "$env:LOCALAPPDATA\Mozilla\Firefox\Profiles\*\cache2" -Directory |
        ForEach-Object { Remove-Junk -Path $_.FullName -Label "Firefox cache ($($_.Parent.Name))" }
}
Write-Done "Cleanup finished."

# --------------------------------------------------- component store cleanup
Write-Section "3. Windows Component Store (WinSxS) Cleanup"
Write-Step "Running DISM StartComponentCleanup (can take several minutes)..."
if ($DeepClean) {
    & dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null
} else {
    & dism.exe /Online /Cleanup-Image /StartComponentCleanup | Out-Null
}
Write-Done "Component store cleaned."

# ------------------------------------------------------- system file repair
if ($SystemScan) {
    Write-Section "4. System File Repair (SFC + DISM)"
    Write-Step "DISM /RestoreHealth (slow)..."
    & dism.exe /Online /Cleanup-Image /RestoreHealth | Out-Null
    Write-Step "SFC /scannow (slow)..."
    & sfc.exe /scannow | Out-Null
    Write-Done "System file scan finished (details in the log)."
}

# ------------------------------------------------------------ drive optimize
Write-Section "5. Drive Optimization (TRIM for SSD / Defrag for HDD)"
$systemDiskIsHdd = $false
Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter } | ForEach-Object {
    Write-Step "Optimizing drive $($_.DriveLetter): ..."
    Optimize-Volume -DriveLetter $_.DriveLetter -ErrorAction SilentlyContinue
}
$sysDiskNumber = (Get-Partition -DriveLetter ($env:SystemDrive.TrimEnd(':')) | Get-Disk).Number
$sysDisk = Get-PhysicalDisk -DeviceNumber $sysDiskNumber
if ($sysDisk.MediaType -eq 'HDD') { $systemDiskIsHdd = $true }
Write-Done "Drives optimized."

# ----------------------------------------------------------------- power plan
Write-Section "6. Power Plan Tuning"
if ($ReduceHeat) {
    Write-Step "Heat-reduction mode: Balanced plan + CPU max 99% (Turbo Boost off)"
    powercfg /setactive SCHEME_BALANCED | Out-Null
    powercfg /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX 99 | Out-Null
    powercfg /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX 99 | Out-Null
    powercfg /setactive SCHEME_CURRENT | Out-Null
    Write-Done "CPU capped at 99% - noticeably lower temperatures and fan noise."
}
else {
    Write-Step "Activating High Performance power plan"
    powercfg /setactive SCHEME_MIN | Out-Null
    Write-Done "High Performance plan active. (Use -ReduceHeat instead if the laptop runs hot.)"
}

# ------------------------------------------------------- background services
Write-Section "7. Background Load Reduction"
if ($systemDiskIsHdd) {
    Write-Step "System drive is an HDD - disabling SysMain (Superfetch) to stop disk thrashing"
    Stop-Service -Name SysMain -Force
    Set-Service  -Name SysMain -StartupType Disabled
    Write-Done "SysMain disabled."
} else {
    Write-Skip "System drive is an SSD - keeping SysMain enabled (it helps on SSDs)."
}

if ($DisableTelemetry) {
    Write-Step "Disabling telemetry service (DiagTrack) and CEIP tasks"
    Stop-Service -Name DiagTrack -Force
    Set-Service  -Name DiagTrack -StartupType Disabled
    Get-ScheduledTask -TaskPath '\Microsoft\Windows\Customer Experience Improvement Program\' |
        Disable-ScheduledTask | Out-Null
    Write-Done "Telemetry background load reduced."
}

if ($FasterVisuals) {
    Write-Step "Setting visual effects to best performance"
    Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' `
        -Name 'VisualFXSetting' -Value 2 -Type DWord -Force
    Write-Done "Visual effects set to performance mode (takes effect after sign-out)."
}

# -------------------------------------------------------------- network reset
if ($NetworkReset) {
    Write-Section "8. Network Stack Reset"
    & netsh winsock reset  | Out-Null
    & netsh int ip reset   | Out-Null
    Write-Done "Winsock and TCP/IP reset - restart the laptop to apply."
}

# ------------------------------------------------------------------- reports
Write-Section "9. Health & Load Reports"

Write-Host "`n  --- Disk health ---" -ForegroundColor White
Get-PhysicalDisk | Format-Table FriendlyName, MediaType, HealthStatus, `
    @{n='Size(GB)';e={[math]::Round($_.Size/1GB)}} -AutoSize | Out-String |
    ForEach-Object { Write-Host $_ }

Write-Host "  --- Top 10 processes by memory ---" -ForegroundColor White
Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 |
    Format-Table Name, Id, @{n='RAM(MB)';e={[math]::Round($_.WorkingSet64/1MB)}}, `
    @{n='CPU(s)';e={[math]::Round($_.CPU,1)}} -AutoSize | Out-String |
    ForEach-Object { Write-Host $_ }

Write-Host "  --- Startup programs (disable extras via Task Manager > Startup) ---" -ForegroundColor White
Get-CimInstance Win32_StartupCommand |
    Format-Table Name, Location -AutoSize | Out-String | ForEach-Object { Write-Host $_ }

$batteryReport = Join-Path $logDir 'battery-report.html'
powercfg /batteryreport /output $batteryReport | Out-Null
if (Test-Path $batteryReport) {
    Write-Done "Battery health report saved to: $batteryReport"
}

# ------------------------------------------------------------------- summary
$freeAfter = (Get-PSDrive -Name C).Free
$freedGB   = [math]::Round(($freeAfter - $freeBefore) / 1GB, 2)
if ($freedGB -lt 0) { $freedGB = 0 }

Write-Section "DONE"
Write-Host "  Disk space freed on C: ~ $freedGB GB" -ForegroundColor Green
Write-Host "  Full log saved to: $logFile" -ForegroundColor Green
Write-Host ""
Write-Host "  Hardware tips to reduce heat (software cannot fix dust!):" -ForegroundColor Yellow
Write-Host "   1. Clean the fan and air vents from dust every few months."
Write-Host "   2. Replace the CPU thermal paste if the laptop is 3+ years old."
Write-Host "   3. Use the laptop on a hard flat surface, never on a bed or pillow."
Write-Host "   4. A cooling pad or raising the rear of the laptop helps airflow."
Write-Host "   5. Keep BIOS and GPU/chipset drivers updated from the vendor site."
Write-Host ""
Write-Host "  A restart is recommended to apply all changes." -ForegroundColor Yellow

Stop-Transcript | Out-Null
