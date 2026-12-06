#Requires -RunAsAdministrator
<#
Installs the LM360 custom display driver:
  - pip installs Python dependencies
  - installs the PawnIO kernel driver (LibreHardwareMonitorLib needs it for CPU sensor access)
  - disables DeepCool's factory app autostart
  - registers a hidden, highest-privilege logon Task Scheduler task running pc_display.py

Use -Rotate 180 if the AIO is mounted so the display appears upside down.
#>

param(
    [switch]$SkipPawnIO,
    [switch]$SkipDisableVendorAutostart,
    [ValidateSet(0, 180)]
    [int]$Rotate = 0
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$TaskName = "LM360CustomDisplay"

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    Write-Error "Run this script from an elevated (Administrator) PowerShell prompt."
    exit 1
}

Write-Host "== Installing Python dependencies =="
# Antivirus TLS-scanning (e.g. Avast Web Shield) intercepts HTTPS with its own root cert.
# Windows trusts it system-wide, but pip/Python use their own CA bundle and don't - point
# pip at it explicitly so package downloads don't fail with a cert verification error.
$avastCert = "C:\ProgramData\Avast Software\Avast\wscert.pem"
if (Test-Path $avastCert) {
    Write-Host "Detected Avast TLS interception, using its root cert for pip"
    $env:PIP_CERT = $avastCert
}
python -m pip install --upgrade pip
python -m pip install -r (Join-Path $ScriptDir "requirements.txt")
if ($LASTEXITCODE -ne 0) {
    throw "Python dependency installation failed (exit code $LASTEXITCODE)."
}

if (-not $SkipPawnIO) {
    Write-Host "== Installing PawnIO kernel driver =="
    $pawnioUrl = "https://github.com/namazso/PawnIO.Setup/releases/latest/download/PawnIO_setup.exe"
    $pawnioInstaller = Join-Path $env:TEMP "PawnIO_setup.exe"
    Invoke-WebRequest -Uri $pawnioUrl -OutFile $pawnioInstaller
    $pawnioSetup = Start-Process -FilePath $pawnioInstaller -ArgumentList "-install", "-silent" -Wait -PassThru
    Remove-Item $pawnioInstaller -ErrorAction SilentlyContinue
    if ($pawnioSetup.ExitCode -eq 3010) {
        Write-Warning "Restart Windows to finish installing PawnIO."
    }
    elseif ($pawnioSetup.ExitCode -ne 0) {
        throw "PawnIO installation failed (exit code $($pawnioSetup.ExitCode))."
    }
}
else {
    Write-Host "Skipping PawnIO install (-SkipPawnIO)"
}

if (-not $SkipDisableVendorAutostart) {
    Write-Host "== Disabling DeepCool factory app autostart =="
    $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    if (Test-Path $runKey) {
        Get-Item -Path $runKey | Select-Object -ExpandProperty Property | Where-Object { $_ -match "DeepCool" } | ForEach-Object {
            Write-Host "Removing autostart entry: $_"
            Remove-ItemProperty -Path $runKey -Name $_ -ErrorAction SilentlyContinue
        }
    }
    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match "DeepCool" } | ForEach-Object {
        Write-Host "Disabling scheduled task: $($_.TaskName)"
        Disable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction SilentlyContinue | Out-Null
    }
}
else {
    Write-Host "Skipping vendor autostart removal (-SkipDisableVendorAutostart)"
}

Write-Host "== Registering scheduled task =="
$pythonPath = (Get-Command python).Source
$scriptPath = Join-Path $ScriptDir "pc_display.py"

$taskArgs = "`"$scriptPath`""
if ($Rotate -ne 0) {
    $taskArgs += " --rotate $Rotate"
}

$action = New-ScheduledTaskAction -Execute $pythonPath -Argument $taskArgs -WorkingDirectory $ScriptDir
$trigger = New-ScheduledTaskTrigger -AtLogOn
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Days 0)

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingTask.State -eq "Running") {
    Stop-ScheduledTask -InputObject $existingTask
}
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null

Write-Host "== Starting task now =="
Start-ScheduledTask -TaskName $TaskName

Write-Host ""
Write-Host "Done. '$TaskName' is installed and will start automatically at logon."
Write-Host "Logs: $env:LOCALAPPDATA\LM360Driver\logs\pc_display.log"
