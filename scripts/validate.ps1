[CmdletBinding()]
param(
    [switch] $RequireSymlinks
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:Errors = 0

function Add-ValidationError {
    param(
        [Parameter(Mandatory)]
        [string] $Message
    )

    [Console]::Error.WriteLine("error: $Message")
    $script:Errors++
}

function Invoke-Python {
    param(
        [Parameter(Mandatory)]
        [string[]] $PythonCommand,

        [Parameter(Mandatory)]
        [string[]] $Arguments,

        [string] $StdIn
    )

    $exe = $PythonCommand[0]
    $prefix = if ($PythonCommand.Count -gt 1) { $PythonCommand[1..($PythonCommand.Count - 1)] } else { @() }
    $allArgs = @($prefix) + $Arguments

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($PSBoundParameters.ContainsKey('StdIn')) {
            $output = $StdIn | & $exe @allArgs 2>&1
        }
        else {
            $output = & $exe @allArgs 2>&1
        }
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = ($output | Out-String).TrimEnd()
    }
}

function Find-PythonCommand {
    $candidates = @(
        ,@('py', '-3')
        ,@('python3')
        ,@('python')
    )

    $pythonSeen = $false
    foreach ($candidate in $candidates) {
        if (-not (Get-Command $candidate[0] -ErrorAction SilentlyContinue)) {
            continue
        }

        $probe = Invoke-Python -PythonCommand $candidate -Arguments @('-c', 'import sys')
        if ($probe.ExitCode -ne 0) {
            continue
        }

        $pythonSeen = $true
        $tomlCheck = Invoke-Python -PythonCommand $candidate -Arguments @(
            '-c',
            "import sys; __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli')"
        )
        if ($tomlCheck.ExitCode -eq 0) {
            return [pscustomobject]@{
                Command = $candidate
                Seen    = $true
            }
        }
    }

    return [pscustomobject]@{
        Command = $null
        Seen    = $pythonSeen
    }
}

function Test-WindowsSymlinkSupport {
    $probeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("titstack-symlink-probe-" + [guid]::NewGuid())
    try {
        [void](New-Item -ItemType Directory -Path $probeRoot)
        $target = Join-Path $probeRoot 'target.txt'
        $link = Join-Path $probeRoot 'link.txt'
        [System.IO.File]::WriteAllText($target, 'probe')
        [void](New-Item -ItemType SymbolicLink -Path $link -Target $target -ErrorAction Stop)
        return $true
    }
    catch {
        return $false
    }
    finally {
        Remove-Item -LiteralPath $probeRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$pythonInfo = Find-PythonCommand
$pythonCmd = $pythonInfo.Command
if ($null -eq $pythonCmd -and $pythonInfo.Seen) {
    Add-ValidationError 'Python requires tomllib or the tomli compatibility package'
}

$requiredFiles = @(
    'AGENTS.md'
    'CLAUDE.md'
    'README.md'
    'ROADMAP.md'
    'SPEC.md'
    'TASKS.md'
    'antigravity-home/config.json'
    'antigravity-home/plugins.txt'
    'antigravity-home/settings.json'
    'codex-plugins.txt'
    'codex-home/AGENTS.md'
    'codex-home/config.toml'
    'codex-home/ollama.config.toml'
    'codex-home/llamacpp.config.toml'
    'codex-home/photocraft.config.toml'
    'codex-home/rules/default.rules'
    'docs/CODEX_LAYOUT.md'
    'docs/PHOTOCRAFT.md'
    'docs/SKILLS.md'
    'docs/WORKFLOW.md'
    '.github/dependabot.yml'
    '.github/pull_request_template.md'
    '.github/workflows/validate.yml'
    'scripts/install.ps1'
    'scripts/install.sh'
    'scripts/test-install.ps1'
    'scripts/test-install.sh'
    'scripts/test-photocraft-mcp.py'
    'scripts/test-pr-wait.py'
    'scripts/validate.ps1'
    'scripts/validate.sh'
    '.agents/skills/pr-readiness/scripts/pr-wait.py'
)

foreach ($relative in $requiredFiles) {
    $fullPath = Join-Path $repoRoot $relative
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        Add-ValidationError "missing $relative"
    }
}

$pluginsPath = Join-Path $repoRoot 'codex-plugins.txt'
if (Test-Path -LiteralPath $pluginsPath -PathType Leaf) {
    $pluginLines = @(Get-Content -LiteralPath $pluginsPath)
    $selectorPattern = '^[a-z0-9][a-z0-9-]*@[a-z0-9][a-z0-9-]*$'
    $invalidLines = @($pluginLines | Where-Object { $_ -cnotmatch $selectorPattern })
    if ($invalidLines.Count -gt 0) {
        Add-ValidationError 'codex-plugins.txt contains an invalid plugin selector'
    }

    $validLines = @($pluginLines | Where-Object { $_ -cmatch $selectorPattern })
    if ($validLines.Count -eq 0) {
        Add-ValidationError 'codex-plugins.txt contains no plugins'
    }

    $duplicates = @($pluginLines | Group-Object -CaseSensitive | Where-Object { $_.Count -gt 1 })
    if ($duplicates.Count -gt 0) {
        Add-ValidationError 'codex-plugins.txt contains duplicate plugins'
    }
}

$agyPluginsPath = Join-Path $repoRoot 'antigravity-home/plugins.txt'
if (Test-Path -LiteralPath $agyPluginsPath -PathType Leaf) {
    $agyPluginLines = @(Get-Content -LiteralPath $agyPluginsPath)
    $agyEntryPattern = '^([a-z0-9][a-z0-9-]*) (https://\S+)$'
    $invalidAgyLines = @($agyPluginLines | Where-Object { $_ -cnotmatch $agyEntryPattern })
    if ($invalidAgyLines.Count -gt 0) {
        Add-ValidationError 'antigravity-home/plugins.txt contains an invalid plugin entry'
    }

    $validAgyLines = @($agyPluginLines | Where-Object { $_ -cmatch $agyEntryPattern })
    if ($validAgyLines.Count -eq 0) {
        Add-ValidationError 'antigravity-home/plugins.txt contains no plugins'
    }

    $agyPluginNames = @($validAgyLines | ForEach-Object { ($_ -split ' ', 2)[0] })
    $duplicateAgyNames = @($agyPluginNames | Group-Object -CaseSensitive | Where-Object { $_.Count -gt 1 })
    if ($duplicateAgyNames.Count -gt 0) {
        Add-ValidationError 'antigravity-home/plugins.txt contains duplicate plugin names'
    }
}

$codexAvailable = $false
if (Get-Command codex -ErrorAction SilentlyContinue) {
    & codex --version *> $null
    if ($LASTEXITCODE -eq 0) {
        $codexAvailable = $true
    }
}

if ($null -ne $pythonCmd) {
    $codexHomeDir = Join-Path $repoRoot 'codex-home'
    $mainConfigPath = Join-Path $codexHomeDir 'config.toml'

    foreach ($configFile in @(Get-ChildItem -LiteralPath $codexHomeDir -Filter '*.toml' -File)) {
        $relativeConfig = $configFile.FullName.Substring($repoRoot.Length + 1).Replace('\', '/')
        $res = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
            '-c',
            "import pathlib, sys; tomllib = __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli'); tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8'))",
            $configFile.FullName
        )
        if ($res.ExitCode -ne 0) {
            Add-ValidationError "invalid TOML in $relativeConfig"
        }
    }

    $memRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-c',
        "import pathlib, sys; tomllib = __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli'); config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')); raise SystemExit(config.get('features', {}).get('memories') is not False)",
        $mainConfigPath
    )
    if ($memRes.ExitCode -ne 0) {
        Add-ValidationError 'codex-home/config.toml must disable features.memories by default'
    }

    $fastRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-c',
        "import pathlib, sys; tomllib = __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli'); config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')); raise SystemExit(config.get('features', {}).get('fast_mode') is not False)",
        $mainConfigPath
    )
    if ($fastRes.ExitCode -ne 0) {
        Add-ValidationError 'codex-home/config.toml must disable features.fast_mode by default'
    }

    if ($codexAvailable) {
        $codexFeaturesRaw = & codex features list 2>$null
        if ($LASTEXITCODE -eq 0) {
            $removedFeatures = @(
                $codexFeaturesRaw | ForEach-Object {
                    $parts = ($_ -split '\s+')
                    if ($parts.Count -ge 2 -and $parts[1] -ceq 'removed') { $parts[0] }
                }
            )
            $cfgFeaturesRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
                '-c',
                "import pathlib, sys; tomllib = __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli'); config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')); print('\n'.join(config.get('features', {})))",
                $mainConfigPath
            )
            foreach ($feature in ($cfgFeaturesRes.Output -split "`r?`n")) {
                if ([string]::IsNullOrWhiteSpace($feature)) { continue }
                if ($removedFeatures -ccontains $feature) {
                    Add-ValidationError "codex-home/config.toml configures removed feature: $feature"
                }
            }
        }
    }

    $portableScript = @'
import pathlib
import sys
try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib

config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
forbidden = []

if "notify" in config:
    forbidden.append("notify")

for section in ("marketplaces", "notice", "plugins", "projects"):
    if section in config:
        forbidden.append(section)

if "model_availability_nux" in config.get("tui", {}):
    forbidden.append("tui.model_availability_nux")

if "state" in config.get("hooks", {}):
    forbidden.append("hooks.state")

if "node_repl" in config.get("mcp_servers", {}):
    forbidden.append("mcp_servers.node_repl")

if "set" in config.get("shell_environment_policy", {}):
    forbidden.append("shell_environment_policy.set")

if forbidden:
    print("runtime state in portable config: " + ", ".join(forbidden), file=sys.stderr)
    raise SystemExit(1)
'@
    $portableRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @('-', $mainConfigPath) -StdIn $portableScript
    if ($portableRes.ExitCode -ne 0) {
        if ($portableRes.Output) { [Console]::Error.WriteLine($portableRes.Output) }
        Add-ValidationError 'codex-home/config.toml contains machine-local runtime or plugin state'
    }

    foreach ($profileFile in @(Get-ChildItem -LiteralPath $codexHomeDir -Filter '*.config.toml' -File)) {
        $relativeProfile = $profileFile.FullName.Substring($repoRoot.Length + 1).Replace('\', '/')
        $profRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
            '-c',
            "import pathlib, sys; tomllib = __import__('tomllib' if sys.version_info >= (3, 11) else 'tomli'); config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')); raise SystemExit('projects' in config)",
            $profileFile.FullName
        )
        if ($profRes.ExitCode -ne 0) {
            Add-ValidationError "$relativeProfile must not contain machine-specific project trust"
        }
    }

    $antigravityScript = @'
import json
import pathlib
import re
import sys

settings = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
app_config = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))

errors = []

if settings.get("model") != "Gemini 4 Neon (Medium)":
    errors.append("antigravity-home/settings.json model must be 'Gemini 4 Neon (Medium)'")
if settings.get("toolPermission") != "always-proceed":
    errors.append("antigravity-home/settings.json toolPermission must be 'always-proceed'")
if settings.get("allowNonWorkspaceAccess") is not True:
    errors.append("antigravity-home/settings.json allowNonWorkspaceAccess must be true")
if settings.get("enableTerminalSandbox") is not False:
    errors.append("antigravity-home/settings.json enableTerminalSandbox must be false")

for forbidden_key in ("trustedWorkspaces", "gcp", "effort", "$schema"):
    if forbidden_key in settings:
        errors.append(f"antigravity-home/settings.json must not contain {forbidden_key}")

rule_re = re.compile(r"^(command|read_file|write_file|read_url|execute_url|mcp|unsandboxed)\(.*\)$")
perms = settings.get("permissions", {})
if not isinstance(perms, dict):
    errors.append("antigravity-home/settings.json permissions must be an object")
else:
    for bucket in ("allow", "ask", "deny"):
        for rule in perms.get(bucket, []):
            if not isinstance(rule, str) or not rule_re.match(rule):
                errors.append(f"invalid permission rule in {bucket}: {rule!r}")

user_settings = app_config.get("userSettings")
if not isinstance(user_settings, dict):
    errors.append("antigravity-home/config.json must define userSettings")
else:
    if user_settings.get("permissionPreset") != "AGENT_PERMISSION_PRESET_TURBO":
        errors.append("antigravity-home/config.json permissionPreset must be AGENT_PERMISSION_PRESET_TURBO")
    if user_settings.get("nonWorkspaceFileAccessPolicy") != "AGENT_SETTING_POLICY_ALLOW":
        errors.append("antigravity-home/config.json nonWorkspaceFileAccessPolicy must be AGENT_SETTING_POLICY_ALLOW")
    if user_settings.get("enableTerminalSandbox") is not False:
        errors.append("antigravity-home/config.json enableTerminalSandbox must be false")
    grants = user_settings.get("globalPermissionGrants")
    if not isinstance(grants, dict):
        errors.append("antigravity-home/config.json userSettings.globalPermissionGrants must be an object")
    else:
        for bucket in ("allow", "ask", "deny"):
            for rule in grants.get(bucket, []):
                if not isinstance(rule, str) or not rule_re.match(rule):
                    errors.append(f"invalid globalPermissionGrants rule in {bucket}: {rule!r}")
        if isinstance(perms, dict):
            for bucket in ("allow", "deny"):
                if grants.get(bucket) != perms.get(bucket):
                    errors.append(
                        f"antigravity-home/config.json userSettings.globalPermissionGrants.{bucket} "
                        f"must match antigravity-home/settings.json permissions.{bucket}"
                    )
    for forbidden_key in ("remoteControlHostname", "permissionGrantsV2Migrated", "sandboxEnabledAtV2Migration"):
        if forbidden_key in user_settings:
            errors.append(f"antigravity-home/config.json userSettings must not contain {forbidden_key}")

for forbidden_section in ("plugins", "sidecars"):
    if forbidden_section in app_config:
        errors.append(f"antigravity-home/config.json must not contain runtime state: {forbidden_section}")

if errors:
    for err in errors:
        print(err, file=sys.stderr)
    raise SystemExit(1)
'@
    $agyRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-',
        (Join-Path $repoRoot 'antigravity-home/settings.json'),
        (Join-Path $repoRoot 'antigravity-home/config.json')
    ) -StdIn $antigravityScript
    if ($agyRes.ExitCode -ne 0) {
        if ($agyRes.Output) { [Console]::Error.WriteLine($agyRes.Output) }
        Add-ValidationError 'antigravity-home configuration validation failed'
    }

    $duplicateRulesScript = @'
import pathlib
import re
import sys


def bullet_rules(path):
    rules = []
    current = None

    for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        if line.startswith("- "):
            if current is not None:
                rules.append(re.sub(r"\s+", " ", current).strip())
            current = line
        elif current is not None and line.startswith("  "):
            current += " " + line.strip()
        elif current is not None:
            rules.append(re.sub(r"\s+", " ", current).strip())
            current = None

    if current is not None:
        rules.append(re.sub(r"\s+", " ", current).strip())

    return set(rules)


duplicates = sorted(bullet_rules(sys.argv[1]) & bullet_rules(sys.argv[2]))
if duplicates:
    print("duplicate AGENTS.md rules:", file=sys.stderr)
    for duplicate in duplicates:
        print(f"  {duplicate}", file=sys.stderr)
    raise SystemExit(1)
'@
    $dupRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-',
        (Join-Path $repoRoot 'AGENTS.md'),
        (Join-Path $repoRoot 'codex-home/AGENTS.md')
    ) -StdIn $duplicateRulesScript
    if ($dupRes.ExitCode -ne 0) {
        if ($dupRes.Output) { [Console]::Error.WriteLine($dupRes.Output) }
        Add-ValidationError 'root and global AGENTS.md files contain duplicate rules'
    }
    $pySyntaxRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-B',
        '-c',
        "import ast, pathlib, sys; [ast.parse(pathlib.Path(p).read_text(encoding='utf-8'), filename=p) for p in sys.argv[1:]]",
        (Join-Path $repoRoot '.agents/skills/pr-readiness/scripts/pr-wait.py'),
        (Join-Path $repoRoot 'scripts/test-pr-wait.py')
    )
    if ($pySyntaxRes.ExitCode -ne 0) {
        if ($pySyntaxRes.Output) { [Console]::Error.WriteLine($pySyntaxRes.Output) }
        Add-ValidationError 'Python syntax validation failed for pr-wait'
    }

    $prWaitTestRes = Invoke-Python -PythonCommand $pythonCmd -Arguments @(
        '-B',
        (Join-Path $repoRoot 'scripts/test-pr-wait.py')
    )
    if ($prWaitTestRes.ExitCode -ne 0) {
        if ($prWaitTestRes.Output) { [Console]::Error.WriteLine($prWaitTestRes.Output) }
        Add-ValidationError 'pr-wait unit tests failed'
    }
}

if (Test-Path -LiteralPath (Join-Path $repoRoot '.codex/skills') -PathType Container) {
    Add-ValidationError 'legacy .codex/skills directory still exists'
}

$skillsRoot = Join-Path $repoRoot '.agents/skills'
$skillDirs = @(Get-ChildItem -LiteralPath $skillsRoot -Directory | Sort-Object Name)
$actualSkills = New-Object System.Collections.Generic.List[string]

foreach ($skillDir in $skillDirs) {
    $skillFile = Join-Path $skillDir.FullName 'SKILL.md'
    $relativeSkill = ".agents/skills/$($skillDir.Name)/SKILL.md"
    if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
        Add-ValidationError "missing $relativeSkill"
        continue
    }

    $lines = @(Get-Content -LiteralPath $skillFile)
    if ($lines.Count -eq 0 -or $lines[0] -cne '---') {
        Add-ValidationError "$relativeSkill has no YAML front matter"
    }

    $nameLine = @($lines | Where-Object { $_ -cmatch '^name: .+' } | Select-Object -First 1)
    if ($nameLine.Count -eq 0) {
        Add-ValidationError "$relativeSkill has no name"
    }
    else {
        $skillName = $nameLine[0].Substring(6)
        if ($skillName -cne $skillDir.Name) {
            Add-ValidationError "$relativeSkill name does not match its directory"
        }
    }

    if (-not ($lines | Where-Object { $_ -cmatch '^description: .+' })) {
        Add-ValidationError "$relativeSkill has no description"
    }

    if ($lines | Where-Object { $_.Contains('[TODO:') }) {
        Add-ValidationError "$relativeSkill contains TODO placeholders"
    }

    $actualSkills.Add($skillDir.Name)
}

if ($skillDirs.Count -eq 0) {
    Add-ValidationError 'no skills found under .agents/skills'
}

$skillsDocPath = Join-Path $repoRoot 'docs/SKILLS.md'
if (Test-Path -LiteralPath $skillsDocPath -PathType Leaf) {
    $inSection = $false
    $documentedSkills = New-Object System.Collections.Generic.List[string]
    foreach ($line in @(Get-Content -LiteralPath $skillsDocPath)) {
        if ($line -ceq '## Repository skills') {
            $inSection = $true
            continue
        }
        if ($inSection -and $line -cmatch '^## ') {
            break
        }
        if ($inSection -and $line -cmatch '^- `([^`]+)`$') {
            $documentedSkills.Add($Matches[1])
        }
    }

    $sortedDoc = ($documentedSkills | Sort-Object -CaseSensitive) -join "`n"
    $sortedActual = ($actualSkills | Sort-Object -CaseSensitive) -join "`n"
    if ($sortedDoc -cne $sortedActual) {
        Add-ValidationError 'docs/SKILLS.md does not match .agents/skills'
    }
}

foreach ($forbidden in @('auth.json', 'history.jsonl', 'installation_id', 'state_5.sqlite', 'goals_1.sqlite', 'memories_1.sqlite')) {
    if (Test-Path -LiteralPath (Join-Path $repoRoot $forbidden)) {
        Add-ValidationError "runtime file must not be tracked: $forbidden"
    }
}

$rulesPath = Join-Path $repoRoot 'codex-home/rules/default.rules'
if (Test-Path -LiteralPath $rulesPath -PathType Leaf) {
    $rulesContent = [System.IO.File]::ReadAllText($rulesPath)
    if ($rulesContent.Contains('C:\\Program Files\\PowerShell\\')) {
        Add-ValidationError 'codex-home/rules/default.rules contains a machine-specific PowerShell approval'
    }
}

if (Get-Command git -ErrorAction SilentlyContinue) {
    & git -C $repoRoot rev-parse --is-inside-work-tree *> $null
    if ($LASTEXITCODE -eq 0) {
        $trackedOutput = @(& git -C $repoRoot ls-files -z)
        if ($LASTEXITCODE -eq 0) {
            $trackedFiles = @(($trackedOutput -join "`n") -split "`0" | Where-Object { $_ })
            $badTracked = @(
                $trackedFiles | Where-Object {
                    $_ -imatch '(^|/)(auth\.json|history\.jsonl|installation_id|.*\.sqlite(-shm|-wal)?)$'
                }
            )
            if ($badTracked.Count -gt 0) {
                Add-ValidationError 'tracked Codex runtime or credential files detected'
            }
        }
    }
}

if ($codexAvailable) {
    $readOnlyResult = (& codex execpolicy check --rules $rulesPath rg --files | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { Add-ValidationError 'invalid codex-home/rules/default.rules' }

    $forbiddenResult = (& codex execpolicy check --rules $rulesPath gh repo delete owner/repo --yes | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { Add-ValidationError 'invalid codex-home/rules/default.rules' }

    $wrapperResult = (& codex execpolicy check --rules $rulesPath bash -lc 'git push --force' | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { Add-ValidationError 'invalid codex-home/rules/default.rules' }

    try {
        if (($readOnlyResult | ConvertFrom-Json).decision -cne 'allow') {
            Add-ValidationError 'default rules must allow read-only inspection commands'
        }
        if (($forbiddenResult | ConvertFrom-Json).decision -cne 'forbidden') {
            Add-ValidationError 'default rules must forbid repository deletion'
        }
        if (($wrapperResult | ConvertFrom-Json).decision -ceq 'allow') {
            Add-ValidationError 'default rules must not blanket-allow shell wrappers'
        }
    }
    catch {
        Add-ValidationError 'failed to parse codex execpolicy check output'
    }
}

foreach ($relativePs in @('scripts/install.ps1', 'scripts/test-install.ps1', 'scripts/validate.ps1')) {
    $psFile = Join-Path $repoRoot $relativePs
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($psFile, [ref]$null, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0) {
        foreach ($parseError in $parseErrors) {
            [Console]::Error.WriteLine($parseError.ToString())
        }
        Add-ValidationError "PowerShell syntax validation failed for $relativePs"
    }
}

if (Test-WindowsSymlinkSupport) {
    try {
        $psExe = (Get-Process -Id $PID).Path
        if (-not $psExe) {
            $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
        }
        & $psExe -NoProfile -NonInteractive -File (Join-Path $repoRoot 'scripts/test-install.ps1')
        if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
            Add-ValidationError 'Windows installer integration test failed'
        }
    }
    catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        Add-ValidationError 'Windows installer integration test failed'
    }
}
elseif ($RequireSymlinks) {
    Add-ValidationError 'Windows installer integration test requires symlink permissions (-RequireSymlinks)'
}
else {
    [Console]::Error.WriteLine('warning: skipping Windows installer integration test because symlink creation requires Developer Mode or administrator privileges')
}

if ($script:Errors -gt 0) {
    [Console]::Error.WriteLine("validation failed with $($script:Errors) error(s)")
    exit 1
}

Write-Output "validation passed: $($skillDirs.Count) skills checked"
