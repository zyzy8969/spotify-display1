<#
  sideload.ps1 - scan GitHub for the newest unsigned IPA, show when it was published and
  whether you already installed it, then load it into Sideloadly and press Start.

  Run with the phone plugged in and unlocked:
      powershell -ExecutionPolicy Bypass -File scripts\sideload.ps1
  or double-click scripts\sideload.bat (or the Desktop shortcut).

  Keys:  I = load the newest build into Sideloadly (then S/Enter = press Start)
         R = scan again    W = wait for a build that is still compiling    Q = quit

  Options
    -Branch <name>   watch this branch (default: the branch you have checked out)
    -NoStart         load the IPA into Sideloadly but do not press Start
    -Repo <o/r>      GitHub repository (default zyzy8969/spotify-display1)

  "Installed" means the last build this script finished installing; it is remembered in
  %LOCALAPPDATA%\SpotifyDisplaySideload\state.json. If Sideloadly asks for your Apple ID
  password or a 2FA code, answer it in its window; the script keeps watching.
#>
[CmdletBinding()]
param(
    [string]$Branch,
    [string]$Repo = 'zyzy8969/spotify-display1',
    [string]$SideloadlyExe = "$env:LOCALAPPDATA\Sideloadly\sideloadly.exe",
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$ArtifactName = 'SpotifyDisplay-unsigned-ipa'
$IpaName = 'SpotifyDisplay-unsigned.ipa'
$StateDir = Join-Path $env:LOCALAPPDATA 'SpotifyDisplaySideload'
$StateFile = Join-Path $StateDir 'state.json'

function Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Fail($msg) { throw $msg }

function To-Local($v) {
    # GitHub timestamps: a string on Windows PowerShell 5.1, a DateTime on 7+
    if ($v -is [datetime]) { $v = $v.ToUniversalTime().ToString('o') }
    return [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture).ToLocalTime()
}
function Ago($t) {
    $s = [int]((Get-Date) - $t.LocalDateTime).TotalSeconds
    if ($s -lt 60) { return "$s s ago" }
    if ($s -lt 3600) { return "$([int]($s / 60)) min ago" }
    if ($s -lt 86400) { return ("{0:N1} h ago" -f ($s / 3600)) }
    return ("{0:N1} days ago" -f ($s / 86400))
}
function Fmt-Time($t) {
    $day = if ($t.Date -eq (Get-Date).Date) { 'today' } else { $t.ToString('ddd d MMM') }
    return "{0} {1}  ({2})" -f $t.ToString('h:mm:ss tt'), $day, (Ago $t)
}
function Read-State { if (Test-Path $StateFile) { try { return Get-Content $StateFile -Raw | ConvertFrom-Json } catch { } } return $null }
function Is-Installed($state, $pick) {
    if (-not $state) { return $false }
    if ($state.runId -and $state.runId -eq $pick.workflow_run.id) { return $true }
    return ($pick.id -and $state.artifactId -eq $pick.id)
}
function Write-State($pick) {
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    [pscustomobject]@{
        runId       = $pick.workflow_run.id
        artifactId  = $pick.id
        sha         = $pick.workflow_run.head_sha
        branch      = $pick.workflow_run.head_branch
        publishedAt = [string]$pick.created_at
        installedAt = (Get-Date).ToUniversalTime().ToString('o')
    } | ConvertTo-Json | Set-Content $StateFile -Encoding UTF8
}

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { Write-Host 'ERROR: GitHub CLI (gh) not found. Install it and run: gh auth login' -ForegroundColor Red; exit 1 }
if (-not (Test-Path $SideloadlyExe)) { Write-Host "ERROR: Sideloadly not found at $SideloadlyExe (use -SideloadlyExe)" -ForegroundColor Red; exit 1 }

if (-not $Branch) {
    $Branch = (& git rev-parse --abbrev-ref HEAD 2>$null)
    if ($LASTEXITCODE -ne 0) { $Branch = '' }
}

# ================================================================ scan GitHub
function Scan {
    $json = & gh api "repos/$Repo/actions/artifacts?name=$ArtifactName&per_page=30"
    if ($LASTEXITCODE -ne 0) { Fail 'gh api failed (are you logged in? run: gh auth status)' }
    $arts = @(($json | ConvertFrom-Json).artifacts | Where-Object { -not $_.expired })

    $pick = $null; $fallback = $false
    if ($Branch) { $pick = $arts | Where-Object { $_.workflow_run.head_branch -eq $Branch } | Select-Object -First 1 }
    if (-not $pick -and $arts.Count -gt 0) { $pick = $arts[0]; $fallback = [bool]$Branch }

    # newest workflow run of the branch (may be a newer build that has not uploaded yet)
    $run = $null
    $rargs = @('run', 'list', '-R', $Repo, '-w', 'build.yml', '-L', '1', '--json', 'status,conclusion,headSha,createdAt,databaseId')
    if ($Branch) { $rargs += @('-b', $Branch) }
    $rj = & gh @rargs
    if ($LASTEXITCODE -eq 0 -and $rj) { $run = @($rj | ConvertFrom-Json) | Select-Object -First 1 }

    # The global artifact list lags behind: ask the newest run for its own artifacts, which is live.
    if ($run -and (-not $pick -or $run.databaseId -ne $pick.workflow_run.id)) {
        $aj = & gh api "repos/$Repo/actions/runs/$($run.databaseId)/artifacts" 2>$null
        if ($LASTEXITCODE -eq 0 -and $aj) {
            $a = @(($aj | ConvertFrom-Json).artifacts) | Where-Object { $_.name -eq $ArtifactName -and -not $_.expired } | Select-Object -First 1
            if ($a) {
                $pick = [pscustomobject]@{
                    id = $a.id; created_at = $a.created_at
                    workflow_run = [pscustomobject]@{ id = $run.databaseId; head_sha = $run.headSha; head_branch = $Branch }
                }
                $fallback = $false
            }
        }
    }

    # A run still going: read its job steps. The moment the upload step has succeeded the IPA
    # is downloadable, even though tests are still running and the artifact list may lag.
    $building = $null
    if ($run -and $run.status -ne 'completed' -and (-not $pick -or $run.databaseId -ne $pick.workflow_run.id)) {
        $vj = & gh run view $run.databaseId -R $Repo --json jobs 2>$null
        if ($LASTEXITCODE -eq 0 -and $vj) {
            $job = @(($vj | ConvertFrom-Json).jobs) | Where-Object { $_.name -eq 'ios' } | Select-Object -First 1
            if ($job) {
                $up = @($job.steps) | Where-Object { $_.name -like '*upload-artifact*' } | Select-Object -First 1
                $cur = @($job.steps) | Where-Object { $_.status -eq 'in_progress' } | Select-Object -First 1
                if ($up -and $up.conclusion -eq 'success') {
                    $pick = [pscustomobject]@{
                        id = $null; created_at = $up.completedAt
                        workflow_run = [pscustomobject]@{ id = $run.databaseId; head_sha = $run.headSha; head_branch = $Branch }
                    }
                    $fallback = $false
                } else {
                    $building = if ($cur) { $cur.name } else { 'waiting to start' }
                }
            }
        }
    }

    return [pscustomobject]@{ Pick = $pick; Fallback = $fallback; Run = $run; Building = $building }
}

function Show-Scan($scan) {
    $pick = $scan.Pick; $run = $scan.Run
    $state = Read-State
    Write-Host ''
    Write-Host ("Scanned {0}  -  branch {1}" -f (Get-Date).ToString('h:mm:ss tt'), $(if ($Branch) { $Branch } else { '(any)' })) -ForegroundColor Cyan

    if (-not $pick) {
        Write-Host '  No IPA artifact on GitHub yet (or all expired).' -ForegroundColor Yellow
    } else {
        $sha = $pick.workflow_run.head_sha
        $subject = (& git log -1 --format=%s $sha 2>$null)
        if ($scan.Fallback) { Write-Host "  (no build of '$Branch'; showing the newest overall: $($pick.workflow_run.head_branch))" -ForegroundColor Yellow }
        Write-Host ("  Newest IPA   : {0}{1}" -f $sha.Substring(0, 7), $(if ($subject) { "  $subject" }))
        Write-Host ("  Published    : {0}" -f (Fmt-Time (To-Local $pick.created_at)))

        if (-not $state) {
            Write-Host '  Installed    : nothing installed by this script yet' -ForegroundColor Yellow
        } elseif (Is-Installed $state $pick) {
            Write-Host ("  Installed    : SAME as the one you installed ({0})" -f (Fmt-Time (To-Local $state.installedAt))) -ForegroundColor Green
        } else {
            Write-Host ("  Installed    : older ({0}, installed {1}) - this one is NEW" -f ([string]$state.sha).Substring(0, 7), (Fmt-Time (To-Local $state.installedAt))) -ForegroundColor Yellow
        }

        $local = (& git rev-parse HEAD 2>$null)
        if ($local -and $sha -ne $local) { Write-Host ("  Note         : your local HEAD is {0}; this build does not include it" -f $local.Substring(0, 7)) -ForegroundColor DarkYellow }
    }

    if ($run) {
        $same = $pick -and ($run.headSha -eq $pick.workflow_run.head_sha)
        $rs = [string]$run.status
        if (-not $same -and $rs -ne 'completed') {
            Write-Host ("  GitHub       : a NEWER build ({0}) is still compiling (step: {1}) - IPA not uploaded yet" -f ([string]$run.headSha).Substring(0, 7), $scan.Building) -ForegroundColor Yellow
            Write-Host '                 press W to wait and install it the moment it is uploaded, or R to check again' -ForegroundColor Yellow
        } elseif (-not $same) {
            Write-Host ("  GitHub       : newest run ({0}) finished '{1}' without a newer IPA" -f ([string]$run.headSha).Substring(0, 7), $run.conclusion) -ForegroundColor Red
        } elseif ($rs -ne 'completed') {
            Write-Host '  GitHub       : run still going (tests) - but this IPA is already uploaded and ready' -ForegroundColor Green
        } else {
            Write-Host ("  GitHub       : run finished '{0}'" -f $run.conclusion)
        }
    }
    Write-Host ''
}

# ================================================================ Sideloadly automation
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$AE = [Windows.Automation.AutomationElement]
$Scope = [Windows.Automation.TreeScope]
$CT = [Windows.Automation.ControlType]

function Get-MainWindow {
    $p = Get-Process sideloadly -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    $cond = New-Object Windows.Automation.AndCondition(
        (New-Object Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $p.Id)),
        (New-Object Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'QMainWindow')))
    return $AE::RootElement.FindFirst($Scope::Children, $cond)
}
function Find-Named($win, $type, $name) {
    $cond = New-Object Windows.Automation.AndCondition(
        (New-Object Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $type)),
        (New-Object Windows.Automation.PropertyCondition($AE::NameProperty, $name)))
    return $win.FindFirst($Scope::Descendants, $cond)
}
function Get-Devices($win) {
    $combo = Find-Named $win $CT::ComboBox 'iDevice:'
    if (-not $combo) { return @() }
    $items = $combo.FindAll($Scope::Descendants, (New-Object Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::ListItem)))
    return @($items | ForEach-Object { $_.Current.Name } | Where-Object { $_ -match '@' })
}
function Get-Texts($win) {
    $c = New-Object Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Text)
    return @($win.FindAll($Scope::Descendants, $c) | ForEach-Object { $_.Current.Name } | Where-Object { $_ })
}

function Close-Sideloadly {
    # A Sideloadly that has already done an install ignores new IPAs sent to it, so it is closed
    # before every load and after every install. (The background daemon is left alone.)
    $procs = @(Get-Process sideloadly -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }
    foreach ($p in $procs) { [void]$p.CloseMainWindow() }
    for ($i = 0; $i -lt 20 -and @(Get-Process sideloadly -ErrorAction SilentlyContinue).Count -gt 0; $i++) { Start-Sleep -Milliseconds 250 }
    Get-Process sideloadly -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}

function Install($pick) {
    # ---- download
    $dir = Join-Path $env:TEMP "spotifydisplay-ipa\$($pick.workflow_run.id)"
    $ipa = Join-Path $dir $IpaName
    if (-not (Test-Path $ipa)) {
        Step 'Downloading'
        New-Item -ItemType Directory -Force $dir | Out-Null
        # the artifact can take a few seconds to become downloadable after its upload step ends
        for ($try = 1; $try -le 8; $try++) {
            & gh run download $pick.workflow_run.id -R $Repo -n $ArtifactName -D $dir 2>$null
            if ($LASTEXITCODE -eq 0 -and (Test-Path $ipa)) { break }
            if ($try -lt 8) { Write-Host "    not downloadable yet, retrying ($try/8)..."; Start-Sleep -Seconds 5 }
        }
        if (-not (Test-Path $ipa)) { Fail 'Download failed.' }
    } else {
        Step 'Already downloaded, reusing it'
    }
    Write-Host ("    {0:N1} MB" -f ((Get-Item $ipa).Length / 1MB))

    # ---- open a fresh Sideloadly with the IPA
    Step 'Opening Sideloadly with the IPA'
    Close-Sideloadly
    Start-Process -FilePath $SideloadlyExe -ArgumentList ('"{0}"' -f $ipa)
    $win = $null
    for ($i = 0; $i -lt 60 -and -not $win; $i++) { Start-Sleep -Milliseconds 500; $win = Get-MainWindow }
    if (-not $win) { Fail 'The Sideloadly window did not appear.' }

    # Sideloadly was just started fresh, so a file-name label ("SpotifyDi...splay-un...", shortened
    # and with a hidden character in it) means our IPA is loaded. A fresh window may not show the
    # "IPA file hash" line, but if it does, it must match this file's MD5.
    $md5 = (Get-FileHash -Algorithm MD5 $ipa).Hash.ToLower()
    $loaded = $false
    for ($i = 0; $i -lt 40 -and -not $loaded; $i++) {
        $texts = Get-Texts $win
        $hashLine = $texts | Where-Object { $_ -like 'IPA file hash:*' } | Select-Object -First 1
        $named = @($texts | Where-Object { $_ -like 'SpotifyDi*splay-un*' }).Count -gt 0
        if ($hashLine) { $loaded = ($hashLine -eq "IPA file hash: $md5") }
        else { $loaded = $named }
        if (-not $loaded) { Start-Sleep -Milliseconds 500 }
    }
    if (-not $loaded) { Fail "Sideloadly did not pick up the IPA. Drag it onto the window by hand: $ipa" }
    Write-Host "    IPA loaded (md5 $md5)"

    # ---- phone
    Step 'Waiting for the phone (plugged in, unlocked, trusted)'
    $dev = @()
    for ($i = 0; $i -lt 120; $i++) {
        $dev = @(Get-Devices $win)
        if ($dev.Count -gt 0) { break }
        if ($i -eq 0) { Write-Host '    no device listed yet...' }
        Start-Sleep -Milliseconds 500
    }
    if ($dev.Count -eq 0) { Fail 'No iPhone showed up in Sideloadly. Check the cable, unlock the phone, tap Trust.' }
    Write-Host "    $($dev[0])"
    if ($dev.Count -gt 1) { Write-Host "    ($($dev.Count) devices listed; Sideloadly uses the one selected in its window)" -ForegroundColor Yellow }

    # ---- Start
    $start = Find-Named $win $CT::Button 'Start'
    if (-not $start) { Fail 'Could not find the Start button in Sideloadly.' }
    if ($NoStart) { Write-Host 'Stopped before Start (-NoStart). The IPA is loaded; press Start yourself.' -ForegroundColor Green; return }

    Write-Host ''
    Write-Host 'READY: IPA loaded, phone connected.' -ForegroundColor Green
    Write-Host 'Press S (or Enter) to start the install, any other key to cancel.' -ForegroundColor White
    $k = [Console]::ReadKey($true).Key
    if ($k -ne 'S' -and $k -ne 'Enter') { Write-Host 'Cancelled - nothing was installed.' -ForegroundColor Yellow; return }

    Step 'Pressing Start'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    Get-Texts $win | ForEach-Object { [void]$seen.Add($_) }
    $start.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()

    # ---- follow progress; finished when Start is clickable again after being busy
    $wasBusy = $false; $problem = $false; $quiet = 0
    $deadline = (Get-Date).AddMinutes(10)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 1
        $w = Get-MainWindow
        if (-not $w) { Fail 'Sideloadly closed.' }
        foreach ($t in (Get-Texts $w)) {
            if ($seen.Add($t)) {
                Write-Host "    $t"; $quiet = 0
                if ($t -match 'error|fail|denied|invalid|unable') { $problem = $true }
            }
        }
        $p = Get-Process sideloadly -ErrorAction SilentlyContinue | Select-Object -First 1
        $dlgs = $AE::RootElement.FindAll($Scope::Children, (New-Object Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $p.Id))) |
            Where-Object { $_.Current.ClassName -ne 'QMainWindow' -and $_.Current.Name }
        foreach ($d in $dlgs) { $k = "[window] $($d.Current.Name)"; if ($seen.Add($k)) { Write-Host "    $k  <- answer it in Sideloadly" -ForegroundColor Yellow } }

        $b = Find-Named $w $CT::Button 'Start'
        $enabled = $b -and $b.Current.IsEnabled
        if (-not $enabled) { $wasBusy = $true }
        elseif ($wasBusy) {
            if ($problem) {
                Write-Host 'Sideloadly is idle again, but it printed an error above - NOT recorded as installed.' -ForegroundColor Red
            } else {
                Write-State $pick
                Write-Host 'Done - recorded as installed. First install on a phone needs Settings > General > VPN & Device Management > Trust.' -ForegroundColor Green
            }
            return
        }
        elseif (++$quiet -gt 20) { Fail 'Start never went busy. Look at the Sideloadly window.' }
    }
    Fail 'Timed out after 10 minutes. Look at the Sideloadly window.'
}

# ================================================================ main loop
function Do-Scan {
    try { $script:scan = Scan; Show-Scan $script:scan }
    catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; $script:scan = $null }
}

function Wait-ForBuild {
    # poll every 5 s until the build that is compiling has uploaded its IPA, then install it; any key cancels
    $target = $scan.Run.databaseId
    Write-Host 'Waiting for the IPA upload (any key cancels)...' -ForegroundColor Cyan
    $deadline = (Get-Date).AddMinutes(20)
    while ((Get-Date) -lt $deadline) {
        try { $script:scan = Scan } catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor Red; $script:scan = $null }
        if ($scan -and $scan.Pick -and $scan.Pick.workflow_run.id -eq $target) {
            Show-Scan $scan
            return $true
        }
        if ($scan -and $scan.Run -and $scan.Run.databaseId -eq $target -and $scan.Run.status -eq 'completed') {
            Write-Host "    That build finished '$($scan.Run.conclusion)' without uploading an IPA." -ForegroundColor Red
            return $false
        }
        Write-Host ("    {0}  step: {1}" -f (Get-Date).ToString('h:mm:ss tt'), $(if ($scan -and $scan.Building) { $scan.Building } else { '...' }))
        for ($i = 0; $i -lt 25; $i++) {
            if ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); Write-Host '    cancelled.'; return $false }
            Start-Sleep -Milliseconds 200
        }
    }
    Write-Host '    Gave up after 20 minutes.' -ForegroundColor Yellow
    return $false
}

Do-Scan
while ($true) {
    Write-Host ('[I] install newest    [R] scan again{0}    [Q] quit' -f $(if ($scan -and $scan.Building) { '    [W] wait for the build, then install' })) -ForegroundColor White
    $key = [Console]::ReadKey($true).Key
    switch ($key) {
        'R' { Do-Scan }
        'Q' { exit 0 }
        'W' {
            if (-not $scan -or -not $scan.Building) { Write-Host 'No build is compiling right now. Press R to scan again.' -ForegroundColor Yellow; continue }
            if (Wait-ForBuild) {
                try { Install $scan.Pick } catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red }
                if (-not $NoStart) { Close-Sideloadly; Write-Host 'Sideloadly closed.' }
                Write-Host ''
            }
            Do-Scan
        }
        'I' {
            if (-not $scan -or -not $scan.Pick) { Write-Host 'Nothing to install - press R to scan again.' -ForegroundColor Yellow; continue }
            $state = Read-State
            if (Is-Installed $state $scan.Pick) {
                Write-Host 'That build is already installed. Press I again to reinstall it anyway, any other key to cancel.' -ForegroundColor Yellow
                if ([Console]::ReadKey($true).Key -ne 'I') { continue }
            }
            try { Install $scan.Pick } catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red }
            if (-not $NoStart) { Close-Sideloadly; Write-Host 'Sideloadly closed.' }
            Write-Host ''
            Do-Scan
        }
    }
}
