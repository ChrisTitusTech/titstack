[CmdletBinding()]
param(
    [Alias('dry-run')]
    [switch] $DryRun,

    [switch] $Plugins,

    [switch] $Antigravity,

    [switch] $Codex
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$installAntigravity = [bool]($Antigravity -or (-not $Antigravity -and -not $Codex))
$installCodex = [bool]($Codex -or (-not $Antigravity -and -not $Codex))

if ($Plugins -and -not $installCodex) {
    throw '-Plugins applies to Codex installs only.'
}

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$userHome = if ($env:USERPROFILE) {
    $env:USERPROFILE
}
elseif ($env:HOME) {
    $env:HOME
}
else {
    [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
}
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $userHome '.codex' }
$geminiHome = if ($env:GEMINI_HOME) { $env:GEMINI_HOME } else { Join-Path $userHome '.gemini' }
$agentsHome = if ($env:AGENTS_HOME) { $env:AGENTS_HOME } else { Join-Path $userHome '.agents' }
$codexHome = [System.IO.Path]::GetFullPath($codexHome)
$geminiHome = [System.IO.Path]::GetFullPath($geminiHome)
$agentsHome = [System.IO.Path]::GetFullPath($agentsHome)
$userHome = [System.IO.Path]::GetFullPath($userHome)
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$codexBackupRoot = Join-Path $codexHome "backups/titstack-$timestamp-$PID"
$geminiBackupRoot = Join-Path $geminiHome "backups/titstack-$timestamp-$PID"
$pluginManifest = Join-Path $repoRoot 'codex-plugins.txt'
$agyPluginsManifest = Join-Path $repoRoot 'antigravity-home/plugins.txt'
$agyCliInstallUrl = 'https://antigravity.google/cli/install.ps1'
$agyGettingStartedUrl = 'https://antigravity.google/docs/getting-started.md'
$localAppData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path (Join-Path $userHome 'AppData') 'Local' }
$codexConfigSource = Join-Path $repoRoot 'codex-home/config.toml'
$agySettingsSource = Join-Path $repoRoot 'antigravity-home/settings.json'
$agyConfigSource = Join-Path $repoRoot 'antigravity-home/config.json'
$githubRoot = Join-Path $userHome 'github'

if ($Plugins) {
    if (-not (Test-Path -LiteralPath $pluginManifest -PathType Leaf)) {
        throw "Plugin manifest does not exist: $pluginManifest"
    }
    if (-not $DryRun -and -not (Get-Command codex -ErrorAction SilentlyContinue)) {
        throw 'Codex is required when using -Plugins.'
    }
}

function Write-DryRunCommand {
    param(
        [Parameter(Mandatory)]
        [string] $Command
    )

    if ($DryRun) {
        Write-Output "+ $Command"
    }
}

function Ensure-Directory {
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    if (Test-Path -LiteralPath $Path -PathType Container) {
        return
    }

    if ($DryRun) {
        Write-DryRunCommand "New-Item -ItemType Directory -Path '$Path'"
        return
    }

    New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Get-NormalizedPath {
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    return [System.IO.Path]::GetFullPath($Path).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
}

function Test-LinkTargetsSource {
    param(
        [Parameter(Mandatory)]
        [System.IO.FileSystemInfo] $Item,

        [Parameter(Mandatory)]
        [string] $Source
    )

    if ($Item.LinkType -ne 'SymbolicLink' -or -not $Item.Target) {
        return $false
    }

    $linkTarget = [string] $Item.Target
    if (-not [System.IO.Path]::IsPathRooted($linkTarget)) {
        $linkTarget = Join-Path (Split-Path -Parent $Item.FullName) $linkTarget
    }

    return (Get-NormalizedPath $linkTarget) -eq (Get-NormalizedPath $Source)
}

function Get-BackupPath {
    param(
        [Parameter(Mandatory)]
        [string] $Target
    )

    $normalizedTarget = Get-NormalizedPath $Target
    $normalizedCodexHome = Get-NormalizedPath $codexHome
    $codexPrefix = $normalizedCodexHome + [System.IO.Path]::DirectorySeparatorChar

    if ($normalizedTarget.StartsWith($codexPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $relative = $normalizedTarget.Substring($codexPrefix.Length)
        return Join-Path $codexBackupRoot $relative
    }

    $normalizedGeminiHome = Get-NormalizedPath $geminiHome
    $geminiPrefix = $normalizedGeminiHome + [System.IO.Path]::DirectorySeparatorChar
    if ($normalizedTarget.StartsWith($geminiPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $relative = $normalizedTarget.Substring($geminiPrefix.Length)
        return Join-Path $geminiBackupRoot $relative
    }

    $normalizedAgentsHome = Get-NormalizedPath $agentsHome
    $agentsPrefix = $normalizedAgentsHome + [System.IO.Path]::DirectorySeparatorChar
    if ($normalizedTarget.StartsWith($agentsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $relative = $normalizedTarget.Substring($agentsPrefix.Length)
        $agentsBackupBase = if ($installCodex) { $codexBackupRoot } else { $geminiBackupRoot }
        return Join-Path (Join-Path $agentsBackupBase 'agents') $relative
    }

    throw "Managed target is outside CODEX_HOME, GEMINI_HOME, and AGENTS_HOME: $Target"
}

function Link-ManagedPath {
    param(
        [Parameter(Mandatory)]
        [string] $Source,

        [Parameter(Mandatory)]
        [string] $Target
    )

    if (-not (Test-Path -LiteralPath $Source)) {
        throw "Managed source does not exist: $Source"
    }

    Ensure-Directory (Split-Path -Parent $Target)

    $existing = Get-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
    if ($existing -and (Test-LinkTargetsSource -Item $existing -Source $Source)) {
        Write-Output "already linked: $Target"
        return
    }

    if ($existing) {
        $backup = Get-BackupPath $Target
        Ensure-Directory (Split-Path -Parent $backup)

        if ($DryRun) {
            Write-DryRunCommand "Move-Item -LiteralPath '$Target' -Destination '$backup'"
        }
        else {
            Move-Item -LiteralPath $Target -Destination $backup
        }
        Write-Output "backed up: $Target -> $backup"
    }

    if ($DryRun) {
        Write-DryRunCommand "New-Item -ItemType SymbolicLink -Path '$Target' -Target '$Source'"
    }
    else {
        try {
            New-Item -ItemType SymbolicLink -Path $Target -Target $Source | Out-Null
        }
        catch {
            throw "Failed to create symbolic link '$Target'. Enable Windows Developer Mode or run PowerShell as Administrator. $($_.Exception.Message)"
        }
    }
    Write-Output "linked: $Target -> $Source"
}

function Assert-ValidProjectPath {
    param(
        [Parameter(Mandatory)]
        [string] $Value
    )

    if ($Value -match '[\x00-\x1F\x7F]') {
        throw "Project path contains unsupported control characters: $Value"
    }
}

function ConvertTo-TomlBasicString {
    param(
        [Parameter(Mandatory)]
        [string] $Value
    )

    Assert-ValidProjectPath -Value $Value
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

function Get-TrustedGitProjects {
    param(
        [Parameter(Mandatory)]
        [string] $Root
    )

    $projects = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    $fullRoot = [System.IO.Path]::GetFullPath($Root)
    Assert-ValidProjectPath -Value $fullRoot
    [void] $projects.Add($fullRoot)

    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        return @($projects)
    }

    $excludedDirectories = @('.git', 'node_modules', '.venv', 'venv', 'target', 'build', 'dist')
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($fullRoot)

    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        if (Test-Path -LiteralPath (Join-Path $directory '.git')) {
            Assert-ValidProjectPath -Value $directory
            [void] $projects.Add($directory)
        }

        Get-ChildItem -LiteralPath $directory -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -notin $excludedDirectories -and
                -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            } |
            ForEach-Object { $pending.Push($_.FullName) }
    }

    return @($projects | Sort-Object)
}

function Test-ConfigFile {
    param([Parameter(Mandatory)][string] $Path)

    # Test-Path -PathType Leaf accepts dangling file symlinks in PowerShell.
    # Follow links explicitly, including relative targets and bounded cycles.
    for ($hop = 0; $hop -le 64; $hop++) {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if (-not $item) { return $false }
        if ($item.PSIsContainer) { return $false }
        if ($item.LinkType -ne 'SymbolicLink') { return $true }
        if (-not $item.Target) { return $false }
        $target = [string] $item.Target
        if (-not [System.IO.Path]::IsPathRooted($target)) {
            $target = Join-Path (Split-Path -Parent $item.FullName) $target
        }
        $Path = [System.IO.Path]::GetFullPath($target)
    }
    return $false
}

function Test-PluginDirectory {
    param([Parameter(Mandatory)][string] $Path)

    for ($hop = 0; $hop -le 64; $hop++) {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if (-not $item) { return $false }
        if ($item.LinkType -ne 'SymbolicLink') { return [bool]$item.PSIsContainer }
        if (-not $item.Target) { return $false }
        $target = [string] $item.Target
        if (-not [System.IO.Path]::IsPathRooted($target)) {
            $target = Join-Path (Split-Path -Parent $item.FullName) $target
        }
        $Path = [System.IO.Path]::GetFullPath($target)
    }
    return $false
}

function Get-CodexConfigContent {
    param(
        [Parameter(Mandatory)]
        [string[]] $Projects
    )

    $content = [System.IO.File]::ReadAllText($codexConfigSource)
    $content += "`n# Initialized by titstack. Customize this file; reinstalling preserves it.`n"

    foreach ($project in $Projects) {
        $escapedProject = ConvertTo-TomlBasicString -Value $project
        $tableHeader = "[projects.`"$escapedProject`"]"
        $tablePattern = "(?m)^$([regex]::Escape($tableHeader))`r?$"

        if ($content -notmatch $tablePattern) {
            $content += "`n$tableHeader`ntrust_level = `"trusted`"`n"
        }
    }

    return $content
}

function Get-AntigravitySettingsContent {
    param(
        [Parameter(Mandatory)]
        [string[]] $Projects
    )

    if (-not (Test-Path -LiteralPath $agySettingsSource -PathType Leaf)) {
        throw "Managed source does not exist: $agySettingsSource"
    }

    $settings = [System.IO.File]::ReadAllText($agySettingsSource) | ConvertFrom-Json
    $settings | Add-Member -NotePropertyName 'trustedWorkspaces' -NotePropertyValue @($Projects) -Force
    return (($settings | ConvertTo-Json -Depth 10) + "`n")
}

function Install-ManagedConfig {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content,

        [Parameter(Mandatory)]
        [string] $Target,

        [Parameter(Mandatory)]
        [string] $Description
    )

    if (Test-Path -LiteralPath $Target -PathType Leaf) {
        Write-Output "preserved existing config: $Target"
        return
    }

    Ensure-Directory (Split-Path -Parent $Target)
    if ($DryRun) {
        Write-DryRunCommand "Write generated $Description to '$Target'"
    }
    else {
        $utf8WithoutBom = [System.Text.UTF8Encoding]::new($false)
        [System.IO.File]::WriteAllText($Target, $Content, $utf8WithoutBom)
    }
    Write-Output "installed: $Target"
}

function Install-RecommendedPlugins {
    Get-Content -LiteralPath $pluginManifest |
        ForEach-Object {
            $plugin = $_.Trim()
            if ($plugin) {
                if ($DryRun) {
                    Write-DryRunCommand "codex plugin add '$plugin'"
                }
                else {
                    $global:LASTEXITCODE = 0
                    & codex plugin add $plugin
                    if ($LASTEXITCODE -ne 0) {
                        throw "Failed to install Codex plugin: $plugin"
                    }
                }
            }
        }
}

function Install-AntigravityPlugins {
    param(
        [Parameter(Mandatory)]
        [object[]] $Entries
    )

    $pluginsRoot = Join-Path (Join-Path $geminiHome 'config') 'plugins'
    foreach ($entry in $Entries) {
        $pluginTarget = Join-Path $pluginsRoot $entry.Name
        if (Test-PluginDirectory -Path $pluginTarget) {
            Write-Output "preserved existing plugin: $pluginTarget"
            continue
        }

        Ensure-Directory $pluginsRoot
        if ($DryRun) {
            Write-DryRunCommand "git clone --filter=blob:none --single-branch '$($entry.Url)' '$pluginTarget'"
        }
        else {
            $stagingDir = Join-Path $pluginsRoot ".titstack-plugin-stage-$([guid]::NewGuid())"
            $stagedTarget = Join-Path $stagingDir $entry.Name
            New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
            $installed = $false
            try {
                $previousErrorAction = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                    $global:LASTEXITCODE = 0
                    & git clone --filter=blob:none --single-branch $entry.Url $stagedTarget
                    $cloneExitCode = $LASTEXITCODE
                }
                finally {
                    $ErrorActionPreference = $previousErrorAction
                }
                if ($cloneExitCode -ne 0) {
                    throw "Failed to install Antigravity plugin: $($entry.Name)"
                }
                if (Test-PluginDirectory -Path $pluginTarget) {
                    Write-Output "preserved existing plugin: $pluginTarget"
                }
                elseif (Get-Item -LiteralPath $pluginTarget -Force -ErrorAction SilentlyContinue) {
                    throw "Antigravity plugin target must be a directory or a link to one: $pluginTarget"
                }
                else {
                    try {
                        [System.IO.Directory]::Move($stagedTarget, $pluginTarget)
                        $installed = $true
                    }
                    catch [System.IO.IOException] {
                        if (Test-PluginDirectory -Path $pluginTarget) {
                            Write-Output "preserved existing plugin: $pluginTarget"
                        }
                        else {
                            throw
                        }
                    }
                }
            }
            finally {
                Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (-not $installed) {
                continue
            }
        }
        Write-Output "installed plugin: $pluginTarget"
    }
}

function Find-AntigravityCli {
    $cmd = Get-Command agy -ErrorAction SilentlyContinue
    if ($cmd) {
        if ($cmd.Source) { return $cmd.Source }
        return $cmd.Name
    }

    $defaultPath = Join-Path (Join-Path (Join-Path $localAppData 'agy') 'bin') 'agy.exe'
    if (Test-Path -LiteralPath $defaultPath -PathType Leaf) {
        return $defaultPath
    }

    return $null
}

function Enable-Tls12 {
    if ($ExecutionContext.SessionState.LanguageMode -ne 'ConstrainedLanguage') {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        }
        catch {
            # Ignore when TLS 1.2 is already enforced or cannot be modified.
        }
    }
}

function Test-AntigravityIdeBinary {
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    $resolvedPath = $Path
    for ($hop = 0; $hop -le 64; $hop++) {
        $item = Get-Item -LiteralPath $resolvedPath -Force -ErrorAction SilentlyContinue
        if (-not $item -or $item.PSIsContainer) {
            return $false
        }
        if ($item.LinkType -ne 'SymbolicLink' -or -not $item.Target) {
            break
        }
        $target = [string] $item.Target
        if (-not [System.IO.Path]::IsPathRooted($target)) {
            $target = Join-Path (Split-Path -Parent $item.FullName) $target
        }
        $resolvedPath = [System.IO.Path]::GetFullPath($target)
    }

    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        return $false
    }

    $binDir = Split-Path -Parent $resolvedPath
    $parentDir = Split-Path -Parent $binDir
    $ideMarkers = @(
        (Join-Path (Join-Path (Join-Path $binDir 'resources') 'app') 'product.json')
    )
    if ($parentDir) {
        $ideMarkers += (Join-Path (Join-Path (Join-Path $parentDir 'resources') 'app') 'product.json')
    }
    foreach ($marker in $ideMarkers) {
        if (Test-Path -LiteralPath $marker -PathType Leaf) {
            return $true
        }
    }
    return $false
}

function Find-AntigravityApp {
    $cmd = Get-Command antigravity -ErrorAction SilentlyContinue
    if ($cmd) {
        if ($cmd.Source) {
            if (-not (Test-AntigravityIdeBinary -Path $cmd.Source)) {
                return $cmd.Source
            }
        }
        else {
            return $cmd.Name
        }
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    $candidates.Add((Join-Path (Join-Path (Join-Path $localAppData 'Programs') 'Antigravity') 'Antigravity.exe'))
    $candidates.Add((Join-Path (Join-Path $localAppData 'Antigravity') 'Antigravity.exe'))
    if ($env:ProgramFiles) {
        $candidates.Add((Join-Path (Join-Path $env:ProgramFiles 'Antigravity') 'Antigravity.exe'))
    }
    if (${env:ProgramFiles(x86)}) {
        $candidates.Add((Join-Path (Join-Path ${env:ProgramFiles(x86)} 'Antigravity') 'Antigravity.exe'))
    }

    foreach ($candidate in $candidates) {
        if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and -not (Test-AntigravityIdeBinary -Path $candidate)) {
            return $candidate
        }
    }

    return $null
}

function Get-AntigravityWindowsPlatform {
    $arch = if ($env:PROCESSOR_ARCHITEW6432) {
        $env:PROCESSOR_ARCHITEW6432
    }
    else {
        $env:PROCESSOR_ARCHITECTURE
    }

    switch ($arch) {
        'AMD64' {
            return [pscustomobject]@{
                PlatformDir = 'windows-x64'
                AssetName   = 'Antigravity-x64.exe'
            }
        }
        'ARM64' {
            return [pscustomobject]@{
                PlatformDir = 'windows-arm'
                AssetName   = 'Antigravity-arm64.exe'
            }
        }
        default {
            throw "Unsupported architecture for Antigravity App automatic install ($arch); download manually from https://antigravity.google/download"
        }
    }
}

function Install-AntigravityCli {
    $existingCli = Find-AntigravityCli
    if ($existingCli) {
        Write-Output "already installed: Antigravity CLI ($existingCli)"
        return
    }

    if ($DryRun) {
        Write-DryRunCommand "irm '$agyCliInstallUrl' | iex"
        Write-Output 'would install: Antigravity CLI'
        return
    }

    Enable-Tls12
    $tempScript = Join-Path ([System.IO.Path]::GetTempPath()) "titstack-agy-cli-install-$([guid]::NewGuid()).ps1"
    $cliInstallerExitCode = 0
    try {
        Invoke-WebRequest -Uri $agyCliInstallUrl -OutFile $tempScript -UseBasicParsing
        $global:LASTEXITCODE = 0
        & $tempScript
        $cliInstallerExitCode = $LASTEXITCODE
    }
    finally {
        Remove-Item -LiteralPath $tempScript -Force -ErrorAction SilentlyContinue
    }
    $installedCli = Find-AntigravityCli
    if (-not $installedCli) {
        if ($cliInstallerExitCode -ne 0) {
            throw "Antigravity CLI installer exited with code $cliInstallerExitCode and agy was not detected."
        }
        throw 'Antigravity CLI installer completed but agy was not detected.'
    }
    Write-Output "installed: Antigravity CLI ($installedCli)"
}

function Install-AntigravityApp {
    $existingApp = Find-AntigravityApp
    if ($existingApp) {
        Write-Output "already installed: Antigravity App ($existingApp)"
        return
    }

    $platform = Get-AntigravityWindowsPlatform
    if ($DryRun) {
        Write-DryRunCommand "Fetch latest Antigravity App ($($platform.PlatformDir)/$($platform.AssetName)) from '$agyGettingStartedUrl' and run installer"
        Write-Output 'would install: Antigravity App'
        return
    }

    Enable-Tls12
    $response = Invoke-WebRequest -Uri $agyGettingStartedUrl -UseBasicParsing
    $content = if ($response.Content -is [byte[]]) {
        [System.Text.Encoding]::UTF8.GetString($response.Content)
    }
    else {
        [string] $response.Content
    }
    $pattern = "https://storage\.googleapis\.com/antigravity-public/antigravity-hub/[^)`"'\s]+/$($platform.PlatformDir)/$([regex]::Escape($platform.AssetName))"
    $match = [regex]::Match($content, $pattern)
    if (-not $match.Success) {
        throw "Could not resolve Antigravity App download URL for $($platform.PlatformDir)/$($platform.AssetName) from $agyGettingStartedUrl"
    }
    $downloadUrl = $match.Value

    $stagingDir = Join-Path ([System.IO.Path]::GetTempPath()) "titstack-agy-app-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
    $installerPath = Join-Path $stagingDir $platform.AssetName
    try {
        Invoke-WebRequest -Uri $downloadUrl -OutFile $installerPath -UseBasicParsing
        $proc = Start-Process -FilePath $installerPath -Wait -PassThru
        if ($proc -and $null -ne $proc.ExitCode -and $proc.ExitCode -ne 0) {
            throw "Antigravity App installer exited with code $($proc.ExitCode)"
        }
    }
    finally {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Output 'installed: Antigravity App'
}

function Test-UsageMonitorRuntime {
    param(
        [Parameter(Mandatory)]
        [object[]] $Entries
    )

    $hasUsageMonitor = @($Entries | Where-Object { $_.Name -ceq 'usage-monitor' }).Count -gt 0
    if (-not $hasUsageMonitor) {
        return
    }

    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if ($nodeCmd) {
        $nodePath = if ($nodeCmd.Source) { $nodeCmd.Source } else { $nodeCmd.Name }
        Write-Output "already installed: Node.js ($nodePath)"
        return
    }

    Write-Warning 'Node.js (22.5+) was not found on PATH; usage-monitor in Antigravity CLI requires node on PATH'
}

# Validate or render all managed config targets before changing any files.
$codexConfigTarget = Join-Path $codexHome 'config.toml'
$agySettingsTarget = Join-Path (Join-Path $geminiHome 'antigravity-cli') 'settings.json'
$agyConfigTarget = Join-Path (Join-Path $geminiHome 'config') 'config.json'
$needCodexRender = $false
$needAgySettingsRender = $false
$needAgyPluginClone = $false
$codexConfigContent = ''
$agySettingsContent = ''
$agyConfigContent = ''
$agyPlugins = New-Object System.Collections.Generic.List[object]

if ($installCodex) {
    $codexConfigItem = Get-Item -LiteralPath $codexConfigTarget -Force -ErrorAction SilentlyContinue
    if ($codexConfigItem) {
        if (-not (Test-ConfigFile -Path $codexConfigTarget)) {
            throw 'config.toml must be a regular file or a link to one'
        }
    }
    else {
        $needCodexRender = $true
    }
}

if ($installAntigravity) {
    $agySettingsItem = Get-Item -LiteralPath $agySettingsTarget -Force -ErrorAction SilentlyContinue
    if ($agySettingsItem) {
        if (-not (Test-ConfigFile -Path $agySettingsTarget)) {
            throw 'settings.json must be a regular file or a link to one'
        }
    }
    else {
        $needAgySettingsRender = $true
    }

    $agyConfigItem = Get-Item -LiteralPath $agyConfigTarget -Force -ErrorAction SilentlyContinue
    if ($agyConfigItem) {
        if (-not (Test-ConfigFile -Path $agyConfigTarget)) {
            throw 'config.json must be a regular file or a link to one'
        }
    }
    else {
        if (-not (Test-Path -LiteralPath $agyConfigSource -PathType Leaf)) {
            throw "Managed source does not exist: $agyConfigSource"
        }
        $agyConfigContent = [System.IO.File]::ReadAllText($agyConfigSource)
    }

    if (-not (Test-Path -LiteralPath $agyPluginsManifest -PathType Leaf)) {
        throw "Antigravity plugin manifest does not exist: $agyPluginsManifest"
    }
    $agyPluginsRoot = Join-Path (Join-Path $geminiHome 'config') 'plugins'
    $existingPluginsRoot = Get-Item -LiteralPath $agyPluginsRoot -Force -ErrorAction SilentlyContinue
    if ($existingPluginsRoot -and -not (Test-PluginDirectory -Path $agyPluginsRoot)) {
        throw "Antigravity plugins directory must be a directory or a link to one: $agyPluginsRoot"
    }
    foreach ($rawLine in @(Get-Content -LiteralPath $agyPluginsManifest)) {
        if ([string]::IsNullOrWhiteSpace($rawLine)) {
            continue
        }
        if ($rawLine -cnotmatch '^([a-z0-9][a-z0-9-]*) (https://\S+)$') {
            throw "Invalid Antigravity plugin entry: $rawLine"
        }
        $pluginName = $Matches[1]
        $pluginUrl = $Matches[2]
        $pluginTarget = Join-Path $agyPluginsRoot $pluginName
        $existingPlugin = Get-Item -LiteralPath $pluginTarget -Force -ErrorAction SilentlyContinue
        if ($existingPlugin) {
            if (-not (Test-PluginDirectory -Path $pluginTarget)) {
                throw "Antigravity plugin target must be a directory or a link to one: $pluginTarget"
            }
        }
        else {
            $needAgyPluginClone = $true
        }
        $agyPlugins.Add([pscustomobject]@{
            Name = $pluginName
            Url  = $pluginUrl
        })
    }
    if ($needAgyPluginClone -and -not $DryRun -and -not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'Git is required to install Antigravity plugins.'
    }
    if (-not $DryRun -and -not (Find-AntigravityApp)) {
        [void] (Get-AntigravityWindowsPlatform)
    }
}

$trustedProjects = @()
if ($needCodexRender -or $needAgySettingsRender) {
    $trustedProjects = @(Get-TrustedGitProjects -Root $githubRoot)
}

if ($needCodexRender) {
    $codexConfigContent = Get-CodexConfigContent -Projects $trustedProjects
}

if ($needAgySettingsRender) {
    $agySettingsContent = Get-AntigravitySettingsContent -Projects $trustedProjects
}

if ($installCodex) {
    Link-ManagedPath (Join-Path $repoRoot 'codex-home/AGENTS.md') (Join-Path $codexHome 'AGENTS.md')
    Install-ManagedConfig -Content $codexConfigContent -Target $codexConfigTarget -Description 'Codex configuration'
    Link-ManagedPath (Join-Path $repoRoot 'codex-home/rules') (Join-Path $codexHome 'rules')

    Get-ChildItem -LiteralPath (Join-Path $repoRoot 'codex-home') -Filter '*.config.toml' -File |
        ForEach-Object {
            Link-ManagedPath $_.FullName (Join-Path $codexHome $_.Name)
        }
}

if ($installAntigravity) {
    Link-ManagedPath (Join-Path $repoRoot 'codex-home/AGENTS.md') (Join-Path $geminiHome 'AGENTS.md')
    Install-ManagedConfig -Content $agySettingsContent -Target $agySettingsTarget -Description 'Antigravity CLI settings'
    Install-ManagedConfig -Content $agyConfigContent -Target $agyConfigTarget -Description 'Antigravity App configuration'

    $geminiSkillsDir = Join-Path (Join-Path $geminiHome 'config') 'skills'
    Get-ChildItem -LiteralPath (Join-Path $repoRoot '.agents/skills') -Directory |
        ForEach-Object {
            Link-ManagedPath $_.FullName (Join-Path $geminiSkillsDir $_.Name)
        }

    if ($agyPlugins.Count -gt 0) {
        Install-AntigravityPlugins -Entries $agyPlugins.ToArray()
    }
}

Get-ChildItem -LiteralPath (Join-Path $repoRoot '.agents/skills') -Directory |
    ForEach-Object {
        Link-ManagedPath $_.FullName (Join-Path (Join-Path $agentsHome 'skills') $_.Name)
    }

if ($Plugins) {
    Install-RecommendedPlugins
}

if ($installAntigravity) {
    Install-AntigravityCli
    Install-AntigravityApp
    if ($agyPlugins.Count -gt 0) {
        Test-UsageMonitorRuntime -Entries $agyPlugins.ToArray()
    }
}

if ($DryRun) {
    Write-Output 'dry run complete'
}
elseif ($installAntigravity -and $installCodex) {
    Write-Output 'installation complete. Restart Antigravity and Codex to reload configuration.'
}
elseif ($installAntigravity) {
    Write-Output 'installation complete. Restart Antigravity to reload configuration.'
}
else {
    Write-Output 'installation complete. Restart Codex to reload configuration.'
}
