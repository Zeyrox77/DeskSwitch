[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot     = Split-Path -Parent $PSScriptRoot
$installPs1   = Join-Path $repoRoot 'install.ps1'
$uninstallPs1 = Join-Path $repoRoot 'uninstall.ps1'
$buildPs1     = Join-Path $repoRoot 'tools\Build-Icons.ps1'
$readmePath   = Join-Path $repoRoot 'README.md'
$themes       = @('obsidian', 'vivid', 'frost', 'neon')

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Details = '')
    if ($Condition) {
        $script:Passed++
        Write-Host "  [PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:Failed++
        Write-Host "  [FAIL] $Name" -ForegroundColor Red
        if ($Details) { Write-Host "         $Details" -ForegroundColor DarkRed }
    }
}

function Get-ShortcutInfo {
    param([string]$Path)
    $wsh = New-Object -ComObject WScript.Shell
    $sc  = $null
    try {
        $sc = $wsh.CreateShortcut($Path)
        $bytes = [IO.File]::ReadAllBytes($Path)
        $runAsAdmin = ($bytes.Length -ge 24) -and ($bytes[0] -eq 0x4C) -and (($bytes[21] -band 0x20) -eq 0x20)
        return [pscustomobject]@{
            TargetPath   = $sc.TargetPath
            Arguments    = $sc.Arguments
            WindowStyle  = $sc.WindowStyle
            IconLocation = $sc.IconLocation
            RunAsAdmin   = $runAsAdmin
        }
    }
    finally {
        if ($sc)  { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($sc) }
        if ($wsh) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) }
    }
}

function Test-Ico {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ([BitConverter]::ToUInt16($bytes, 0) -ne 0 -or [BitConverter]::ToUInt16($bytes, 2) -ne 1) { return $false }
    $count = [BitConverter]::ToUInt16($bytes, 4)
    $sizes = for ($i = 0; $i -lt $count; $i++) {
        $w = [int]$bytes[6 + $i * 16]
        if ($w -eq 0) { 256 } else { $w }
    }
    if ((($sizes | Sort-Object) -join ',') -ne '16,24,32,48,64,128,256') { return $false }

    Add-Type -AssemblyName System.Drawing
    $ico = New-Object System.Drawing.Icon($Path, 48, 48)
    $bmp = $ico.ToBitmap()
    try {
        return ($bmp.GetPixel(0, 0).A -eq 0 -and
                $bmp.GetPixel($bmp.Width - 1, $bmp.Height - 1).A -eq 0 -and
                $bmp.GetPixel([int]($bmp.Width / 2), [int]($bmp.Height / 2)).A -eq 255)
    }
    finally {
        $bmp.Dispose()
        $ico.Dispose()
    }
}

function New-DummyShortcut {
    param([string]$Path)
    $wsh = New-Object -ComObject WScript.Shell
    $sc  = $null
    try {
        $sc = $wsh.CreateShortcut($Path)
        $sc.TargetPath  = Join-Path $env:WINDIR 'notepad.exe'
        $sc.Description = 'Unrelated shortcut'
        $sc.Save()
    }
    finally {
        if ($sc)  { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($sc) }
        if ($wsh) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) }
    }
}

Write-Host ''
Write-Host 'DeskSwitch Tests' -ForegroundColor Cyan

# Encoding and README checks
Write-Host ''
Write-Host 'Files & Assets' -ForegroundColor White
foreach ($f in @($installPs1, $uninstallPs1)) {
    $nonAscii = @([IO.File]::ReadAllBytes($f) | Where-Object { $_ -gt 127 })
    Assert-True ($nonAscii.Count -eq 0) "ASCII-only: $(Split-Path -Leaf $f)"
    $txt = Get-Content -LiteralPath $f -Raw -Encoding UTF8
    Assert-True (-not ($txt -match 'Add-Type\s+-TypeDefinition')) "No inline C# P/Invoke: $(Split-Path -Leaf $f)"
}

$readme  = Get-Content -LiteralPath $readmePath -Raw -Encoding UTF8
$winRCmd = 'powershell -Command "iwr -UseBasicParsing https://raw.githubusercontent.com/Zeyrox77/DeskSwitch/main/install.ps1 | iex"'
Assert-True ($winRCmd.Length -lt 259 -and $readme.Contains($winRCmd)) 'README Win+R command valid (< 259 chars)'
Assert-True ($readme.Contains('assets/preview/gui-preview.png') -and $readme.Contains('assets/preview/deskswitch-preview.png')) 'README preview links present'

foreach ($t in $themes) {
    Assert-True (Test-Ico (Join-Path $repoRoot "assets\icons\$t\shutdown.ico")) "$t/shutdown.ico valid"
    Assert-True (Test-Ico (Join-Path $repoRoot "assets\icons\$t\bios-uefi.ico")) "$t/bios-uefi.ico valid"
    $thumbOk = (Test-Path -LiteralPath (Join-Path $repoRoot "assets\preview\thumbs\$t-shutdown.png")) -and
               (Test-Path -LiteralPath (Join-Path $repoRoot "assets\preview\thumbs\$t-bios-uefi.png"))
    Assert-True $thumbOk "$t thumbnails exist"
}
Assert-True ((Test-Path -LiteralPath (Join-Path $repoRoot 'assets\preview\gui-preview.png')) -and
             (Test-Path -LiteralPath (Join-Path $repoRoot 'assets\preview\deskswitch-preview.png'))) 'Preview images exist'

# Cross-version tests
$shells = @()
$winPs = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (Test-Path -LiteralPath $winPs) { $shells += [pscustomobject]@{ Name = 'WindowsPowerShell 5.1'; Exe = $winPs } }
$pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
if ($pwsh) { $shells += [pscustomobject]@{ Name = 'PowerShell 7'; Exe = $pwsh.Source } }

$parseFiles = ($installPs1, $uninstallPs1, $buildPs1, $PSCommandPath | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ','

foreach ($sh in $shells) {
    Write-Host ''
    Write-Host $sh.Name -ForegroundColor White

    $astScript = @"
`$errs = @()
foreach (`$p in @($parseFiles)) {
    `$pe = `$null; `$tok = `$null
    [void][System.Management.Automation.Language.Parser]::ParseFile(`$p, [ref]`$tok, [ref]`$pe)
    if (`$pe -and `$pe.Count -gt 0) { `$errs += "`$p : `$(`$pe[0].Message)" }
}
if (`$errs.Count -gt 0) { Write-Output (`$errs -join '; '); exit 1 }
Write-Output 'AST_OK'
"@
    $astOut = & $sh.Exe -NoProfile -Command $astScript 2>&1
    Assert-True ($LASTEXITCODE -eq 0 -and ($astOut -join ' ').Contains('AST_OK')) "$($sh.Name): AST syntax valid" ($astOut -join ' ')

    # Validate WPF XAML extracted directly from install.ps1
    $xamlTest = @"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xml
`$src = [IO.File]::ReadAllText('$($installPs1 -replace "'", "''")')
if (`$src -notmatch "(?s)\`$xaml = @'\r?\n(.*?)\r?\n'@") { throw 'XAML block not found' }
`$w = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader([xml]`$Matches[1])))
`$required = @('CardShutdown','CardBios','BtnInstall','BtnUninstall','BtnClose','StatusBanner','ThemeCard_obsidian','ThemeCard_vivid','ThemeCard_frost','ThemeCard_neon')
foreach (`$n in `$required) { if (`$null -eq `$w.FindName(`$n)) { throw "Missing control: `$n" } }
`$w.Close()
Write-Output 'XAML_OK'
"@
    $xamlOut = & $sh.Exe -STA -NoProfile -Command $xamlTest 2>&1
    Assert-True ($LASTEXITCODE -eq 0 -and ($xamlOut -join ' ').Contains('XAML_OK')) "$($sh.Name): WPF XAML loads cleanly" ($xamlOut -join ' ')

    $sandbox   = Join-Path ([IO.Path]::GetTempPath()) ('DeskSwitchTest_' + [Guid]::NewGuid().ToString('N'))
    $sbDesktop = Join-Path $sandbox 'Desktop'
    $sbInstall = Join-Path $sandbox 'Install'
    New-Item -ItemType Directory -Path $sbDesktop -Force | Out-Null

    try {
        $lnkShutdown = Join-Path $sbDesktop 'Shutdown.lnk'
        $lnkBios     = Join-Path $sbDesktop 'BIOS-UEFI Restart.lnk'
        $manifestP   = Join-Path $sbInstall 'install-manifest.json'
        $localUninst = Join-Path $sbInstall 'uninstall.ps1'

        # Install default + repeat update to neon in same process
        $repScript = @"
& '$($installPs1 -replace "'","''")' -Cli -DesktopPath '$($sbDesktop -replace "'","''")' -InstallDir '$($sbInstall -replace "'","''")' -NoPause
`$r1 = `$LASTEXITCODE
& '$($installPs1 -replace "'","''")' -Cli -Theme 'neon' -DesktopPath '$($sbDesktop -replace "'","''")' -InstallDir '$($sbInstall -replace "'","''")' -NoPause
`$r2 = `$LASTEXITCODE
if (`$r1 -ne 0 -or `$r2 -ne 0) { exit 1 }
"@
        $repOut = & $sh.Exe -NoProfile -ExecutionPolicy Bypass -Command $repScript 2>&1
        Assert-True ($LASTEXITCODE -eq 0) "$($sh.Name): CLI install and theme update succeed" ($repOut -join ' | ')

        $sInfo = Get-ShortcutInfo $lnkShutdown
        $bInfo = Get-ShortcutInfo $lnkBios
        Assert-True (
            $sInfo.TargetPath.EndsWith('shutdown.exe', [StringComparison]::OrdinalIgnoreCase) -and
            $sInfo.Arguments -eq '/s /t 0' -and $sInfo.WindowStyle -eq 7 -and
            $sInfo.IconLocation.EndsWith('shutdown-neon.ico,0', [StringComparison]::OrdinalIgnoreCase) -and
            -not $sInfo.RunAsAdmin
        ) "$($sh.Name): Shutdown.lnk configured (no UAC)"
        Assert-True (
            $bInfo.TargetPath.EndsWith('shutdown.exe', [StringComparison]::OrdinalIgnoreCase) -and
            $bInfo.Arguments -eq '/r /fw /t 0' -and $bInfo.WindowStyle -eq 7 -and
            $bInfo.IconLocation.EndsWith('bios-uefi-neon.ico,0', [StringComparison]::OrdinalIgnoreCase) -and
            $bInfo.RunAsAdmin
        ) "$($sh.Name): BIOS-UEFI Restart.lnk configured (UAC)"

        $m = Get-Content -LiteralPath $manifestP -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True ($m.version -eq '1.0.0' -and $m.theme -eq 'neon') "$($sh.Name): manifest stores v1.0.0 and theme 'neon'"

        $srcHash = (Get-FileHash -LiteralPath (Join-Path $repoRoot 'assets\icons\neon\shutdown.ico') -Algorithm SHA256).Hash
        $dstHash = (Get-FileHash -LiteralPath (Join-Path $sbInstall 'icons\shutdown-neon.ico') -Algorithm SHA256).Hash
        $staleRemoved = -not (Test-Path -LiteralPath (Join-Path $sbInstall 'icons\shutdown-obsidian.ico'))
        Assert-True ($srcHash -eq $dstHash -and $staleRemoved) "$($sh.Name): installed icon matches 'neon' theme and prunes stale theme icon"

        & $sh.Exe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -Cli -Theme 'frost' -SkipShutdown -DesktopPath $sbDesktop -InstallDir $sbInstall -NoPause | Out-Null
        Assert-True ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $lnkShutdown) -and (Test-Path -LiteralPath $lnkBios)) "$($sh.Name): -SkipShutdown keeps only BIOS-UEFI Restart.lnk"

        & $sh.Exe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -Cli -Theme 'vivid' -SkipBios -DesktopPath $sbDesktop -InstallDir $sbInstall -NoPause | Out-Null
        Assert-True ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $lnkShutdown) -and -not (Test-Path -LiteralPath $lnkBios)) "$($sh.Name): -SkipBios keeps only Shutdown.lnk"

        $keepLnk = Join-Path $sbDesktop 'KeepMe.lnk'
        New-DummyShortcut $keepLnk
        & $sh.Exe -NoProfile -ExecutionPolicy Bypass -File $localUninst -DesktopPath $sbDesktop -InstallDir $sbInstall -NoPause | Out-Null
        Assert-True (
            $LASTEXITCODE -eq 0 -and
            -not (Test-Path -LiteralPath $lnkShutdown) -and
            -not (Test-Path -LiteralPath $sbInstall) -and
            (Test-Path -LiteralPath $keepLnk)
        ) "$($sh.Name): uninstaller removes DeskSwitch and keeps KeepMe.lnk"

        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        if (-not (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            $allOut = & $sh.Exe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -AllUsers -NoPause 2>&1
            Assert-True ($LASTEXITCODE -ne 0 -and ($allOut -join "`n").Contains('Administrator privileges')) "$($sh.Name): -AllUsers requires elevation"

            $iexScript = @"
`$code = [IO.File]::ReadAllText('$($installPs1 -replace "'","''")')
& ([scriptblock]::Create(`$code)) -AllUsers -NoPause | Out-Null
Write-Output "SURVIVED=`$LASTEXITCODE"
"@
            $iexOut = & $sh.Exe -NoProfile -ExecutionPolicy Bypass -Command $iexScript 2>&1
            Assert-True (($iexOut -join "`n").Contains('SURVIVED=1')) "$($sh.Name): scriptblock/iex returns without closing caller"
        }
    }
    finally {
        Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Summary: $script:Passed passed, $script:Failed failed" -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })
Write-Host ''
if ($script:Failed -gt 0) { exit 1 }
