---
name: windows-background-service
description: >
  How to start long-running background services (dev servers, http-server, build watchers, etc.)
  on **Windows PowerShell** without blocking the agent.
  Use this skill whenever the agent needs to run a command that stays alive (e.g., npx http-server,
  npm run dev, python -m http.server, dotnet run, node server.js, any server/watcher/daemon)
  and the current OS is Windows. Also use this skill when the agent is about to use the bash tool
  for a command that might block, to ensure it uses the correct non-blocking pattern.
  IMPORTANT: This skill is ONLY relevant on Windows (win32 platform). On macOS/Linux the standard
  patterns (background &, nohup, disown) work fine.
---

# Windows Background Service

When running a long-lived process on **Windows PowerShell** via the `bash` tool in opencode,
the tool waits for the process to exit. A server command (like `npx http-server`) never exits,
so opencode appears to hang forever.

## ⚠️ Anti‑patterns — These WILL block

Every approach below has been verified to block opencode on Windows:

| Pattern | Why it blocks |
|---------|---------------|
| `Start-Process -NoNewWindow -FilePath "pwsh" -ArgumentList "-Command npx http-server"` | Child process output bleeds into the same console; opencode keeps reading it. |
| `Start-Process -WindowStyle Hidden … -RedirectStandardOutput log -RedirectStandardError err` | The `-RedirectStandard*` parameters themselves cause blocking. |
| `cmd /c start "" pwsh -Command "npx http-server"` | Output still mixes into the current console session. |
| `npx http-server &` | Background job is tied to the PowerShell process; when it exits the server dies. |
| `Start-Job -ScriptBlock { npx http-server }` | Same — job scope is the PowerShell session, server won't survive across commands. |

## ✅ Correct approach — Non‑blocking + persist + logs

The key insight: **redirect output INSIDE the spawned process**, never via `Start-Process` parameters.

### Pattern 1 — Wrapper script + `Start-Process -WindowStyle Hidden`

```powershell
# 1. Write a wrapper script that redirects all output to a file
@'
<COMMAND> *> "<LOG_PATH>"
'@ | Out-File -FilePath "<SCRIPT_PATH>" -Encoding utf8

# 2. Start it silently (returns immediately, process stays alive)
Start-Process -WindowStyle Hidden -FilePath "pwsh" `
  -ArgumentList "-NoProfile -File `<SCRIPT_PATH>`"

# 3. Read logs anytime
Get-Content "<LOG_PATH>"

# 4. Kill the server
Get-Process -Name "<PROCESS_NAME>" | Stop-Process -Force
```

### Pattern 2 — WMI (alternative, no wrapper script needed)

```powershell
Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
  CommandLine = "pwsh -NoProfile -Command <COMMAND> > <LOG_PATH> 2>&1"
}
```

### Pattern 3 — Use the bundled helper functions (recommended, most convenient)

```powershell
# Locate and dot-source the helper script
# (search common installation paths for this skill)
$helper = Get-ChildItem -Recurse -Filter "Start-BackgroundService.ps1" `
  -Path "$env:USERPROFILE\.config\opencode\skills", "$env:USERPROFILE\.agents\skills", ".agents\skills" `
  -ErrorAction SilentlyContinue | Select-Object -First 1
if ($helper) { . $helper.FullName } else { throw "Start-BackgroundService.ps1 not found" }

# Start a service — log path printed to console (not captured by $svc=)
$svc = Start-BackgroundService -Command "npx http-server -p 3000"
# Console: "Background service started (PID: 12345, Log: C:\Users\...\bg-svc-xxx.log)"

# Read log (safe — path hidden inside function, no permission prompt)
Read-BackgroundServiceLog -Service $svc
Read-BackgroundServiceLog -Service $svc -Tail 20          # last 20 lines (cannot combine with -Limit/-Offset)
Read-BackgroundServiceLog -Service $svc -Offset 10 -Limit 5  # lines 10-14
Read-BackgroundServiceLog -Service $svc -MaxBytes 1048576    # allow up to 1MB

# Stop (keeps log by default)
Stop-BackgroundService -Service $svc

# Stop and delete log
Stop-BackgroundService -Service $svc -CleanLog

# Stop by process name (kills all matching)
Stop-BackgroundService -ProcessName "node"
```

## 📖 How logs work (important for the agent to understand)

When you use `Start-BackgroundService`, ALL stdout and stderr of the command
are redirected to a log file.

- **Default location:** `$env:TEMP\bg-svc-<timestamp>.log`
- **Path is printed on start** via `Write-Host` — visible in the console but NOT
  captured when you assign `$svc = Start-BackgroundService ...`
- **Path is also stored** in `$svc.LogPath`
- **Logs are never deleted** by Stop unless `-CleanLog` is passed
- **NEVER read logs directly** with `Get-Content $svc.LogPath` — the literal path
  will trigger opencode's cross-directory permission. Always use
  `Read-BackgroundServiceLog -Service $svc` instead.

### How the agent should handle logs

1. **Note the log path** from the `Write-Host` output (or `$svc.LogPath`)
2. **Read logs safely** via `Read-BackgroundServiceLog -Service $svc`
3. **When stopping:** decide keep or clean:
   - Keep for debugging → `Stop-BackgroundService -Service $svc`
   - Clean up → `Stop-BackgroundService -Service $svc -CleanLog`

## How to handle common scenarios

### `npx http-server`
```
$svc = Start-BackgroundService -Command "npx http-server -p 8080"
Read-BackgroundServiceLog -Service $svc -Tail 10
Stop-BackgroundService -Service $svc
```

### `npm run dev` (Vite / Webpack / etc.)
```
$svc = Start-BackgroundService -Command "npm run dev"
Read-BackgroundServiceLog -Service $svc
Stop-BackgroundService -Service $svc
```

### `python -m http.server`
```
$svc = Start-BackgroundService -Command "python -m http.server 8000"
Read-BackgroundServiceLog -Service $svc
Stop-BackgroundService -Service $svc
```

### `dotnet run`
```
$svc = Start-BackgroundService -Command "dotnet run"
Read-BackgroundServiceLog -Service $svc
Stop-BackgroundService -Service $svc
```
