<#
.SYNOPSIS
    Installs DeskSwitch desktop shortcuts for Shutdown and BIOS/UEFI Restart.
.DESCRIPTION
    Opens a WPF window by default where you can choose which shortcuts to create
    and pick from four icon themes (obsidian, vivid, frost, neon). Pass CLI flags
    for headless or offline use.
#>
[CmdletBinding()]
param(
    [ValidateSet('obsidian', 'vivid', 'frost', 'neon')]
    [string]$Theme = 'obsidian',
    [switch]$Gui,
    [switch]$Cli,
    [switch]$SkipShutdown,
    [switch]$SkipBios,
    [switch]$ForceBios,
    [switch]$AllUsers,
    [switch]$NoPause,
    [string]$DesktopPath,
    [string]$InstallDir,
    [string]$RepoOwner = 'Zeyrox77',
    [string]$RepoName  = 'DeskSwitch',
    [string]$Branch    = 'main'
)

function Invoke-DeskSwitch {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference    = 'SilentlyContinue'

    $version   = '1.0.0'
    $rawBase   = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$Branch"
    $localRoot = $PSScriptRoot

    $themeCatalog = @(
        @{ Id = 'obsidian'; Name = 'Obsidian Glow'; Subtitle = 'Dark Glass';    Accent = '#38BDF8' }
        @{ Id = 'vivid';    Name = 'Vivid Fluent';  Subtitle = 'Vibrant Color'; Accent = '#F43F5E' }
        @{ Id = 'frost';    Name = 'Frost Light';   Subtitle = 'Clean Light';   Accent = '#0EA5E9' }
        @{ Id = 'neon';     Name = 'Cyber Neon';    Subtitle = 'OLED Neon';     Accent = '#00E5FF' }
    )

    function Write-Status {
        param([ValidateSet('OK', 'INFO', 'WARN', 'ERROR')][string]$Level, [string]$Message)
        $color = @{ OK = 'Green'; INFO = 'Cyan'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
        Write-Host "[$Level] " -ForegroundColor $color -NoNewline
        Write-Host $Message
    }

    function Enable-Tls {
        try {
            $proto = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            if ([Enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') {
                $proto = $proto -bor [Net.SecurityProtocolType]::Tls13
            }
            [Net.ServicePointManager]::SecurityProtocol = $proto
        }
        catch {}
    }

    function Test-IsElevated {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function Get-FirmwareType {
        if ($env:firmware_type -match 'UEFI')   { return 'UEFI' }
        if ($env:firmware_type -match 'Legacy') { return 'BIOS' }
        if (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State') { return 'UEFI' }

        try {
            $pe = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name 'PEFirmwareType' -ErrorAction SilentlyContinue).PEFirmwareType
            if ($pe -eq 2) { return 'UEFI' }
            if ($pe -eq 1) { return 'BIOS' }
        }
        catch {}

        return 'Unknown'
    }

    function Resolve-DesktopPath {
        param([string]$CustomPath, [bool]$ForAllUsers)
        if ($CustomPath) { return [Environment]::ExpandEnvironmentVariables($CustomPath) }

        $folder = if ($ForAllUsers) {
            [Environment+SpecialFolder]::CommonDesktopDirectory
        } else {
            [Environment+SpecialFolder]::DesktopDirectory
        }
        $path = [Environment]::GetFolderPath($folder)

        if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path)) {
            $wsh = New-Object -ComObject WScript.Shell
            try {
                $key = if ($ForAllUsers) { 'AllUsersDesktop' } else { 'Desktop' }
                $path = $wsh.SpecialFolders.Item($key)
            }
            finally {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh)
            }
        }
        return $path
    }

    function Test-DirectoryWritable {
        param([string]$Path)
        $probe = Join-Path $Path ('.deskswitch_{0}.tmp' -f [Guid]::NewGuid().ToString('N'))
        try {
            [IO.File]::WriteAllText($probe, 'ok')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return $true
        }
        catch {
            return $false
        }
    }

    function Test-ValidIco {
        param([string]$Path)
        if (-not (Test-Path -LiteralPath $Path)) { return $false }
        if ((Get-Item -LiteralPath $Path).Length -lt 1024) { return $false }
        $fs = [IO.File]::OpenRead($Path)
        try {
            $hdr = New-Object byte[] 6
            if ($fs.Read($hdr, 0, 6) -ne 6) { return $false }
            return ($hdr[0] -eq 0 -and $hdr[1] -eq 0 -and $hdr[2] -eq 1 -and $hdr[3] -eq 0 -and ($hdr[4] -gt 0 -or $hdr[5] -gt 0))
        }
        finally {
            $fs.Dispose()
        }
    }

    function Save-Asset {
        param([string]$RelativePath, [string]$Destination, [switch]$IsIcon)
        $local = if ($localRoot) { Join-Path $localRoot ($RelativePath -replace '/', '\') } else { $null }
        if ($local -and (Test-Path -LiteralPath $local)) {
            Copy-Item -LiteralPath $local -Destination $Destination -Force
            if ($IsIcon -and -not (Test-ValidIco $Destination)) {
                throw "Invalid local icon file: $local"
            }
            return 'local'
        }

        $url = "$rawBase/$RelativePath"
        $tmp = "$Destination.download.{0}" -f [Guid]::NewGuid().ToString('N')
        try {
            Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -TimeoutSec 30 | Out-Null
            if ($IsIcon -and -not (Test-ValidIco $tmp)) {
                throw "Downloaded icon is invalid or corrupted: $url"
            }
            if ((Get-Item -LiteralPath $tmp).Length -eq 0) {
                throw "Downloaded file is empty: $url"
            }
            Move-Item -LiteralPath $tmp -Destination $Destination -Force
            return 'remote'
        }
        catch [Net.WebException] {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            $resp = $_.Exception.Response
            if ($resp) {
                $code = [int]$resp.StatusCode
                if ($code -eq 404) { throw "File not found (HTTP 404): $url" }
                if ($code -eq 403) { throw "Access denied (HTTP 403): $url" }
                throw "HTTP $code while downloading $url"
            }
            throw "Network error downloading $url. Check your connection or firewall."
        }
        catch {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            throw
        }
    }

    function New-Shortcut {
        param(
            [string]$LinkPath,
            [string]$TargetPath,
            [string]$Arguments,
            [string]$IconPath,
            [string]$Description,
            [bool]$RunAsAdmin = $false
        )
        $wsh = New-Object -ComObject WScript.Shell
        $sc  = $null
        try {
            $sc = $wsh.CreateShortcut($LinkPath)
            $sc.TargetPath       = $TargetPath
            $sc.Arguments        = $Arguments
            $sc.WorkingDirectory = Split-Path -Parent $TargetPath
            $sc.WindowStyle      = 7
            $sc.IconLocation     = "$IconPath,0"
            $sc.Description      = $Description
            $sc.Save()
        }
        finally {
            if ($sc)  { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($sc) }
            if ($wsh) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) }
        }

        if ($RunAsAdmin) {
            $bytes = [IO.File]::ReadAllBytes($LinkPath)
            if ($bytes.Length -lt 24 -or $bytes[0] -ne 0x4C) {
                throw "Could not set administrator flag on shortcut: $LinkPath"
            }
            # SLDF_RUNAS_USER (0x2000) in Shell Link Header LinkFlags
            $bytes[21] = $bytes[21] -bor 0x20
            [IO.File]::WriteAllBytes($LinkPath, $bytes)
        }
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

    function Read-Manifest {
        param([string]$Dir)
        $path = Join-Path $Dir 'install-manifest.json'
        if (-not (Test-Path -LiteralPath $path)) { return $null }
        try { return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { return $null }
    }

    function Get-TargetInstallDir {
        if ($InstallDir) { return [Environment]::ExpandEnvironmentVariables($InstallDir) }
        if ($AllUsers)   { return (Join-Path $env:ProgramData 'DeskSwitch') }
        return (Join-Path $env:LOCALAPPDATA 'DeskSwitch')
    }

    function Install-DeskSwitchCore {
        param([bool]$WantShutdown, [bool]$WantBios, [string]$SelectedTheme)

        if ($env:OS -ne 'Windows_NT') { throw 'DeskSwitch supports Windows only.' }
        if (-not $WantShutdown -and -not $WantBios) { throw 'Select at least one shortcut to install.' }
        if ($AllUsers -and -not (Test-IsElevated)) {
            throw 'Administrator privileges are required for -AllUsers.'
        }

        Enable-Tls

        $shutdownExe = Join-Path ([Environment]::GetFolderPath('System')) 'shutdown.exe'
        if (-not (Test-Path -LiteralPath $shutdownExe)) {
            throw "shutdown.exe not found at: $shutdownExe"
        }

        $warnings = @()
        foreach ($pp in @(
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer',
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'
        )) {
            if (Test-Path -LiteralPath $pp) {
                $noClose = (Get-ItemProperty -LiteralPath $pp -Name 'NoClose' -ErrorAction SilentlyContinue).NoClose
                if ($noClose -eq 1) {
                    $warnings += "Explorer policy 'NoClose' is enabled ($pp); shutdown may be blocked."
                    break
                }
            }
        }

        $targetDesktop = Resolve-DesktopPath -CustomPath $DesktopPath -ForAllUsers ([bool]$AllUsers)
        if ([string]::IsNullOrWhiteSpace($targetDesktop) -or -not (Test-Path -LiteralPath $targetDesktop)) {
            throw "Desktop folder not found: '$targetDesktop'."
        }
        if (-not (Test-DirectoryWritable $targetDesktop)) {
            throw "Cannot write to Desktop folder: '$targetDesktop'. Check permissions or Controlled Folder Access."
        }

        $targetDir = Get-TargetInstallDir
        $iconsDir  = Join-Path $targetDir 'icons'
        New-Item -ItemType Directory -Path $iconsDir -Force | Out-Null
        if (-not (Test-DirectoryWritable $iconsDir)) {
            throw "Cannot write to install folder: '$iconsDir'."
        }

        # Include theme name in icon filenames so Explorer refreshes immediately on theme change
        $shutdownIcon = Join-Path $iconsDir "shutdown-$SelectedTheme.ico"
        $biosIcon     = Join-Path $iconsDir "bios-uefi-$SelectedTheme.ico"
        $uninstallPs1 = Join-Path $targetDir 'uninstall.ps1'
        $source       = 'local'

        if ($WantShutdown) {
            $source = Save-Asset "assets/icons/$SelectedTheme/shutdown.ico" $shutdownIcon -IsIcon
        }
        if ($WantBios) {
            $source = Save-Asset "assets/icons/$SelectedTheme/bios-uefi.ico" $biosIcon -IsIcon
        }
        [void](Save-Asset 'uninstall.ps1' $uninstallPs1)

        $shutdownLnk = Join-Path $targetDesktop 'Shutdown.lnk'
        $biosLnk     = Join-Path $targetDesktop 'BIOS-UEFI Restart.lnk'
        $created     = @()
        $icons       = @()

        if ($WantShutdown) {
            New-Shortcut $shutdownLnk $shutdownExe '/s /t 0' $shutdownIcon 'Shut down Windows immediately (DeskSwitch)' $false
            $created += $shutdownLnk
            $icons   += $shutdownIcon
        }
        elseif (Test-DeskSwitchShortcut $shutdownLnk) {
            Remove-Item -LiteralPath $shutdownLnk -Force -ErrorAction SilentlyContinue
        }

        if ($WantBios) {
            New-Shortcut $biosLnk $shutdownExe '/r /fw /t 0' $biosIcon 'Restart directly into BIOS/UEFI firmware setup (DeskSwitch)' $true
            $created += $biosLnk
            $icons   += $biosIcon
        }
        elseif (Test-DeskSwitchShortcut $biosLnk) {
            Remove-Item -LiteralPath $biosLnk -Force -ErrorAction SilentlyContinue
        }

        # Prune stale icon files from previously selected themes
        Get-ChildItem -LiteralPath $iconsDir -Filter '*.ico' -ErrorAction SilentlyContinue |
            Where-Object { $icons -notcontains $_.FullName } |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }

        $manifest = [ordered]@{
            name         = 'DeskSwitch'
            version      = $version
            theme        = $SelectedTheme
            installedAt  = (Get-Date).ToString('o')
            scope        = if ($AllUsers) { 'AllUsers' } else { 'CurrentUser' }
            installDir   = $targetDir
            desktopPath  = $targetDesktop
            firmwareType = Get-FirmwareType
            shortcuts    = $created
            icons        = $icons
        }
        $manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $targetDir 'install-manifest.json') -Encoding UTF8

        return [pscustomobject]@{
            DesktopPath   = $targetDesktop
            InstallDir    = $targetDir
            UninstallPath = $uninstallPs1
            Theme         = $SelectedTheme
            FirmwareType  = $manifest.firmwareType
            Source        = if ($source -eq 'local') { 'local' } else { "GitHub ($RepoOwner/$RepoName@$Branch)" }
            Shortcuts     = $created
            WantBios      = $WantBios
            Warnings      = $warnings
        }
    }

    function Uninstall-DeskSwitchCore {
        if ($AllUsers -and -not (Test-IsElevated)) {
            throw 'Administrator privileges are required for -AllUsers.'
        }

        $targetDir     = Get-TargetInstallDir
        $targetDesktop = Resolve-DesktopPath -CustomPath $DesktopPath -ForAllUsers ([bool]$AllUsers)
        $manifest      = Read-Manifest $targetDir
        $links         = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

        if ($manifest) {
            if ($manifest.shortcuts) {
                foreach ($s in $manifest.shortcuts) {
                    if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$links.Add([string]$s) }
                }
            }
            if (-not $DesktopPath -and $manifest.desktopPath) { $targetDesktop = [string]$manifest.desktopPath }
        }
        if ($targetDesktop -and (Test-Path -LiteralPath $targetDesktop)) {
            [void]$links.Add((Join-Path $targetDesktop 'Shutdown.lnk'))
            [void]$links.Add((Join-Path $targetDesktop 'BIOS-UEFI Restart.lnk'))
        }

        $removed = @()
        foreach ($lnk in $links) {
            if (Test-DeskSwitchShortcut $lnk) {
                Remove-Item -LiteralPath $lnk -Force
                $removed += (Split-Path -Leaf $lnk)
            }
        }
        if (Test-Path -LiteralPath $targetDir) {
            Remove-Item -LiteralPath $targetDir -Recurse -Force
        }

        return $removed
    }

    function New-BitmapFromBytes {
        param([byte[]]$Bytes)
        $ms = New-Object IO.MemoryStream(,$Bytes)
        try {
            $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit()
            $bmp.CacheOption  = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $bmp.StreamSource = $ms
            $bmp.EndInit()
            $bmp.Freeze()
            return $bmp
        }
        finally {
            $ms.Dispose()
        }
    }

    function Show-DeskSwitchGui {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Drawing, System.Xaml

        if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
            throw 'DeskSwitch GUI requires an STA PowerShell session. Use powershell.exe -STA or pass -Cli.'
        }

        Enable-Tls

        $targetDir     = Get-TargetInstallDir
        $targetDesktop = Resolve-DesktopPath -CustomPath $DesktopPath -ForAllUsers ([bool]$AllUsers)
        $firmwareType  = Get-FirmwareType
        $manifest      = Read-Manifest $targetDir

        $selectedTheme = $Theme
        $wantShutdown  = $true
        $wantBios      = ($firmwareType -ne 'BIOS')

        if ($manifest) {
            if ($manifest.theme -and (@('obsidian', 'vivid', 'frost', 'neon') -contains [string]$manifest.theme)) {
                $selectedTheme = [string]$manifest.theme
            }
            if ($manifest.shortcuts) {
                $names = @($manifest.shortcuts | ForEach-Object { Split-Path -Leaf ([string]$_) })
                $wantShutdown = ($names -contains 'Shutdown.lnk')
                $wantBios     = ($names -contains 'BIOS-UEFI Restart.lnk')
            }
        }

        $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DeskSwitch"
        Width="790" SizeToContent="Height"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True"
        FontFamily="Segoe UI">

    <Window.Resources>
        <LinearGradientBrush x:Key="WindowBgBrush" StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#0D121D" Offset="0.0"/>
            <GradientStop Color="#111827" Offset="0.55"/>
            <GradientStop Color="#0A0F1A" Offset="1.0"/>
        </LinearGradientBrush>

        <LinearGradientBrush x:Key="PrimaryBtnBrush" StartPoint="0,0" EndPoint="1,0">
            <GradientStop Color="#0EA5E9" Offset="0.0"/>
            <GradientStop Color="#2563EB" Offset="1.0"/>
        </LinearGradientBrush>

        <LinearGradientBrush x:Key="PrimaryBtnHoverBrush" StartPoint="0,0" EndPoint="1,0">
            <GradientStop Color="#38BDF8" Offset="0.0"/>
            <GradientStop Color="#3B82F6" Offset="1.0"/>
        </LinearGradientBrush>

        <LinearGradientBrush x:Key="LogoBgBrush" StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#2563EB" Offset="0.0"/>
            <GradientStop Color="#0EA5E9" Offset="1.0"/>
        </LinearGradientBrush>

        <Style x:Key="IconBtnStyle" TargetType="Button">
            <Setter Property="Width" Value="32"/>
            <Setter Property="Height" Value="32"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#94A3B8"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="8">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#1E293B"/>
                                <Setter Property="Foreground" Value="#F8FAFC"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="CloseBtnStyle" TargetType="Button" BasedOn="{StaticResource IconBtnStyle}">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="8">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#E11D48"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="PrimaryBtnStyle" TargetType="Button">
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="FontSize" Value="13.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="24,10"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{StaticResource PrimaryBtnBrush}" CornerRadius="10" Padding="{TemplateBinding Padding}">
                            <Border.Effect>
                                <DropShadowEffect Color="#0EA5E9" BlurRadius="16" ShadowDepth="0" Opacity="0.32"/>
                            </Border.Effect>
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{StaticResource PrimaryBtnHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Background" Value="#1E293B"/>
                                <Setter TargetName="Bd" Property="Effect" Value="{x:Null}"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="GhostBtnStyle" TargetType="Button">
            <Setter Property="Background" Value="#161F31"/>
            <Setter Property="Foreground" Value="#CBD5E1"/>
            <Setter Property="BorderBrush" Value="#2A374F"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Padding" Value="18,10"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#202D45"/>
                                <Setter TargetName="Bd" Property="BorderBrush" Value="#3E5070"/>
                                <Setter Property="Foreground" Value="#F8FAFC"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="DangerGhostBtnStyle" TargetType="Button" BasedOn="{StaticResource GhostBtnStyle}">
            <Setter Property="Foreground" Value="#FDA4AF"/>
            <Setter Property="BorderBrush" Value="#4C1D2D"/>
            <Setter Property="Background" Value="#1D1219"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#381423"/>
                                <Setter TargetName="Bd" Property="BorderBrush" Value="#F43F5E"/>
                                <Setter Property="Foreground" Value="#FFE4E6"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid Margin="18">
        <Border x:Name="RootCard"
                Background="{StaticResource WindowBgBrush}"
                BorderBrush="#27354F"
                BorderThickness="1"
                CornerRadius="18">
            <Border.Effect>
                <DropShadowEffect Color="#000000" BlurRadius="28" ShadowDepth="8" Opacity="0.62"/>
            </Border.Effect>

            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="1"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="1"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <Border Grid.RowSpan="5" CornerRadius="18" IsHitTestVisible="False">
                    <Border.Background>
                        <RadialGradientBrush Center="0.18,0.0" GradientOrigin="0.18,0.0" RadiusX="0.62" RadiusY="0.42">
                            <GradientStop Color="#220EA5E9" Offset="0.0"/>
                            <GradientStop Color="#000EA5E9" Offset="1.0"/>
                        </RadialGradientBrush>
                    </Border.Background>
                </Border>
                <Border Grid.RowSpan="5" CornerRadius="18" IsHitTestVisible="False">
                    <Border.Background>
                        <RadialGradientBrush Center="0.88,0.08" GradientOrigin="0.88,0.08" RadiusX="0.52" RadiusY="0.36">
                            <GradientStop Color="#1AF43F5E" Offset="0.0"/>
                            <GradientStop Color="#00F43F5E" Offset="1.0"/>
                        </RadialGradientBrush>
                    </Border.Background>
                </Border>

                <Border x:Name="HeaderBar" Grid.Row="0" Background="Transparent" Padding="26,20,20,18" CornerRadius="18,18,0,0">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>

                        <Border Grid.Column="0" Width="42" Height="42" CornerRadius="12" Background="{StaticResource LogoBgBrush}" VerticalAlignment="Center" Margin="0,0,14,0">
                            <Canvas Width="24" Height="24" HorizontalAlignment="Center" VerticalAlignment="Center">
                                <Path Stroke="#FFFFFF" StrokeThickness="2.4" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                      Data="M 16.5,7.2 A 7.2,7.2 0 1 1 7.5,7.2"/>
                                <Line X1="12" Y1="4.2" X2="12" Y2="11.2" Stroke="#FFFFFF" StrokeThickness="2.4" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                            </Canvas>
                        </Border>

                        <StackPanel Grid.Column="1" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="DeskSwitch" FontSize="21" FontWeight="Bold" Foreground="#F8FAFC" VerticalAlignment="Center"/>
                                <Border Margin="10,2,0,0" Padding="7,2" CornerRadius="6" Background="#1E293B" BorderBrush="#334155" BorderThickness="1" VerticalAlignment="Center">
                                    <TextBlock Text="v1.0" FontSize="10.5" FontWeight="SemiBold" Foreground="#7DD3FC"/>
                                </Border>
                            </StackPanel>
                            <TextBlock Text="Desktop shortcuts for Shutdown &amp; BIOS/UEFI Restart" FontSize="12.5" Foreground="#94A3B8" Margin="0,2,0,0"/>
                        </StackPanel>

                        <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                            <Border x:Name="FirmwareBadge" Margin="0,0,12,0" Padding="11,5" CornerRadius="12" Background="#0F2622" BorderBrush="#145345" BorderThickness="1" VerticalAlignment="Center">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                    <Ellipse x:Name="FirmwareDot" Width="7" Height="7" Fill="#10B981" Margin="0,0,7,0" VerticalAlignment="Center"/>
                                    <TextBlock x:Name="FirmwareText" Text="UEFI Ready" FontSize="11.5" FontWeight="SemiBold" Foreground="#6EE7B7" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Border>
                            <Button x:Name="BtnMin" Style="{StaticResource IconBtnStyle}" ToolTip="Minimize" Margin="0,0,4,0">
                                <Line X1="0" Y1="0" X2="11" Y2="0" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                            </Button>
                            <Button x:Name="BtnHeaderClose" Style="{StaticResource CloseBtnStyle}" ToolTip="Close">
                                <Path Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                      Data="M 0,0 L 10,10 M 10,0 L 0,10"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Border>

                <Rectangle Grid.Row="1" Fill="#1E293B"/>

                <StackPanel Grid.Row="2" Margin="26,20,26,18">
                    <TextBlock Text="CHOOSE SHORTCUTS" FontSize="10.5" FontWeight="Bold" Foreground="#64748B" Margin="2,0,0,10"/>

                    <Grid Margin="0,0,0,22">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="14"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>

                        <Border x:Name="CardShutdown" Grid.Column="0" CornerRadius="14" Background="#161E2E" BorderBrush="#FB7185" BorderThickness="1.6" Padding="16,15" Cursor="Hand">
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="Auto"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>
                                <Image x:Name="ImgPreviewShutdown" Grid.Column="0" Width="64" Height="64" VerticalAlignment="Center" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                    <Grid>
                                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                            <TextBlock Text="Shutdown" FontSize="15" FontWeight="Bold" Foreground="#F8FAFC"/>
                                            <Border Margin="8,1,0,0" Padding="6,1.5" CornerRadius="5" Background="#3B1522" VerticalAlignment="Center">
                                                <TextBlock Text="Default" FontSize="10" FontWeight="SemiBold" Foreground="#FDA4AF"/>
                                            </Border>
                                        </StackPanel>
                                        <Border x:Name="CheckShutdown" Width="22" Height="22" CornerRadius="11" HorizontalAlignment="Right" Background="#F43F5E" BorderBrush="#FB7185" BorderThickness="1">
                                            <Path x:Name="CheckMarkShutdown" Stroke="#FFFFFF" StrokeThickness="2.1" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Data="M 0,4.2 L 3.4,7.6 L 9.8,0" HorizontalAlignment="Center" VerticalAlignment="Center" Stretch="None"/>
                                        </Border>
                                    </Grid>
                                    <TextBlock Text="Shut down PC immediately" FontSize="12.5" Foreground="#CBD5E1" Margin="0,5,0,0"/>
                                    <TextBlock Text="shutdown.exe /s /t 0" FontSize="11" FontFamily="Consolas" Foreground="#64748B" Margin="0,2,0,6"/>
                                    <Border HorizontalAlignment="Left" Padding="7,2" CornerRadius="6" Background="#0D2821">
                                        <TextBlock Text="No UAC required" FontSize="10.5" FontWeight="SemiBold" Foreground="#6EE7B7"/>
                                    </Border>
                                </StackPanel>
                            </Grid>
                        </Border>

                        <Border x:Name="CardBios" Grid.Column="2" CornerRadius="14" Background="#161E2E" BorderBrush="#38BDF8" BorderThickness="1.6" Padding="16,15" Cursor="Hand">
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="Auto"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>
                                <Image x:Name="ImgPreviewBios" Grid.Column="0" Width="64" Height="64" VerticalAlignment="Center" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                    <Grid>
                                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                            <TextBlock Text="BIOS-UEFI" FontSize="15" FontWeight="Bold" Foreground="#F8FAFC"/>
                                            <Border x:Name="BiosChipBadge" Margin="8,1,0,0" Padding="6,1.5" CornerRadius="5" Background="#0F2C44" VerticalAlignment="Center">
                                                <TextBlock x:Name="BiosChipText" Text="UEFI" FontSize="10" FontWeight="SemiBold" Foreground="#7DD3FC"/>
                                            </Border>
                                        </StackPanel>
                                        <Border x:Name="CheckBios" Width="22" Height="22" CornerRadius="11" HorizontalAlignment="Right" Background="#0EA5E9" BorderBrush="#38BDF8" BorderThickness="1">
                                            <Path x:Name="CheckMarkBios" Stroke="#FFFFFF" StrokeThickness="2.1" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Data="M 0,4.2 L 3.4,7.6 L 9.8,0" HorizontalAlignment="Center" VerticalAlignment="Center" Stretch="None"/>
                                        </Border>
                                    </Grid>
                                    <TextBlock Text="Restart into BIOS/UEFI setup" FontSize="12.5" Foreground="#CBD5E1" Margin="0,5,0,0"/>
                                    <TextBlock Text="shutdown.exe /r /fw /t 0" FontSize="11" FontFamily="Consolas" Foreground="#64748B" Margin="0,2,0,6"/>
                                    <Border x:Name="BiosPermBadge" HorizontalAlignment="Left" Padding="7,2" CornerRadius="6" Background="#0E253A">
                                        <TextBlock x:Name="BiosPermText" Text="Uses UAC prompt" FontSize="10.5" FontWeight="SemiBold" Foreground="#7DD3FC"/>
                                    </Border>
                                </StackPanel>
                            </Grid>
                        </Border>
                    </Grid>

                    <Grid Margin="2,0,2,10">
                        <TextBlock Text="ICON DESIGN" FontSize="10.5" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center"/>
                        <TextBlock x:Name="TxtSelectedThemeLabel" Text="Selected: Obsidian Glow" FontSize="11.5" Foreground="#7DD3FC" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                    </Grid>

                    <Grid Margin="0,0,0,18">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="12"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="12"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="12"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>

                        <Border x:Name="ThemeCard_obsidian" Grid.Column="0" CornerRadius="14" Background="#161E2E" BorderBrush="#38BDF8" BorderThickness="1.8" Padding="10,12" Cursor="Hand">
                            <StackPanel>
                                <Border CornerRadius="10" Background="#0C111B" BorderBrush="#1F2B40" BorderThickness="1" Padding="8,14" Margin="0,0,0,10">
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                                        <Image x:Name="Thumb_obsidian_shutdown" Width="44" Height="44" Margin="0,0,8,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                        <Image x:Name="Thumb_obsidian_bios" Width="44" Height="44" RenderOptions.BitmapScalingMode="HighQuality"/>
                                    </StackPanel>
                                </Border>
                                <TextBlock Text="Obsidian Glow" FontSize="13" FontWeight="SemiBold" Foreground="#F8FAFC" HorizontalAlignment="Center"/>
                                <TextBlock Text="Dark Glass" FontSize="11" Foreground="#94A3B8" HorizontalAlignment="Center" Margin="0,2,0,0"/>
                            </StackPanel>
                        </Border>

                        <Border x:Name="ThemeCard_vivid" Grid.Column="2" CornerRadius="14" Background="#161E2E" BorderBrush="#253249" BorderThickness="1.2" Padding="10,12" Cursor="Hand">
                            <StackPanel>
                                <Border CornerRadius="10" Background="#111827" BorderBrush="#1F2B40" BorderThickness="1" Padding="8,14" Margin="0,0,0,10">
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                                        <Image x:Name="Thumb_vivid_shutdown" Width="44" Height="44" Margin="0,0,8,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                        <Image x:Name="Thumb_vivid_bios" Width="44" Height="44" RenderOptions.BitmapScalingMode="HighQuality"/>
                                    </StackPanel>
                                </Border>
                                <TextBlock Text="Vivid Fluent" FontSize="13" FontWeight="SemiBold" Foreground="#F8FAFC" HorizontalAlignment="Center"/>
                                <TextBlock Text="Vibrant Color" FontSize="11" Foreground="#94A3B8" HorizontalAlignment="Center" Margin="0,2,0,0"/>
                            </StackPanel>
                        </Border>

                        <Border x:Name="ThemeCard_frost" Grid.Column="4" CornerRadius="14" Background="#161E2E" BorderBrush="#253249" BorderThickness="1.2" Padding="10,12" Cursor="Hand">
                            <StackPanel>
                                <Border CornerRadius="10" Background="#182235" BorderBrush="#26344D" BorderThickness="1" Padding="8,14" Margin="0,0,0,10">
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                                        <Image x:Name="Thumb_frost_shutdown" Width="44" Height="44" Margin="0,0,8,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                        <Image x:Name="Thumb_frost_bios" Width="44" Height="44" RenderOptions.BitmapScalingMode="HighQuality"/>
                                    </StackPanel>
                                </Border>
                                <TextBlock Text="Frost Light" FontSize="13" FontWeight="SemiBold" Foreground="#F8FAFC" HorizontalAlignment="Center"/>
                                <TextBlock Text="Clean Light" FontSize="11" Foreground="#94A3B8" HorizontalAlignment="Center" Margin="0,2,0,0"/>
                            </StackPanel>
                        </Border>

                        <Border x:Name="ThemeCard_neon" Grid.Column="6" CornerRadius="14" Background="#161E2E" BorderBrush="#253249" BorderThickness="1.2" Padding="10,12" Cursor="Hand">
                            <StackPanel>
                                <Border CornerRadius="10" Background="#06080F" BorderBrush="#1A2438" BorderThickness="1" Padding="8,14" Margin="0,0,0,10">
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                                        <Image x:Name="Thumb_neon_shutdown" Width="44" Height="44" Margin="0,0,8,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                                        <Image x:Name="Thumb_neon_bios" Width="44" Height="44" RenderOptions.BitmapScalingMode="HighQuality"/>
                                    </StackPanel>
                                </Border>
                                <TextBlock Text="Cyber Neon" FontSize="13" FontWeight="SemiBold" Foreground="#F8FAFC" HorizontalAlignment="Center"/>
                                <TextBlock Text="OLED Neon" FontSize="11" Foreground="#94A3B8" HorizontalAlignment="Center" Margin="0,2,0,0"/>
                            </StackPanel>
                        </Border>
                    </Grid>

                    <Border CornerRadius="11" Background="#121A29" BorderBrush="#222F46" BorderThickness="1" Padding="14,10">
                        <Grid>
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="DESKTOP" FontSize="10" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center" Margin="0,0,10,0"/>
                                <TextBlock x:Name="TxtDesktopPath" Text="" FontSize="12" FontFamily="Consolas" Foreground="#CBD5E1" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxWidth="470"/>
                            </StackPanel>
                            <Border HorizontalAlignment="Right" Padding="8,2.5" CornerRadius="6" Background="#1C273B" VerticalAlignment="Center">
                                <TextBlock x:Name="TxtScopeBadge" Text="Current User" FontSize="11" FontWeight="SemiBold" Foreground="#94A3B8"/>
                            </Border>
                        </Grid>
                    </Border>

                    <Border x:Name="StatusBanner" Visibility="Collapsed" Margin="0,12,0,0" CornerRadius="11" Padding="14,10" BorderThickness="1" Background="#0D2821" BorderBrush="#15604D">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Ellipse x:Name="StatusDot" Grid.Column="0" Width="8" Height="8" Fill="#10B981" Margin="0,1,10,0" VerticalAlignment="Center"/>
                            <TextBlock x:Name="StatusBannerText" Grid.Column="1" Text="" FontSize="12.5" Foreground="#A7F3D0" TextWrapping="Wrap"/>
                        </Grid>
                    </Border>

                    <TextBlock x:Name="TxtBiosWarning" Visibility="Collapsed" Text="Legacy BIOS detected: BIOS-UEFI Restart requires UEFI and is unchecked by default. Click the card to override."
                               FontSize="11.5" Foreground="#FCD34D" TextWrapping="Wrap" Margin="2,10,2,0"/>
                </StackPanel>

                <Rectangle Grid.Row="3" Fill="#1E293B"/>

                <Grid Grid.Row="4" Margin="26,16,26,20">
                    <Button x:Name="BtnUninstall" Style="{StaticResource DangerGhostBtnStyle}" Content="Uninstall" HorizontalAlignment="Left" Visibility="Collapsed"/>
                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                        <Button x:Name="BtnClose" Style="{StaticResource GhostBtnStyle}" Content="Close" Margin="0,0,10,0"/>
                        <Button x:Name="BtnInstall" Style="{StaticResource PrimaryBtnStyle}" Content="Install DeskSwitch"/>
                    </StackPanel>
                </Grid>
            </Grid>
        </Border>
    </Grid>
</Window>
'@

        $window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader([xml]$xaml)))

        $ctrl = @{}
        foreach ($name in @(
            'HeaderBar', 'BtnMin', 'BtnHeaderClose',
            'FirmwareBadge', 'FirmwareDot', 'FirmwareText',
            'CardShutdown', 'CheckShutdown', 'CheckMarkShutdown', 'ImgPreviewShutdown',
            'CardBios', 'CheckBios', 'CheckMarkBios', 'ImgPreviewBios',
            'BiosChipBadge', 'BiosChipText', 'BiosPermBadge', 'BiosPermText',
            'TxtSelectedThemeLabel',
            'ThemeCard_obsidian', 'ThemeCard_vivid', 'ThemeCard_frost', 'ThemeCard_neon',
            'Thumb_obsidian_shutdown', 'Thumb_obsidian_bios',
            'Thumb_vivid_shutdown', 'Thumb_vivid_bios',
            'Thumb_frost_shutdown', 'Thumb_frost_bios',
            'Thumb_neon_shutdown', 'Thumb_neon_bios',
            'TxtDesktopPath', 'TxtScopeBadge',
            'StatusBanner', 'StatusDot', 'StatusBannerText', 'TxtBiosWarning',
            'BtnUninstall', 'BtnClose', 'BtnInstall'
        )) {
            $ctrl[$name] = $window.FindName($name)
        }

        $brushes    = New-Object System.Windows.Media.BrushConverter
        $thumbCache = @{}
        $state      = [ordered]@{
            Theme       = $selectedTheme
            Shutdown    = $wantShutdown
            Bios        = $wantBios
            IsInstalled = ($null -ne $manifest)
            Busy        = $false
            Pending     = @()
            Timer       = $null
        }

        $ctrl['TxtDesktopPath'].Text = $targetDesktop
        $ctrl['TxtScopeBadge'].Text  = if ($AllUsers) { 'All Users' } else { 'Current User' }

        if ($firmwareType -eq 'BIOS') {
            $ctrl['FirmwareText'].Text         = 'Legacy BIOS'
            $ctrl['FirmwareText'].Foreground   = $brushes.ConvertFromString('#FCD34D')
            $ctrl['FirmwareDot'].Fill          = $brushes.ConvertFromString('#F59E0B')
            $ctrl['FirmwareBadge'].Background  = $brushes.ConvertFromString('#2B200B')
            $ctrl['FirmwareBadge'].BorderBrush = $brushes.ConvertFromString('#784A0C')
            $ctrl['BiosChipText'].Text         = 'Legacy'
            $ctrl['BiosChipText'].Foreground   = $brushes.ConvertFromString('#FCD34D')
            $ctrl['BiosChipBadge'].Background  = $brushes.ConvertFromString('#33240D')
            $ctrl['TxtBiosWarning'].Visibility = 'Visible'
        }
        elseif ($firmwareType -eq 'Unknown') {
            $ctrl['FirmwareText'].Text         = 'Firmware Check'
            $ctrl['FirmwareText'].Foreground   = $brushes.ConvertFromString('#CBD5E1')
            $ctrl['FirmwareDot'].Fill          = $brushes.ConvertFromString('#94A3B8')
            $ctrl['FirmwareBadge'].Background  = $brushes.ConvertFromString('#1E293B')
            $ctrl['FirmwareBadge'].BorderBrush = $brushes.ConvertFromString('#334155')
        }

        function Show-Banner {
            param([ValidateSet('Success', 'Info', 'Error')][string]$Kind, [string]$Message)
            $palette = @{
                Success = @('#0D2821', '#15604D', '#10B981', '#A7F3D0')
                Info    = @('#0F2235', '#1D4B73', '#38BDF8', '#BAE6FD')
                Error   = @('#2E111B', '#7A203A', '#F43F5E', '#FECDD3')
            }[$Kind]
            $ctrl['StatusBanner'].Background     = $brushes.ConvertFromString($palette[0])
            $ctrl['StatusBanner'].BorderBrush    = $brushes.ConvertFromString($palette[1])
            $ctrl['StatusDot'].Fill              = $brushes.ConvertFromString($palette[2])
            $ctrl['StatusBannerText'].Foreground = $brushes.ConvertFromString($palette[3])
            $ctrl['StatusBannerText'].Text       = $Message
            $ctrl['StatusBanner'].Visibility     = 'Visible'
        }

        function Set-ToggleCardState {
            param([string]$Prefix, [bool]$Selected, [string]$BorderHex, [string]$FillHex)
            $card = $ctrl["Card$Prefix"]
            $chk  = $ctrl["Check$Prefix"]
            $mark = $ctrl["CheckMark$Prefix"]
            if ($Selected) {
                $card.BorderBrush     = $brushes.ConvertFromString($BorderHex)
                $card.BorderThickness = New-Object System.Windows.Thickness(1.6)
                $card.Opacity         = 1.0
                $chk.Background       = $brushes.ConvertFromString($FillHex)
                $chk.BorderBrush      = $brushes.ConvertFromString($BorderHex)
                $mark.Visibility      = 'Visible'
            }
            else {
                $card.BorderBrush     = $brushes.ConvertFromString('#253249')
                $card.BorderThickness = New-Object System.Windows.Thickness(1.2)
                $card.Opacity         = 0.62
                $chk.Background       = $brushes.ConvertFromString('#1E293B')
                $chk.BorderBrush      = $brushes.ConvertFromString('#334155')
                $mark.Visibility      = 'Collapsed'
            }
        }

        function Update-HeroIcons {
            $t = $state.Theme
            if ($thumbCache.ContainsKey("$t-shutdown")) { $ctrl['ImgPreviewShutdown'].Source = $thumbCache["$t-shutdown"] }
            if ($thumbCache.ContainsKey("$t-bios"))     { $ctrl['ImgPreviewBios'].Source     = $thumbCache["$t-bios"] }
        }

        function Update-Ui {
            Set-ToggleCardState 'Shutdown' $state.Shutdown '#FB7185' '#F43F5E'
            Set-ToggleCardState 'Bios'     $state.Bios     '#38BDF8' '#0EA5E9'

            foreach ($entry in $themeCatalog) {
                $card = $ctrl["ThemeCard_$($entry.Id)"]
                if ($entry.Id -eq $state.Theme) {
                    $card.BorderBrush     = $brushes.ConvertFromString($entry.Accent)
                    $card.BorderThickness = New-Object System.Windows.Thickness(1.8)
                    $card.Background      = $brushes.ConvertFromString('#1B263B')
                    $ctrl['TxtSelectedThemeLabel'].Text       = "Selected: $($entry.Name)"
                    $ctrl['TxtSelectedThemeLabel'].Foreground = $brushes.ConvertFromString($entry.Accent)
                }
                else {
                    $card.BorderBrush     = $brushes.ConvertFromString('#253249')
                    $card.BorderThickness = New-Object System.Windows.Thickness(1.2)
                    $card.Background      = $brushes.ConvertFromString('#141C2B')
                }
            }

            Update-HeroIcons

            $hasSelection = $state.Shutdown -or $state.Bios
            $ctrl['BtnInstall'].IsEnabled   = $hasSelection -and -not $state.Busy
            $ctrl['BtnClose'].IsEnabled     = -not $state.Busy
            $ctrl['BtnUninstall'].IsEnabled = -not $state.Busy
            $ctrl['BtnUninstall'].Visibility = if ($state.IsInstalled) { 'Visible' } else { 'Collapsed' }

            $ctrl['BtnInstall'].Content = if (-not $hasSelection) { 'Select a shortcut' }
                                          elseif ($state.IsInstalled) { 'Update DeskSwitch' }
                                          else { 'Install DeskSwitch' }
        }

        function Start-ThumbnailLoad {
            $pending = @()
            foreach ($entry in $themeCatalog) {
                $t = $entry.Id
                foreach ($kind in @('shutdown', 'bios')) {
                    $fileKind = if ($kind -eq 'bios') { 'bios-uefi' } else { 'shutdown' }
                    $relPath  = "assets/preview/thumbs/$t-$fileKind.png"
                    $local    = if ($localRoot) { Join-Path $localRoot ($relPath -replace '/', '\') } else { $null }
                    $key      = "$t-$kind"
                    $img      = $ctrl["Thumb_${t}_${kind}"]

                    if ($local -and (Test-Path -LiteralPath $local)) {
                        try {
                            $bmp = New-BitmapFromBytes ([IO.File]::ReadAllBytes($local))
                            $thumbCache[$key] = $bmp
                            $img.Source = $bmp
                        }
                        catch {}
                    }
                    else {
                        try {
                            $wc = New-Object Net.WebClient
                            $pending += [pscustomobject]@{
                                Key    = $key
                                Img    = $img
                                Client = $wc
                                Task   = $wc.DownloadDataTaskAsync("$rawBase/$relPath")
                                Done   = $false
                            }
                        }
                        catch {}
                    }
                }
            }

            Update-HeroIcons

            $state.Pending = $pending

            if ($state.Pending.Count -gt 0) {
                # Poll completed downloads on the UI thread to avoid PS 5.1 runspace errors in async callbacks
                $state.Timer = New-Object System.Windows.Threading.DispatcherTimer
                $state.Timer.Interval = [TimeSpan]::FromMilliseconds(60)
                $state.Timer.Add_Tick({
                    $remaining = 0
                    foreach ($item in $state.Pending) {
                        if ($item.Done) { continue }
                        if ($item.Task.IsCompleted) {
                            $item.Done = $true
                            try {
                                if (-not $item.Task.IsFaulted -and -not $item.Task.IsCanceled) {
                                    $bytes = $item.Task.Result
                                    if ($null -ne $bytes -and $bytes.Length -gt 0) {
                                        $bmp = New-BitmapFromBytes $bytes
                                        $thumbCache[$item.Key] = $bmp
                                        $item.Img.Source = $bmp
                                        Update-HeroIcons
                                    }
                                }
                            }
                            catch {}
                            finally {
                                if ($null -ne $item.Client) {
                                    $item.Client.Dispose()
                                    $item.Client = $null
                                }
                            }
                        }
                        else { $remaining++ }
                    }
                    if ($remaining -eq 0 -and $null -ne $state.Timer) { $state.Timer.Stop() }
                })
                $window.Add_Closed({
                    if ($null -ne $state.Timer) { $state.Timer.Stop() }
                    foreach ($item in $state.Pending) {
                        if ($null -ne $item.Client) {
                            $item.Client.Dispose()
                            $item.Client = $null
                        }
                    }
                })
                $state.Timer.Start()
            }
        }

        $ctrl['HeaderBar'].Add_MouseLeftButtonDown({
            if ($_.LeftButton -eq [System.Windows.Input.MouseButtonState]::Pressed) { $window.DragMove() }
        })
        $ctrl['BtnMin'].Add_Click({ $window.WindowState = 'Minimized' })
        $ctrl['BtnHeaderClose'].Add_Click({ $window.Close() })
        $ctrl['BtnClose'].Add_Click({ $window.Close() })

        $ctrl['CardShutdown'].Add_MouseLeftButtonUp({ $state.Shutdown = -not $state.Shutdown; Update-Ui })
        $ctrl['CardBios'].Add_MouseLeftButtonUp({ $state.Bios = -not $state.Bios; Update-Ui })

        foreach ($entry in $themeCatalog) {
            $card = $ctrl["ThemeCard_$($entry.Id)"]
            $card.Tag = $entry.Id
            $card.Add_MouseLeftButtonUp({ $state.Theme = [string]$this.Tag; Update-Ui })
        }

        $ctrl['BtnInstall'].Add_Click({
            if ($state.Busy) { return }
            $state.Busy = $true
            $ctrl['BtnInstall'].Content = 'Installing...'
            Update-Ui
            $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
            try {
                $res = Install-DeskSwitchCore -WantShutdown $state.Shutdown -WantBios $state.Bios -SelectedTheme $state.Theme
                $state.IsInstalled = $true
                $names = ($res.Shortcuts | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) }) -join ' & '
                $themeName = ($themeCatalog | Where-Object { $_.Id -eq $res.Theme } | Select-Object -First 1).Name
                Show-Banner 'Success' "Installed $names ($themeName)."
            }
            catch {
                Show-Banner 'Error' $_.Exception.Message
            }
            finally {
                $state.Busy = $false
                Update-Ui
            }
        })

        $ctrl['BtnUninstall'].Add_Click({
            if ($state.Busy) { return }
            $state.Busy = $true
            $ctrl['BtnUninstall'].Content = 'Removing...'
            Update-Ui
            $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
            try {
                $removed = Uninstall-DeskSwitchCore
                $state.IsInstalled = $false
                Show-Banner 'Info' "Removed DeskSwitch ($($removed.Count) shortcut(s) deleted)."
            }
            catch {
                Show-Banner 'Error' $_.Exception.Message
            }
            finally {
                $ctrl['BtnUninstall'].Content = 'Uninstall'
                $state.Busy = $false
                Update-Ui
            }
        })

        Update-Ui
        Start-ThumbnailLoad

        $window.Add_ContentRendered({
            $window.Topmost = $true
            [void]$window.Activate()
            $window.Topmost = $false
        })

        [void]$window.ShowDialog()
        return 0
    }

    $hasCliFlag = $Cli -or $SkipShutdown -or $SkipBios -or $ForceBios -or $AllUsers -or $NoPause -or
                  (-not [string]::IsNullOrWhiteSpace($DesktopPath)) -or (-not [string]::IsNullOrWhiteSpace($InstallDir))

    $useGui = $Gui -or ((-not $hasCliFlag) -and [Environment]::UserInteractive)

    if ($useGui) {
        try {
            return (Show-DeskSwitchGui)
        }
        catch {
            Write-Status 'ERROR' $_.Exception.Message
            if (Test-FromExplorer) {
                try {
                    Add-Type -AssemblyName PresentationFramework
                    [void][System.Windows.MessageBox]::Show($_.Exception.Message, 'DeskSwitch', 'OK', 'Error')
                }
                catch {}
            }
            return 1
        }
    }

    $exitCode = 0
    try {
        $fw = Get-FirmwareType
        $wantShutdown = -not $SkipShutdown
        $wantBios     = -not $SkipBios

        if ($wantBios -and $fw -eq 'BIOS' -and -not $ForceBios) {
            $wantBios = $false
            Write-Status 'WARN' 'Legacy BIOS detected. Skipping BIOS-UEFI Restart (use -ForceBios to override).'
        }

        $res = Install-DeskSwitchCore -WantShutdown $wantShutdown -WantBios $wantBios -SelectedTheme $Theme

        foreach ($w in $res.Warnings) { Write-Status 'WARN' $w }
        foreach ($sc in $res.Shortcuts) { Write-Status 'OK' "Created $(Split-Path -Leaf $sc)" }
        Write-Status 'OK' "Installed DeskSwitch ($($res.Theme)) to $($res.DesktopPath)"
        Write-Status 'INFO' "Uninstall: powershell -Command `"iwr -UseBasicParsing $rawBase/uninstall.ps1 | iex`""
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

$code = Invoke-DeskSwitch
Remove-Item -Path 'Function:\Invoke-DeskSwitch' -ErrorAction SilentlyContinue

if (-not [string]::IsNullOrEmpty($MyInvocation.MyCommand.Path)) {
    exit $code
}
$global:LASTEXITCODE = $code
