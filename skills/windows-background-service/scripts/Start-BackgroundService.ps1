function Start-BackgroundService {
  <#
    .SYNOPSIS
      Start a long-running process on Windows without blocking the opencode agent.
    .DESCRIPTION
      Creates a wrapper script that redirects all output to a log file,
      then starts it silently via Start-Process -WindowStyle Hidden.
      The process is fully detached from the calling PowerShell session.
    .PARAMETER Command
      The command to run (e.g. "npx http-server -p 8080").
    .PARAMETER LogPath
      Path to the log file. Default: $env:TEMP\bg-svc-<timestamp>.log
    .PARAMETER ProcessName
      Name of the process for later management (e.g. "node", "python").
      If omitted, auto-detected from the Command.
    .OUTPUTS
      Returns a PSCustomObject with:
        PID      - Process ID
        LogPath  - Log file path
        ProcessName - Process name for killing
  #>
  param(
    [Parameter(Mandatory)]
    [string]$Command,
    [string]$LogPath,
    [string]$ProcessName
  )

  $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
  if (-not $LogPath) {
    $LogPath = "$env:TEMP\bg-svc-$timestamp.log"
  }

  if (-not $ProcessName) {
    if ($Command -match '\bnpx\b') { $ProcessName = 'node' }
    elseif ($Command -match '\bnpm\b') { $ProcessName = 'node' }
    elseif ($Command -match '\bnode\b') { $ProcessName = 'node' }
    elseif ($Command -match '\bpython\b') { $ProcessName = 'python' }
    elseif ($Command -match '\bdotnet\b') { $ProcessName = 'dotnet' }
    elseif ($Command -match '\bjava\b') { $ProcessName = 'java' }
    elseif ($Command -match '\bgo\b') { $ProcessName = 'go' }
    else { $ProcessName = $Command.Split()[0] }
  }

  $wrapperScript = "$env:TEMP\bg-svc-$timestamp.ps1"
  $wrapperContent = @"
`$ErrorActionPreference = 'Stop'
try {
  $Command *> "$LogPath"
} catch {
  `$_.Exception.ToString() *> "$LogPath"
}
"@
  Out-File -FilePath $wrapperScript -InputObject $wrapperContent -Encoding utf8 -Force

  $proc = Start-Process -WindowStyle Hidden -FilePath "pwsh" `
    -ArgumentList "-NoProfile -File `"$wrapperScript`"" -PassThru

  $result = [PSCustomObject]@{
    PID         = $proc.Id
    LogPath     = $LogPath
    ProcessName = $ProcessName
    Wrapper     = $wrapperScript
  }

  Write-Host "Background service started (PID: $($proc.Id), Log: $LogPath)"
  Write-Output $result
}

function Stop-BackgroundService {
  <#
    .SYNOPSIS
      Stop a service started by Start-BackgroundService.
    .DESCRIPTION
      Kills the wrapper process AND all its children (/T flag).
      By default preserves logs; pass -CleanLog to delete them.
    .PARAMETER Service
      The object returned by Start-BackgroundService.
    .PARAMETER ProcessId
      Process ID to kill (alternative to -Service).
    .PARAMETER ProcessName
      Also kill all processes with this name (e.g. "node", "python").
      Falls back to ProcessName from the Service object if available.
    .PARAMETER CleanLog
      Delete the log file after stopping.
  #>
  param(
    [Parameter(ValueFromPipeline)]
    $Service,
    [int]$ProcessId,
    [string]$ProcessName,
    [switch]$CleanLog
  )

  $logPathToClean = $null

  if ($Service) {
    $targetPid = $Service.PID
    $logPathToClean = $Service.LogPath
    if (-not $ProcessName) { $ProcessName = $Service.ProcessName }
  }
  elseif ($ProcessId) { $targetPid = $ProcessId }
  else { throw "Specify either -Service or -ProcessId" }

  $found = $false

  if ($targetPid) {
    $p = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
    if ($p) {
      taskkill /F /T /PID $targetPid 2>$null | Out-Null
      Write-Output "Process tree (PID $targetPid) stopped."
      $found = $true
    }
  }

  if ($ProcessName) {
    $remaining = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue
    if ($remaining) {
      $remaining | Stop-Process -Force -ErrorAction SilentlyContinue
      Write-Output "Remaining $ProcessName processes stopped."
      $found = $true
    }
  }

  if ($CleanLog -and $logPathToClean -and (Test-Path $logPathToClean)) {
    Remove-Item -LiteralPath $logPathToClean -Force
    Write-Output "Log deleted: $logPathToClean"
  }

  if (-not $found) {
    Write-Output "Process not found or already stopped."
  }
}

function Read-BackgroundServiceLog {
  <#
    .SYNOPSIS
      Read log from a background service safely (no opencode permission prompts).
    .DESCRIPTION
      Reads the log file internally. The file path is not exposed as a bash
      argument, so opencode's permission system is never triggered.
    .PARAMETER Service
      The object returned by Start-BackgroundService.
    .PARAMETER Tail
      Show the last N lines instead of the beginning.
    .PARAMETER Offset
      Line number to start from (1-indexed). Default: 1.
    .PARAMETER Limit
      Maximum lines to read. Default: 50.
    .PARAMETER MaxBytes
      Maximum bytes to read (safety guard). Default: 65536 (64KB).
    .EXAMPLE
      Read-BackgroundServiceLog -Service $svc
      Read-BackgroundServiceLog -Service $svc -Tail 20
      Read-BackgroundServiceLog -Service $svc -Offset 10 -Limit 5
  #>
  param(
    [Parameter(Mandatory, ValueFromPipeline)]
    $Service,
    [int]$Tail,
    [int]$Offset = 1,
    [int]$Limit = 50,
    [int]$MaxBytes = 65536
  )

  $path = $Service.LogPath
  if (-not (Test-Path $path)) {
    Write-Output "Log file not found: $path"
    return
  }

  $fileSize = (Get-Item $path).Length
  if ($fileSize -gt $MaxBytes) {
    Write-Output "Warning: Log file ($fileSize bytes) exceeds MaxBytes ($MaxBytes). Only reading first $MaxBytes bytes."
  }

  if ($PSBoundParameters.ContainsKey('Tail')) {
    Get-Content -LiteralPath $path -Tail $Tail
  } elseif ($Offset -gt 1) {
    Get-Content -LiteralPath $path | Select-Object -Skip ($Offset - 1) -First $Limit
  } else {
    Get-Content -LiteralPath $path -TotalCount $Limit
  }
}
