<#
.SYNOPSIS
    Removes DeskSwitch shortcuts and installed files.
.DESCRIPTION
    Only deletes shortcuts created by DeskSwitch; unrelated Desktop shortcuts are left alone.
#>
[CmdletBinding()]
param(
    [switch]$AllUsers,
    [switch]$NoPause,
    [string]$DesktopPath,
    [string]$InstallDir
)

function Invoke-DeskSwitchUninstall {
    $ErrorActionPreference = 'Stop'

    function Write-Status {
        param([ValidateSet('OK', 'INFO', 'WARN', 'ERROR')][string]$Level, [string]$Message)
        $color = @{ OK = 'Green'; INFO = 'Cyan'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
        Write-Host "[$Level] " -ForegroundColor $color -NoNewline
        Write-Host $Message
    }

    function Test-IsElevated {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function Test-DeskSwitchShortcut {
        param([string]$LinkPath)
        if (-not (Test-Path -LiteralPath $LinkPath)) { return $false }
        $wsh = New-Object -ComObject WScript.Shell
        $sc  = $null
        try {
            $sc = $wsh.CreateShortcut($LinkPath)
            return (([string]$sc.IconLocation -match 'DeskSwitch') -or ([string]$sc.Description -match '\(DeskSwitch\)'))
        }
        catch {
            return $false
        }
        finally {
            if ($sc)  { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($sc) }
            if ($wsh) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) }
        }
    }

    function Test-FromExplorer {
        try {
            $proc = Get-CimInstance Win32_Process -Filter "ProcessId = $PID" -ErrorAction Stop
            if (-not $proc) { return $false }
            $parent = Get-CimInstance Win32_Process -Filter "ProcessId = $($proc.ParentProcessId)" -ErrorAction Stop
            return ($parent -and $parent.Name -ieq 'explorer.exe')
        }
        catch {
            return $false
        }
    }

    $exitCode = 0
    try {
        if ($env:OS -ne 'Windows_NT') { throw 'DeskSwitch supports Windows only.' }
        if ($AllUsers -and -not (Test-IsElevated)) {
            throw 'Administrator privileges are required for -AllUsers.'
        }

        $targetDir = if ($InstallDir) { [Environment]::ExpandEnvironmentVariables($InstallDir) }
                     elseif ($AllUsers) { Join-Path $env:ProgramData 'DeskSwitch' }
                     else { Join-Path $env:LOCALAPPDATA 'DeskSwitch' }

        $targetDesktop = if ($DesktopPath) { [Environment]::ExpandEnvironmentVariables($DesktopPath) }
                         elseif ($AllUsers) { [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonDesktopDirectory) }
                         else { [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory) }

        $links = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $manifestPath = Join-Path $targetDir 'install-manifest.json'

        if (Test-Path -LiteralPath $manifestPath) {
            try {
                $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($manifest.shortcuts) {
                    foreach ($s in $manifest.shortcuts) {
                        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$links.Add([string]$s) }
                    }
                }
                if (-not $DesktopPath -and $manifest.desktopPath) { $targetDesktop = [string]$manifest.desktopPath }
            }
            catch {
                Write-Status 'WARN' 'Could not read install manifest; checking default shortcut names.'
            }
        }

        if ($targetDesktop -and (Test-Path -LiteralPath $targetDesktop)) {
            [void]$links.Add((Join-Path $targetDesktop 'Shutdown.lnk'))
            [void]$links.Add((Join-Path $targetDesktop 'BIOS-UEFI Restart.lnk'))
        }

        $removed = 0
        foreach ($lnk in $links) {
            if (Test-DeskSwitchShortcut $lnk) {
                Remove-Item -LiteralPath $lnk -Force
                $removed++
                Write-Status 'OK' "Removed $(Split-Path -Leaf $lnk)"
            }
        }

        $removedDir = $false
        if (Test-Path -LiteralPath $targetDir) {
            Remove-Item -LiteralPath $targetDir -Recurse -Force
            $removedDir = $true
            Write-Status 'OK' "Removed $targetDir"
        }

        if ($removed -eq 0 -and -not $removedDir) {
            Write-Status 'INFO' 'No DeskSwitch installation found.'
        }
    }
    catch {
        $exitCode = 1
        Write-Status 'ERROR' $_.Exception.Message
    }
    finally {
        if (-not $NoPause -and [Environment]::UserInteractive -and (Test-FromExplorer)) {
            try {
                if (-not [Console]::IsInputRedirected) {
                    Write-Host ''
                    Write-Host 'Press any key to close...' -ForegroundColor DarkGray
                    $null = [Console]::ReadKey($true)
                }
            }
            catch {}
        }
    }
    return $exitCode
}

$code = Invoke-DeskSwitchUninstall
Remove-Item -Path 'Function:\Invoke-DeskSwitchUninstall' -ErrorAction SilentlyContinue

if (-not [string]::IsNullOrEmpty($MyInvocation.MyCommand.Path)) {
    exit $code
}
$global:LASTEXITCODE = $code
