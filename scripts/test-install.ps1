[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$taskTestRoot = Join-Path ([System.IO.Path]::GetTempPath()) "titstack-install-test-$([guid]::NewGuid())"
$testCodexHome = Join-Path $taskTestRoot 'codex home'
$testGeminiHome = Join-Path $taskTestRoot 'gemini home'
$testAgentsHome = Join-Path $taskTestRoot 'agents home'
$testUserHome = Join-Path $taskTestRoot 'user home'
$testGitHubRepo = Join-Path (Join-Path (Join-Path $testUserHome 'github') 'nested') 'project'
$previousCodexHome = [Environment]::GetEnvironmentVariable('CODEX_HOME', 'Process')
$previousGeminiHome = [Environment]::GetEnvironmentVariable('GEMINI_HOME', 'Process')
$previousAgentsHome = [Environment]::GetEnvironmentVariable('AGENTS_HOME', 'Process')
$previousPluginTestLog = [Environment]::GetEnvironmentVariable('CODEX_PLUGIN_TEST_LOG', 'Process')
$previousGitTestLog = [Environment]::GetEnvironmentVariable('AGY_GIT_TEST_LOG', 'Process')
$previousUserProfile = [Environment]::GetEnvironmentVariable('USERPROFILE', 'Process')
$previousLocalAppData = [Environment]::GetEnvironmentVariable('LOCALAPPDATA', 'Process')
$previousWebTestLog = [Environment]::GetEnvironmentVariable('AGY_WEB_TEST_LOG', 'Process')
$previousProcTestLog = [Environment]::GetEnvironmentVariable('AGY_PROC_TEST_LOG', 'Process')
$previousPath = [Environment]::GetEnvironmentVariable('PATH', 'Process')

function Assert-Condition {
    param(
        [Parameter(Mandatory)]
        [bool] $Condition,

        [Parameter(Mandatory)]
        [string] $Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Link {
    param(
        [Parameter(Mandatory)]
        [string] $Target,

        [Parameter(Mandatory)]
        [string] $Source
    )

    $item = Get-Item -LiteralPath $Target -Force
    Assert-Condition ($item.LinkType -eq 'SymbolicLink') "Expected symbolic link: $Target"

    $linkTarget = [string] $item.Target
    if (-not [System.IO.Path]::IsPathRooted($linkTarget)) {
        $linkTarget = Join-Path (Split-Path -Parent $item.FullName) $linkTarget
    }

    $actual = [System.IO.Path]::GetFullPath($linkTarget)
    $expected = [System.IO.Path]::GetFullPath($Source)
    Assert-Condition ($actual -eq $expected) "Unexpected link target: $Target"
}

try {
    function global:git {
        if ($env:AGY_GIT_TEST_LOG) {
            Add-Content -LiteralPath $env:AGY_GIT_TEST_LOG -Value ($args -join ' ')
        }
        if ($args.Count -ge 2 -and $args[0] -eq 'clone') {
            $target = [string] $args[$args.Count - 1]
            New-Item -ItemType Directory -Path $target -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $target 'plugin.json') -Value "{`"name`":`"$(Split-Path -Leaf $target)`"}"
        }
        $global:LASTEXITCODE = 0
    }

    function global:agy {
        $global:LASTEXITCODE = 0
    }

    function global:antigravity {
        $global:LASTEXITCODE = 0
    }

    function global:node {
        $global:LASTEXITCODE = 0
    }

    New-Item -ItemType Directory -Path $testCodexHome -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $testGeminiHome 'antigravity-cli') -Force | Out-Null
    $existingPluginDir = Join-Path (Join-Path (Join-Path $testGeminiHome 'config') 'plugins') 'usage-monitor'
    New-Item -ItemType Directory -Path $existingPluginDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $existingPluginDir 'marker.txt') -Value 'existing plugin marker'
    New-Item -ItemType Directory -Path (Join-Path $testGitHubRepo '.git') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $testCodexHome 'AGENTS.md') -Value 'original global instructions'
    Set-Content -LiteralPath (Join-Path $testGeminiHome 'AGENTS.md') -Value 'original gemini instructions'
    $existingAgySettingsPath = Join-Path (Join-Path $testGeminiHome 'antigravity-cli') 'settings.json'
    $existingAgyConfigPath = Join-Path (Join-Path $testGeminiHome 'config') 'config.json'
    Set-Content -LiteralPath $existingAgySettingsPath -Value '{"model":"Gemini 4 Hydrogen (Low)","toolPermission":"request-review"}'
    Set-Content -LiteralPath $existingAgyConfigPath -Value '{"plugins":{"personal":{"enabled":true}},"userSettings":{"permissionPreset":"AGENT_PERMISSION_PRESET_AUTO"}}'
    $originalAgySettingsHash = (Get-FileHash -LiteralPath $existingAgySettingsPath).Hash
    $originalAgyConfigHash = (Get-FileHash -LiteralPath $existingAgyConfigPath).Hash
    Set-Content -LiteralPath (Join-Path $testCodexHome 'config.toml') -Value @'
# Personal settings and formatting must survive upgrades.
model = "personal-model"
model_reasoning_effort = "low"
approval_policy = "on-request"
sandbox_mode = "workspace-write"

notify = [
  "example-notifier",
  "turn-ended",
]

[plugins."example@personal"]
enabled = true

[marketplaces.personal]
source = "example"

[hooks.state]

[hooks.state."example"]
trusted_hash = "sha256:example"

[notice]
hide_example = true

[mcp_servers.node_repl]
command = "node"

[shell_environment_policy.set]
EXAMPLE_RUNTIME_PATH = "example"

[mcp_servers.photocraft]
command = "my-photocraft-wrapper"
args = ["mcp"]

[mcp_servers.custom]
command = "custom-server"

[projects."/personal/project"]
trust_level = "untrusted"

[features]
fast_mode = true
'@
    $originalConfigHash = (Get-FileHash -LiteralPath (Join-Path $testCodexHome 'config.toml')).Hash

    $existingGitLog = Join-Path $taskTestRoot 'existing-git-calls.log'
    $env:AGY_GIT_TEST_LOG = $existingGitLog
    $env:USERPROFILE = $testUserHome
    $env:CODEX_HOME = $testCodexHome
    $env:GEMINI_HOME = $testGeminiHome
    $env:AGENTS_HOME = $testAgentsHome
    & (Join-Path $repoRoot 'scripts/install.ps1') | Out-Null
    Assert-Condition (-not (Test-Path -LiteralPath $existingGitLog)) 'Installation cloned over an existing Antigravity plugin'
    Assert-Condition (
        (Get-Content -LiteralPath (Join-Path $existingPluginDir 'marker.txt') -Raw).Trim() -eq 'existing plugin marker'
    ) 'Installation changed existing Antigravity plugin content'
    Remove-Item Env:AGY_GIT_TEST_LOG -ErrorAction SilentlyContinue

    Assert-Link (Join-Path $testCodexHome 'AGENTS.md') (Join-Path $repoRoot 'codex-home/AGENTS.md')
    Assert-Link (Join-Path $testGeminiHome 'AGENTS.md') (Join-Path $repoRoot 'codex-home/AGENTS.md')
    $installedConfigPath = Join-Path $testCodexHome 'config.toml'
    $installedConfig = Get-Item -LiteralPath $installedConfigPath -Force
    Assert-Condition ($installedConfig.LinkType -ne 'SymbolicLink') "Expected generated config file: $installedConfigPath"
    Assert-Condition (
        (Get-FileHash -LiteralPath $installedConfigPath).Hash -eq $originalConfigHash
    ) 'Installation changed existing config'
    Assert-Condition (
        (Get-FileHash -LiteralPath $existingAgySettingsPath).Hash -eq $originalAgySettingsHash
    ) 'Installation changed existing Antigravity settings.json'
    Assert-Condition (
        (Get-FileHash -LiteralPath $existingAgyConfigPath).Hash -eq $originalAgyConfigHash
    ) 'Installation changed existing Antigravity config.json'
    Assert-Link (Join-Path $testCodexHome 'rules') (Join-Path $repoRoot 'codex-home/rules')
    Assert-Link (Join-Path $testCodexHome 'ollama.config.toml') (Join-Path $repoRoot 'codex-home/ollama.config.toml')
    Assert-Link (Join-Path $testCodexHome 'llamacpp.config.toml') (Join-Path $repoRoot 'codex-home/llamacpp.config.toml')
    Assert-Link (Join-Path $testCodexHome 'photocraft.config.toml') (Join-Path $repoRoot 'codex-home/photocraft.config.toml')

    Get-ChildItem -LiteralPath (Join-Path $repoRoot '.agents/skills') -Directory |
        ForEach-Object {
            Assert-Link (Join-Path (Join-Path $testAgentsHome 'skills') $_.Name) $_.FullName
            Assert-Link (Join-Path (Join-Path (Join-Path $testGeminiHome 'config') 'skills') $_.Name) $_.FullName
        }

    $geminiInstructionBackups = @(
        Get-ChildItem -LiteralPath (Join-Path $testGeminiHome 'backups') -Filter 'AGENTS.md' -File -Recurse
    )
    Assert-Condition ($geminiInstructionBackups.Count -eq 1) "Expected one Gemini AGENTS.md backup, found $($geminiInstructionBackups.Count)"
    $geminiBackupContent = Get-Content -LiteralPath $geminiInstructionBackups[0].FullName -Raw
    Assert-Condition ($geminiBackupContent.Trim() -eq 'original gemini instructions') 'Gemini AGENTS.md backup content changed'

    $instructionBackups = @(
        Get-ChildItem -LiteralPath (Join-Path $testCodexHome 'backups') -Filter 'AGENTS.md' -File -Recurse
    )
    Assert-Condition ($instructionBackups.Count -eq 1) "Expected one AGENTS.md backup, found $($instructionBackups.Count)"
    $backupContent = Get-Content -LiteralPath $instructionBackups[0].FullName -Raw
    Assert-Condition ($backupContent.Trim() -eq 'original global instructions') 'AGENTS.md backup content changed'
    $configBackups = @(
        Get-ChildItem -LiteralPath (Join-Path $testCodexHome 'backups') -Filter 'config.toml' -File -Recurse
    )
    Assert-Condition ($configBackups.Count -eq 0) "Expected no config.toml backups, found $($configBackups.Count)"

    & (Join-Path $repoRoot 'scripts/install.ps1') | Out-Null
    Assert-Link (Join-Path $testCodexHome 'AGENTS.md') (Join-Path $repoRoot 'codex-home/AGENTS.md')
    $instructionBackups = @(
        Get-ChildItem -LiteralPath (Join-Path $testCodexHome 'backups') -Filter 'AGENTS.md' -File -Recurse
    )
    Assert-Condition ($instructionBackups.Count -eq 1) 'Idempotent install created another AGENTS.md backup'
    $configBackups = @(
        Get-ChildItem -LiteralPath (Join-Path $testCodexHome 'backups') -Filter 'config.toml' -File -Recurse
    )
    Assert-Condition ($configBackups.Count -eq 0) 'Idempotent install created another config.toml backup'
    Assert-Condition (
        (Get-FileHash -LiteralPath $installedConfigPath).Hash -eq $originalConfigHash
    ) 'Repeat installation changed existing config'
    & (Join-Path $repoRoot 'scripts/install.ps1') -DryRun | Out-Null
    Assert-Condition (
        (Get-FileHash -LiteralPath $installedConfigPath).Hash -eq $originalConfigHash
    ) 'Dry-run changed existing config'

    $linkedConfig = Join-Path $taskTestRoot 'personal-config.toml'
    Move-Item -LiteralPath $installedConfigPath -Destination $linkedConfig
    New-Item -ItemType SymbolicLink -Path $installedConfigPath -Target $linkedConfig | Out-Null
    & (Join-Path $repoRoot 'scripts/install.ps1') | Out-Null
    Assert-Link $installedConfigPath $linkedConfig
    Assert-Condition (
        (Get-FileHash -LiteralPath $linkedConfig).Hash -eq $originalConfigHash
    ) 'Installation changed linked config'

    Remove-Item -LiteralPath $installedConfigPath
    New-Item -ItemType HardLink -Path $installedConfigPath -Target $linkedConfig | Out-Null
    & (Join-Path $repoRoot 'scripts/install.ps1') | Out-Null
    Assert-Condition ((Get-Item -LiteralPath $installedConfigPath).LinkType -eq 'HardLink') 'Installation replaced hard-linked config'
    Assert-Condition ((Get-FileHash -LiteralPath $installedConfigPath).Hash -eq $originalConfigHash) 'Installation changed hard-linked config'

    $pluginLog = Join-Path $taskTestRoot 'plugin-calls.log'
    $env:CODEX_PLUGIN_TEST_LOG = $pluginLog
    function global:codex {
        Add-Content -LiteralPath $env:CODEX_PLUGIN_TEST_LOG -Value ($args -join ' ')
        $global:LASTEXITCODE = 0
    }

    $freshGitLog = Join-Path $taskTestRoot 'fresh-git-calls.log'
    $env:AGY_GIT_TEST_LOG = $freshGitLog
    $env:CODEX_HOME = Join-Path $taskTestRoot 'plugin codex'
    $env:GEMINI_HOME = Join-Path $taskTestRoot 'plugin gemini'
    $env:AGENTS_HOME = Join-Path $taskTestRoot 'plugin agents'
    & (Join-Path $repoRoot 'scripts/install.ps1') -Plugins | Out-Null

    $freshPluginsRoot = Join-Path (Join-Path $env:GEMINI_HOME 'config') 'plugins'
    $freshPluginDir = Join-Path $freshPluginsRoot 'usage-monitor'
    Assert-Condition (Test-Path -LiteralPath (Join-Path $freshPluginDir 'plugin.json') -PathType Leaf) 'Fresh Antigravity install did not clone usage-monitor plugin'
    $actualGitCall = (Get-Content -LiteralPath $freshGitLog -Raw).Trim()
    $expectedGitPrefix = "clone --filter=blob:none --single-branch https://github.com/yuhuan-dev/antigravity-usage-monitor.git $(Join-Path $freshPluginsRoot '.titstack-plugin-stage-')"
    Assert-Condition (
        $actualGitCall.StartsWith($expectedGitPrefix) -and $actualGitCall.EndsWith("$([System.IO.Path]::DirectorySeparatorChar)usage-monitor")
    ) 'Installer did not clone usage-monitor with expected staged git arguments'
    $leftoverStages = @(Get-ChildItem -LiteralPath $freshPluginsRoot -Directory -Force -Filter '.titstack-plugin-stage-*')
    Assert-Condition ($leftoverStages.Count -eq 0) 'Installer left behind plugin staging directory'

    $freshConfigPath = Join-Path $env:CODEX_HOME 'config.toml'
    $freshContent = [System.IO.File]::ReadAllText($freshConfigPath)
    $escapedGitHubRoot = (Join-Path $testUserHome 'github').Replace('\', '\\')
    $escapedGitHubRepo = $testGitHubRepo.Replace('\', '\\')
    Assert-Condition ($freshContent.Contains("[projects.`"$escapedGitHubRoot`"]")) 'Fresh config lacks GitHub root'
    Assert-Condition ($freshContent.Contains("[projects.`"$escapedGitHubRepo`"]")) 'Fresh config lacks nested repository'
    Assert-Condition ($freshContent.Contains('fast_mode = false')) 'Fresh config lacks defaults'

    $freshAgySettingsPath = Join-Path (Join-Path $env:GEMINI_HOME 'antigravity-cli') 'settings.json'
    $freshAgyConfigPath = Join-Path (Join-Path $env:GEMINI_HOME 'config') 'config.json'
    $freshAgySettings = [System.IO.File]::ReadAllText($freshAgySettingsPath) | ConvertFrom-Json
    $freshAgyConfig = [System.IO.File]::ReadAllText($freshAgyConfigPath) | ConvertFrom-Json
    Assert-Condition ($freshAgySettings.model -eq 'Gemini 4 Neon (Medium)') 'Fresh Antigravity settings lacks Neon Medium model'
    Assert-Condition ($freshAgySettings.toolPermission -eq 'always-proceed') 'Fresh Antigravity settings lacks always-proceed'
    Assert-Condition ($freshAgySettings.allowNonWorkspaceAccess -eq $true) 'Fresh Antigravity settings lacks allowNonWorkspaceAccess'
    Assert-Condition ($freshAgySettings.enableTerminalSandbox -eq $false) 'Fresh Antigravity settings lacks disabled sandbox'
    Assert-Condition ($freshAgySettings.trustedWorkspaces -contains (Join-Path $testUserHome 'github')) 'Fresh Antigravity settings lacks GitHub root'
    Assert-Condition ($freshAgySettings.trustedWorkspaces -contains $testGitHubRepo) 'Fresh Antigravity settings lacks nested repo'
    Assert-Condition ($freshAgyConfig.userSettings.permissionPreset -eq 'AGENT_PERMISSION_PRESET_TURBO') 'Fresh Antigravity config lacks Turbo preset'
    Assert-Condition ($freshAgyConfig.userSettings.nonWorkspaceFileAccessPolicy -eq 'AGENT_SETTING_POLICY_ALLOW') 'Fresh Antigravity config lacks allow non-workspace policy'
    Assert-Condition ($freshAgyConfig.userSettings.enableTerminalSandbox -eq $false) 'Fresh Antigravity config lacks disabled sandbox'
    Assert-Condition ($freshAgyConfig.userSettings.globalPermissionGrants.allow -contains 'command(*)') 'Fresh Antigravity config lacks globalPermissionGrants allow rules'
    Assert-Condition ($freshAgyConfig.userSettings.globalPermissionGrants.deny -contains 'command(gh repo delete)') 'Fresh Antigravity config lacks globalPermissionGrants deny rules'
    Assert-Condition ($freshAgyConfig.userSettings.globalPermissionGrants.deny -contains 'command(git reset --hard)') 'Fresh Antigravity config lacks git reset --hard deny guard'

    $freshHash = (Get-FileHash -LiteralPath $freshConfigPath).Hash
    $freshAgySettingsHash = (Get-FileHash -LiteralPath $freshAgySettingsPath).Hash
    $freshAgyConfigHash = (Get-FileHash -LiteralPath $freshAgyConfigPath).Hash
    $repeatGitLog = Join-Path $taskTestRoot 'repeat-git-calls.log'
    $env:AGY_GIT_TEST_LOG = $repeatGitLog
    & (Join-Path $repoRoot 'scripts/install.ps1') | Out-Null
    Assert-Condition (-not (Test-Path -LiteralPath $repeatGitLog)) 'Repeat installation re-cloned existing Antigravity plugin'
    Remove-Item Env:AGY_GIT_TEST_LOG -ErrorAction SilentlyContinue
    Assert-Condition ((Get-FileHash -LiteralPath $freshConfigPath).Hash -eq $freshHash) 'Repeat installation changed initialized config'
    Assert-Condition ((Get-FileHash -LiteralPath $freshAgySettingsPath).Hash -eq $freshAgySettingsHash) 'Repeat installation changed initialized Antigravity settings'
    Assert-Condition ((Get-FileHash -LiteralPath $freshAgyConfigPath).Hash -eq $freshAgyConfigHash) 'Repeat installation changed initialized Antigravity config'

    $expectedPluginCalls = @(
        Get-Content -LiteralPath (Join-Path $repoRoot 'codex-plugins.txt') |
            ForEach-Object { "plugin add $($_.Trim())" }
    )
    $actualPluginCalls = @(Get-Content -LiteralPath $pluginLog)
    Assert-Condition (
        ($actualPluginCalls.Count -eq $expectedPluginCalls.Count) -and
        (($actualPluginCalls -join "`n") -eq ($expectedPluginCalls -join "`n"))
    ) 'Installer did not install the expected Codex plugins'

    $agyOnlyCodex = Join-Path $taskTestRoot 'agy only codex'
    $agyOnlyGemini = Join-Path $taskTestRoot 'agy only gemini'
    $agyOnlyAgents = Join-Path $taskTestRoot 'agy only agents'
    $env:CODEX_HOME = $agyOnlyCodex
    $env:GEMINI_HOME = $agyOnlyGemini
    $env:AGENTS_HOME = $agyOnlyAgents
    $agyOnlyOut = (& (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity) -join "`n"
    Assert-Condition ($agyOnlyOut -like '*already installed: Node.js*') '-Antigravity did not report detected Node.js'
    Assert-Condition (-not (Test-Path -LiteralPath $agyOnlyCodex)) '-Antigravity created CODEX_HOME'
    Assert-Link (Join-Path $agyOnlyGemini 'AGENTS.md') (Join-Path $repoRoot 'codex-home/AGENTS.md')
    Assert-Condition (Test-Path -LiteralPath (Join-Path (Join-Path $agyOnlyGemini 'antigravity-cli') 'settings.json') -PathType Leaf) '-Antigravity did not create settings.json'
    Assert-Condition (Test-Path -LiteralPath (Join-Path (Join-Path $agyOnlyGemini 'config') 'config.json') -PathType Leaf) '-Antigravity did not create config.json'
    Assert-Condition (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path (Join-Path $agyOnlyGemini 'config') 'plugins') 'usage-monitor') 'plugin.json') -PathType Leaf) '-Antigravity did not clone usage-monitor plugin'

    $pluginsRejected = $false
    try {
        & (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity -Plugins | Out-Null
    }
    catch {
        $pluginsRejected = $_.Exception.Message -like '*-Plugins applies to Codex installs only*'
    }
    Assert-Condition $pluginsRejected '-Antigravity -Plugins should fail'

    $codexOnlyCodex = Join-Path $taskTestRoot 'codex only codex'
    $codexOnlyGemini = Join-Path $taskTestRoot 'codex only gemini'
    $codexOnlyAgents = Join-Path $taskTestRoot 'codex only agents'
    $env:CODEX_HOME = $codexOnlyCodex
    $env:GEMINI_HOME = $codexOnlyGemini
    $env:AGENTS_HOME = $codexOnlyAgents
    & (Join-Path $repoRoot 'scripts/install.ps1') -Codex | Out-Null
    Assert-Condition (-not (Test-Path -LiteralPath $codexOnlyGemini)) '-Codex created GEMINI_HOME'
    Assert-Link (Join-Path $codexOnlyCodex 'AGENTS.md') (Join-Path $repoRoot 'codex-home/AGENTS.md')

    $dryRunCodexHome = Join-Path $taskTestRoot 'dry run codex'
    $dryRunGeminiHome = Join-Path $taskTestRoot 'dry run gemini'
    $dryRunAgentsHome = Join-Path $taskTestRoot 'dry run agents'
    $dryRunPluginLog = Join-Path $taskTestRoot 'dry-run-plugin-calls.log'
    $dryRunGitLog = Join-Path $taskTestRoot 'dry-run-git-calls.log'
    $env:CODEX_PLUGIN_TEST_LOG = $dryRunPluginLog
    $env:AGY_GIT_TEST_LOG = $dryRunGitLog
    $env:CODEX_HOME = $dryRunCodexHome
    $env:GEMINI_HOME = $dryRunGeminiHome
    $env:AGENTS_HOME = $dryRunAgentsHome
    & (Join-Path $repoRoot 'scripts/install.ps1') -DryRun -Plugins | Out-Null
    Assert-Condition (-not (Test-Path -LiteralPath $dryRunCodexHome)) 'Dry-run created CODEX_HOME'
    Assert-Condition (-not (Test-Path -LiteralPath $dryRunGeminiHome)) 'Dry-run created GEMINI_HOME'
    Assert-Condition (-not (Test-Path -LiteralPath $dryRunAgentsHome)) 'Dry-run created AGENTS_HOME'
    Assert-Condition (-not (Test-Path -LiteralPath $dryRunPluginLog)) 'Dry-run invoked Codex plugin installation'
    Assert-Condition (-not (Test-Path -LiteralPath $dryRunGitLog)) 'Dry-run invoked git for Antigravity plugin installation'
    Remove-Item Env:AGY_GIT_TEST_LOG -ErrorAction SilentlyContinue

    foreach ($kind in @('directory', 'dangling')) {
        $invalidHome = Join-Path $taskTestRoot "invalid $kind"
        New-Item -ItemType Directory -Path $invalidHome | Out-Null
        $instructionsPath = Join-Path $invalidHome 'AGENTS.md'
        Set-Content -LiteralPath $instructionsPath -Value 'keep instructions'
        $invalidConfig = Join-Path $invalidHome 'config.toml'
        if ($kind -eq 'directory') {
            New-Item -ItemType Directory -Path $invalidConfig | Out-Null
        }
        else {
            New-Item -ItemType SymbolicLink -Path $invalidConfig -Target (Join-Path $invalidHome 'missing.toml') | Out-Null
        }
        $env:CODEX_HOME = $invalidHome
        $rejected = $false
        try {
            & (Join-Path $repoRoot 'scripts/install.ps1') -Codex | Out-Null
        }
        catch {
            $rejected = $_.Exception.Message -like '*config.toml must be a regular file or a link to one*'
        }
        Assert-Condition $rejected "Installer did not reject $kind config target"
        Assert-Condition (
            (Get-Content -LiteralPath $instructionsPath -Raw).Trim() -eq 'keep instructions' -and
            (Get-Item -LiteralPath $instructionsPath).LinkType -ne 'SymbolicLink'
        ) 'Invalid config target changed instructions'

        $invalidGemini = Join-Path $taskTestRoot "invalid gemini $kind"
        New-Item -ItemType Directory -Path (Join-Path $invalidGemini 'antigravity-cli') -Force | Out-Null
        $geminiInstructionsPath = Join-Path $invalidGemini 'AGENTS.md'
        Set-Content -LiteralPath $geminiInstructionsPath -Value 'keep gemini instructions'
        $invalidAgySettings = Join-Path (Join-Path $invalidGemini 'antigravity-cli') 'settings.json'
        if ($kind -eq 'directory') {
            New-Item -ItemType Directory -Path $invalidAgySettings | Out-Null
        }
        else {
            New-Item -ItemType SymbolicLink -Path $invalidAgySettings -Target (Join-Path $invalidGemini 'missing.json') | Out-Null
        }
        $env:GEMINI_HOME = $invalidGemini
        $agyRejected = $false
        try {
            & (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity | Out-Null
        }
        catch {
            $agyRejected = $_.Exception.Message -like '*settings.json must be a regular file or a link to one*'
        }
        Assert-Condition $agyRejected "Installer did not reject $kind Antigravity settings target"
        Assert-Condition (
            (Get-Content -LiteralPath $geminiInstructionsPath -Raw).Trim() -eq 'keep gemini instructions' -and
            (Get-Item -LiteralPath $geminiInstructionsPath).LinkType -ne 'SymbolicLink'
        ) 'Invalid Antigravity settings target changed instructions'
    }

    foreach ($pluginKind in @('file', 'dangling')) {
        $invalidPluginGemini = Join-Path $taskTestRoot "invalid plugin $pluginKind"
        $invalidPluginsDir = Join-Path (Join-Path $invalidPluginGemini 'config') 'plugins'
        New-Item -ItemType Directory -Path $invalidPluginsDir -Force | Out-Null
        $pluginInstructionsPath = Join-Path $invalidPluginGemini 'AGENTS.md'
        Set-Content -LiteralPath $pluginInstructionsPath -Value 'keep gemini instructions'
        $invalidPluginTarget = Join-Path $invalidPluginsDir 'usage-monitor'
        if ($pluginKind -eq 'file') {
            Set-Content -LiteralPath $invalidPluginTarget -Value 'not a directory'
        }
        else {
            New-Item -ItemType SymbolicLink -Path $invalidPluginTarget -Target (Join-Path $invalidPluginGemini 'missing-plugin') | Out-Null
        }
        $env:GEMINI_HOME = $invalidPluginGemini
        $pluginRejected = $false
        try {
            & (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity | Out-Null
        }
        catch {
            $pluginRejected = $_.Exception.Message -like '*Antigravity plugin target must be a directory or a link to one*'
        }
        Assert-Condition $pluginRejected "Installer did not reject $pluginKind Antigravity plugin target"
        Assert-Condition (
            (Get-Content -LiteralPath $pluginInstructionsPath -Raw).Trim() -eq 'keep gemini instructions' -and
            (Get-Item -LiteralPath $pluginInstructionsPath).LinkType -ne 'SymbolicLink'
        ) 'Invalid Antigravity plugin target changed instructions'
    }

    $invalidPluginsRootGemini = Join-Path $taskTestRoot 'invalid plugins root'
    New-Item -ItemType Directory -Path (Join-Path $invalidPluginsRootGemini 'config') -Force | Out-Null
    $pluginsRootInstructionsPath = Join-Path $invalidPluginsRootGemini 'AGENTS.md'
    Set-Content -LiteralPath $pluginsRootInstructionsPath -Value 'keep gemini instructions'
    Set-Content -LiteralPath (Join-Path (Join-Path $invalidPluginsRootGemini 'config') 'plugins') -Value 'not a directory'
    $env:GEMINI_HOME = $invalidPluginsRootGemini
    $pluginsRootRejected = $false
    try {
        & (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity | Out-Null
    }
    catch {
        $pluginsRootRejected = $_.Exception.Message -like '*Antigravity plugins directory must be a directory or a link to one*'
    }
    Assert-Condition $pluginsRootRejected 'Installer did not reject file Antigravity plugins root'
    Assert-Condition (
        (Get-Content -LiteralPath $pluginsRootInstructionsPath -Raw).Trim() -eq 'keep gemini instructions' -and
        (Get-Item -LiteralPath $pluginsRootInstructionsPath).LinkType -ne 'SymbolicLink'
    ) 'Invalid Antigravity plugins root changed instructions'

    # Verify missing Node.js emits a usage-monitor warning without failing install.
    # Run in a clean child PowerShell process so session aliases/functions cannot shadow node.
    $nodeExts = @('', '.ps1')
    if ($env:PATHEXT) {
        $nodeExts += @($env:PATHEXT -split ';' | Where-Object { $_ })
    }
    else {
        $nodeExts += @('.com', '.exe', '.bat', '.cmd')
    }
    $nodeExts = @($nodeExts | Select-Object -Unique)
    $filteredPath = @(
        ($env:PATH -split [System.IO.Path]::PathSeparator) |
            Where-Object {
                $entry = $_.Trim().Trim('"')
                if (-not $entry) { return $false }
                foreach ($ext in $nodeExts) {
                    if (Test-Path -LiteralPath (Join-Path $entry "node$ext") -PathType Leaf) {
                        return $false
                    }
                }
                return $true
            }
    ) -join [System.IO.Path]::PathSeparator
    $missingNodeScript = Join-Path $taskTestRoot 'check-missing-node.ps1'
    $previousInstallScriptEnv = [Environment]::GetEnvironmentVariable('TITSTACK_TEST_INSTALL_SCRIPT', 'Process')
    [System.IO.File]::WriteAllText(
        $missingNodeScript,
        @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$existingNode = Get-Command node -ErrorAction SilentlyContinue
if ($null -ne $existingNode) {
    throw "Expected node to be unavailable for missing-Node test, but found: $existingNode"
}
$nodeWarnings = $null
& $env:TITSTACK_TEST_INSTALL_SCRIPT -DryRun -Antigravity -WarningVariable nodeWarnings -WarningAction SilentlyContinue | Out-Null
$nodeWarningText = ($nodeWarnings | ForEach-Object { $_.ToString() }) -join "`n"
if ($nodeWarningText -notlike '*Node.js (22.5+) was not found on PATH; usage-monitor in Antigravity CLI requires node on PATH*') {
    throw "Missing node did not emit expected usage-monitor warning. Got: $nodeWarningText"
}
'@,
        [System.Text.UTF8Encoding]::new($false)
    )
    $env:GEMINI_HOME = $testGeminiHome
    try {
        $env:PATH = $filteredPath
        $env:TITSTACK_TEST_INSTALL_SCRIPT = Join-Path $repoRoot 'scripts/install.ps1'
        $psExe = (Get-Process -Id $PID).Path
        if (-not $psExe) {
            $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
        }
        $global:LASTEXITCODE = 0
        & $psExe -NoProfile -NonInteractive -File $missingNodeScript
        Assert-Condition ($LASTEXITCODE -eq 0) 'Missing-Node isolated check failed'
    }
    finally {
        $env:PATH = $previousPath
        if ($null -eq $previousInstallScriptEnv) {
            Remove-Item Env:TITSTACK_TEST_INSTALL_SCRIPT -ErrorAction SilentlyContinue
        }
        else {
            $env:TITSTACK_TEST_INSTALL_SCRIPT = $previousInstallScriptEnv
        }
        Remove-Item -LiteralPath $missingNodeScript -Force -ErrorAction SilentlyContinue
    }

    # Verify Antigravity CLI and Desktop App detection and automatic installation.
    Remove-Item Function:\agy -ErrorAction SilentlyContinue
    Remove-Item Function:\antigravity -ErrorAction SilentlyContinue
    $missingLocalAppData = Join-Path $taskTestRoot 'missing localappdata'
    $missingHome = Join-Path $taskTestRoot 'missing home'
    $missingCodex = Join-Path $taskTestRoot 'missing codex'
    $missingGemini = Join-Path $taskTestRoot 'missing gemini'
    $missingAgents = Join-Path $taskTestRoot 'missing agents'
    New-Item -ItemType Directory -Path $missingLocalAppData -Force | Out-Null
    New-Item -ItemType Directory -Path $missingHome -Force | Out-Null
    $env:LOCALAPPDATA = $missingLocalAppData
    $env:USERPROFILE = $missingHome
    $env:CODEX_HOME = $missingCodex
    $env:GEMINI_HOME = $missingGemini
    $env:AGENTS_HOME = $missingAgents

    $canTestMissingBootstrap = (
        -not (Get-Command agy -ErrorAction SilentlyContinue) -and
        -not (Get-Command antigravity -ErrorAction SilentlyContinue) -and
        -not ($env:ProgramFiles -and (Test-Path -LiteralPath (Join-Path (Join-Path $env:ProgramFiles 'Antigravity') 'Antigravity.exe') -PathType Leaf)) -and
        -not (${env:ProgramFiles(x86)} -and (Test-Path -LiteralPath (Join-Path (Join-Path ${env:ProgramFiles(x86)} 'Antigravity') 'Antigravity.exe') -PathType Leaf))
    )

    if ($canTestMissingBootstrap) {
        $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
        $testPlatformDir = if ($arch -eq 'ARM64') { 'windows-arm' } else { 'windows-x64' }
        $testAssetName = if ($arch -eq 'ARM64') { 'Antigravity-arm64.exe' } else { 'Antigravity-x64.exe' }

        function global:Invoke-WebRequest {
            param(
                [string] $Uri,
                [string] $OutFile,
                [switch] $UseBasicParsing
            )

            if ($env:AGY_WEB_TEST_LOG) {
                Add-Content -LiteralPath $env:AGY_WEB_TEST_LOG -Value $Uri
            }
            if ($Uri -eq 'https://antigravity.google/cli/install.ps1') {
                $cliScript = @'
$binDir = Join-Path (Join-Path $env:LOCALAPPDATA 'agy') 'bin'
New-Item -ItemType Directory -Path $binDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $binDir 'agy.exe') -Value 'fake agy'
'@
                Set-Content -LiteralPath $OutFile -Value $cliScript
                return
            }
            if ($Uri -eq 'https://antigravity.google/docs/getting-started.md') {
                return [pscustomobject]@{
                    Content = "[Download](https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-12345/$testPlatformDir/$testAssetName)"
                }
            }
            if ($Uri -like 'https://storage.googleapis.com/antigravity-public/antigravity-hub/*') {
                Set-Content -LiteralPath $OutFile -Value 'fake installer'
                return
            }
            throw "Unexpected Invoke-WebRequest Uri: $Uri"
        }

        function global:Start-Process {
            param(
                [string] $FilePath,
                [switch] $Wait,
                [switch] $PassThru
            )

            if ($env:AGY_PROC_TEST_LOG) {
                Add-Content -LiteralPath $env:AGY_PROC_TEST_LOG -Value $FilePath
            }
            $appDir = Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'Antigravity'
            New-Item -ItemType Directory -Path $appDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $appDir 'Antigravity.exe') -Value 'fake app'
            if ($PassThru) {
                return [pscustomobject]@{ ExitCode = 0 }
            }
        }

        $dryWebLog = Join-Path $taskTestRoot 'dry-web.log'
        $dryProcLog = Join-Path $taskTestRoot 'dry-proc.log'
        $env:AGY_WEB_TEST_LOG = $dryWebLog
        $env:AGY_PROC_TEST_LOG = $dryProcLog
        $dryOut = (& (Join-Path $repoRoot 'scripts/install.ps1') -DryRun -Antigravity) -join "`n"
        Assert-Condition ($dryOut -like '*would install: Antigravity CLI*') 'Dry-run did not report missing Antigravity CLI'
        Assert-Condition ($dryOut -like '*would install: Antigravity App*') 'Dry-run did not report missing Antigravity App'
        Assert-Condition (-not (Test-Path -LiteralPath $dryWebLog)) 'Dry-run invoked Invoke-WebRequest'
        Assert-Condition (-not (Test-Path -LiteralPath $dryProcLog)) 'Dry-run invoked Start-Process'

        $codexWebLog = Join-Path $taskTestRoot 'codex-web.log'
        $env:AGY_WEB_TEST_LOG = $codexWebLog
        & (Join-Path $repoRoot 'scripts/install.ps1') -Codex | Out-Null
        Assert-Condition (-not (Test-Path -LiteralPath $codexWebLog)) '-Codex invoked Antigravity download'

        $installWebLog = Join-Path $taskTestRoot 'install-web.log'
        $installProcLog = Join-Path $taskTestRoot 'install-proc.log'
        $env:AGY_WEB_TEST_LOG = $installWebLog
        $env:AGY_PROC_TEST_LOG = $installProcLog
        & (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity | Out-Null
        Assert-Condition (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $missingLocalAppData 'agy') 'bin') 'agy.exe') -PathType Leaf) 'Installer did not install missing Antigravity CLI'
        Assert-Condition (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $missingLocalAppData 'Programs') 'Antigravity') 'Antigravity.exe') -PathType Leaf) 'Installer did not install missing Antigravity App'
        Assert-Condition (Test-Path -LiteralPath $installProcLog -PathType Leaf) 'Installer did not execute Antigravity App installer'

        $repeatWebLog = Join-Path $taskTestRoot 'repeat-web.log'
        $env:AGY_WEB_TEST_LOG = $repeatWebLog
        $repeatOut = (& (Join-Path $repoRoot 'scripts/install.ps1') -Antigravity) -join "`n"
        Assert-Condition (-not (Test-Path -LiteralPath $repeatWebLog)) 'Repeat install downloaded Antigravity again'
        Assert-Condition ($repeatOut -like '*already installed: Antigravity CLI*') 'Repeat install did not detect installed Antigravity CLI'
        Assert-Condition ($repeatOut -like '*already installed: Antigravity App*') 'Repeat install did not detect installed Antigravity App'
    }

    Write-Output 'installer integration test passed'
}
finally {
    if ($null -eq $previousCodexHome) {
        Remove-Item Env:CODEX_HOME -ErrorAction SilentlyContinue
    }
    else {
        $env:CODEX_HOME = $previousCodexHome
    }

    if ($null -eq $previousGeminiHome) {
        Remove-Item Env:GEMINI_HOME -ErrorAction SilentlyContinue
    }
    else {
        $env:GEMINI_HOME = $previousGeminiHome
    }

    if ($null -eq $previousAgentsHome) {
        Remove-Item Env:AGENTS_HOME -ErrorAction SilentlyContinue
    }
    else {
        $env:AGENTS_HOME = $previousAgentsHome
    }

    if ($null -eq $previousPluginTestLog) {
        Remove-Item Env:CODEX_PLUGIN_TEST_LOG -ErrorAction SilentlyContinue
    }
    else {
        $env:CODEX_PLUGIN_TEST_LOG = $previousPluginTestLog
    }

    if ($null -eq $previousGitTestLog) {
        Remove-Item Env:AGY_GIT_TEST_LOG -ErrorAction SilentlyContinue
    }
    else {
        $env:AGY_GIT_TEST_LOG = $previousGitTestLog
    }

    if ($null -eq $previousUserProfile) {
        Remove-Item Env:USERPROFILE -ErrorAction SilentlyContinue
    }
    else {
        $env:USERPROFILE = $previousUserProfile
    }

    if ($null -eq $previousLocalAppData) {
        Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue
    }
    else {
        $env:LOCALAPPDATA = $previousLocalAppData
    }

    if ($null -eq $previousWebTestLog) {
        Remove-Item Env:AGY_WEB_TEST_LOG -ErrorAction SilentlyContinue
    }
    else {
        $env:AGY_WEB_TEST_LOG = $previousWebTestLog
    }

    if ($null -eq $previousProcTestLog) {
        Remove-Item Env:AGY_PROC_TEST_LOG -ErrorAction SilentlyContinue
    }
    else {
        $env:AGY_PROC_TEST_LOG = $previousProcTestLog
    }

    if ($null -eq $previousPath) {
        Remove-Item Env:PATH -ErrorAction SilentlyContinue
    }
    else {
        $env:PATH = $previousPath
    }

    Remove-Item Function:\codex -ErrorAction SilentlyContinue
    Remove-Item Function:\git -ErrorAction SilentlyContinue
    Remove-Item Function:\agy -ErrorAction SilentlyContinue
    Remove-Item Function:\antigravity -ErrorAction SilentlyContinue
    Remove-Item Function:\node -ErrorAction SilentlyContinue
    Remove-Item Function:\Invoke-WebRequest -ErrorAction SilentlyContinue
    Remove-Item Function:\Start-Process -ErrorAction SilentlyContinue

    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    $normalizedTestRoot = [System.IO.Path]::GetFullPath($taskTestRoot)
    if (
        $normalizedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path -Leaf $normalizedTestRoot).StartsWith('titstack-install-test-')
    ) {
        Remove-Item -LiteralPath $normalizedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
