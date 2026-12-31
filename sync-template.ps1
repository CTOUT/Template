<#
.SYNOPSIS
    Template-as-Code synchronization script for GitHub repositories.
.DESCRIPTION
    Audits and synchronizes repository documentation, linter configs, Trunk baseline,
    GitHub Actions workflows, issue/discussion templates, AI agent instructions,
    package.json CI script parity, tailored Dependabot configs, and cspell settings
    across active CTOUT repositories in the parent workspace directory.
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$ApplyRemoteSettings,
    [string[]]$TargetRepos
)

$ErrorActionPreference = 'Stop'
$env:GITHUB_TOKEN = $null
Remove-Item env:GITHUB_TOKEN -ErrorAction SilentlyContinue

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Utf8Lf {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -Path $parent -ItemType Directory -Force | Out-Null
    }
    $normalized = $Content.Replace("`r`n", "`n")
    [System.IO.File]::WriteAllText($Path, $normalized, $utf8NoBom)
}

function Test-FileContentDiff {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath
    )
    if (-not (Test-Path $DestPath)) { return $true }
    $srcText = [System.IO.File]::ReadAllText($SourcePath).Replace("`r`n", "`n")
    $dstText = [System.IO.File]::ReadAllText($DestPath).Replace("`r`n", "`n")
    return ($srcText -cne $dstText)
}

function Get-RelativeDependabotDirectory {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string[]]$Patterns,
        [string[]]$ExcludeDirNames = @('node_modules', '.git', '.trunk', '.terraform', '.venv', 'venv', 'bin', 'obj', 'dist', 'build')
    )
    $foundDirs = New-Object System.Collections.Generic.HashSet[string]
    $excludeRegex = '[/\\](' + (($ExcludeDirNames | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')([/\\]|$)'

    foreach ($pattern in $Patterns) {
        $matchedFiles = Get-ChildItem -Path $RepoPath -Filter $pattern -File -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch $excludeRegex }
        foreach ($item in $matchedFiles) {
            $relDir = $item.Directory.FullName.Substring($RepoPath.Length).Replace('\', '/')
            if ([string]::IsNullOrEmpty($relDir)) {
                $relDir = '/'
            } elseif (-not $relDir.StartsWith('/')) {
                $relDir = '/' + $relDir
            }
            [void]$foundDirs.Add($relDir)
        }
    }

    return @($foundDirs | Sort-Object)
}

$templateDir = $PSScriptRoot
$workspaceRoot = Split-Path -Parent $templateDir
$archivedRepos = @(
    'vscode-copilot-sync',
    'agentsmith',
    'KeplerthMoonElfMod', # cspell:ignore Keplerth
    'WT2CraftingHelper',
    'WT2DatabaseExporter',
    'WT2Wiki'
)

if (-not $TargetRepos -or $TargetRepos.Count -eq 0) {
    $TargetRepos = Get-ChildItem -Path $workspaceRoot -Directory |
        Where-Object {
            $_.Name -ne 'Template' -and
            $_.Name -notin $archivedRepos -and
            $_.Name -ne '.agents' -and
            $_.Name -ne '.vscode' -and
            $_.Name -ne 'scratch' -and
            $_.Name -ne 'docs' -and
            (Test-Path (Join-Path $_.FullName '.git')) -and
            ('origin' -in @(git -C $_.FullName remote)) -and
            ((git -C $_.FullName remote get-url origin) -match 'CTOUT/')
        } |
        Select-Object -ExpandProperty Name
}

Write-Host "=== Template-as-Code Synchronization ===" -ForegroundColor Cyan
Write-Host "Template Source: $templateDir"
Write-Host "Target Repositories ($($TargetRepos.Count)): $($TargetRepos -join ', ')"
if ($DryRun) { Write-Host "[DRY RUN MODE ENABLED]" -ForegroundColor Yellow }
Write-Host ""

# Files to sync unconditionally when content differs (linters, editor configs, Trunk ignore)
$syncConfigs = @(
    ".editorconfig",
    ".gitattributes",
    ".prettierrc",
    ".markdownlint.json",
    ".markdownlintignore",
    ".yamllint.yml",
    ".trunk/.gitignore"
)

# Baseline docs, governance, and stack-customisable configs to copy only if missing
$baselineDocs = @(
    ".gitignore",
    ".prettierignore",
    ".trunk/trunk.yaml",
    ".github/CODEOWNERS",
    "AGENTS.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "CITATION.cff",
    "LICENSE",
    "llms.txt"
)

# Standard workflows and templates to sync unconditionally when content differs
$workflows = @(
    ".github/PULL_REQUEST_TEMPLATE.md",
    ".github/DISCUSSION_TEMPLATE/welcome-and-qa.yml",
    ".github/DISCUSSION_TEMPLATE/ideas-and-feature-requests.yml",
    ".github/workflows/ci-lint.yml",
    ".github/workflows/cleanup.yml",
    ".github/workflows/gitleaks.yml",
    ".github/workflows/ps-analyzer.yml",
    ".github/workflows/shellcheck.yml",
    ".github/workflows/trunk-check.yml"
)

# Legacy workflows superseded by ci-lint.yml
$legacyWorkflows = @(
    ".github/workflows/format.yml",
    ".github/workflows/spellcheck.yml"
)

$templatePrettierIgnore = Get-Content (Join-Path $templateDir ".prettierignore") | Where-Object { $_.Trim() -ne '' }

foreach ($repoName in $TargetRepos) {
    $repoPath = Join-Path $workspaceRoot $repoName
    if (-not (Test-Path $repoPath)) {
        Write-Warning "Repository path not found: $repoPath"
        continue
    }

    Write-Host "Processing [${repoName}]..." -ForegroundColor Green

    # 1. Sync linters and config files (diff-aware, LF normalized)
    foreach ($file in $syncConfigs) {
        $src = Join-Path $templateDir $file
        $dest = Join-Path $repoPath $file
        if ((Test-Path $src) -and (Test-FileContentDiff -SourcePath $src -DestPath $dest)) {
            $action = if (Test-Path $dest) { 'UPDATE' } else { 'CREATE' }
            if (-not $DryRun) {
                Write-Utf8Lf -Path $dest -Content ([System.IO.File]::ReadAllText($src))
            }
            Write-Host "  [$action] $file" -ForegroundColor Cyan
        }
    }

    # 2. Sync baseline docs & configs if missing (with placeholder substitution)
    foreach ($file in $baselineDocs) {
        $src = Join-Path $templateDir $file
        $dest = Join-Path $repoPath $file
        if ((Test-Path $src) -and (-not (Test-Path $dest))) {
            $content = [System.IO.File]::ReadAllText($src)
            if ($file -eq 'CITATION.cff') {
                $content = $content.Replace('title: "Repository Template"', "title: `"$repoName`"")
            }
            if (-not $DryRun) {
                Write-Utf8Lf -Path $dest -Content $content
            }
            Write-Host "  [CREATE] $file" -ForegroundColor Cyan
        }
    }

    # 2.05 Auto-repair Template placeholder in existing CITATION.cff
    $citationPath = Join-Path $repoPath "CITATION.cff"
    if (Test-Path $citationPath) {
        $citContent = [System.IO.File]::ReadAllText($citationPath)
        if ($citContent -match 'title:\s*"Repository Template"') {
            $repairedCit = $citContent -replace 'title:\s*"Repository Template"', "title: `"$repoName`""
            if (-not $DryRun) {
                Write-Utf8Lf -Path $citationPath -Content $repairedCit
            }
            Write-Host "  [REPAIR] CITATION.cff (title -> $repoName)" -ForegroundColor Yellow
        }
    }

    # 2.1 Merge baseline .prettierignore entries without overwriting stack-specific rules
    $prettierIgnorePath = Join-Path $repoPath ".prettierignore"
    if (Test-Path $prettierIgnorePath) {
        $existingLines = @(Get-Content $prettierIgnorePath)
        $missingLines = @($templatePrettierIgnore | Where-Object { $_ -notin $existingLines })
        if ($missingLines.Count -gt 0) {
            if (-not $DryRun) {
                $updatedLines = $existingLines + $missingLines
                $content = ($updatedLines -join "`n") + "`n"
                Write-Utf8Lf -Path $prettierIgnorePath -Content $content
            }
            Write-Host "  [MERGE] .prettierignore (+$($missingLines.Count) baseline entries)" -ForegroundColor Gray
        }
    }

    # 3. Create missing README.md, TODO.md, CHANGELOG.md if absent
    $repoDocs = @("README.md", "TODO.md", "CHANGELOG.md")
    foreach ($file in $repoDocs) {
        $dest = Join-Path $repoPath $file
        if (-not (Test-Path $dest)) {
            $src = Join-Path $templateDir $file
            if (Test-Path $src) {
                if (-not $DryRun) {
                    Write-Utf8Lf -Path $dest -Content ([System.IO.File]::ReadAllText($src))
                }
                Write-Host "  [CREATE] $file" -ForegroundColor Cyan
            }
        }
    }

    # 4. Sync Copilot instructions if missing
    $copilotSrc = Join-Path $templateDir ".github/copilot-instructions.md"
    $copilotDest = Join-Path $repoPath ".github/copilot-instructions.md"
    if ((Test-Path $copilotSrc) -and (-not (Test-Path $copilotDest))) {
        if (-not $DryRun) {
            Write-Utf8Lf -Path $copilotDest -Content ([System.IO.File]::ReadAllText($copilotSrc))
        }
        Write-Host "  [CREATE] .github/copilot-instructions.md" -ForegroundColor Cyan
    }

    # 5. Sync GitHub infrastructure (.github/) (diff-aware, LF normalized)
    foreach ($relPath in $workflows) {
        $src = Join-Path $templateDir $relPath
        $dest = Join-Path $repoPath $relPath
        if ((Test-Path $src) -and (Test-FileContentDiff -SourcePath $src -DestPath $dest)) {
            $action = if (Test-Path $dest) { 'UPDATE' } else { 'CREATE' }
            if (-not $DryRun) {
                Write-Utf8Lf -Path $dest -Content ([System.IO.File]::ReadAllText($src))
            }
            Write-Host "  [$action] $relPath" -ForegroundColor Cyan
        }
    }

    # 5.05 Remove legacy workflows superseded by ci-lint.yml
    foreach ($legacyRel in $legacyWorkflows) {
        $legacyDest = Join-Path $repoPath $legacyRel
        if (Test-Path $legacyDest) {
            if (-not $DryRun) {
                Remove-Item -Path $legacyDest -Force
            }
            Write-Host "  [REMOVE LEGACY] $legacyRel (superseded by ci-lint.yml)" -ForegroundColor Yellow
        }
    }

    # 5.1 Sync GitHub Issue Templates if missing & auto-repair CTOUT/Template URL leaks
    $issueTemplates = @(
        ".github/ISSUE_TEMPLATE/config.yml",
        ".github/ISSUE_TEMPLATE/bug_report.yml",
        ".github/ISSUE_TEMPLATE/feature_request.yml"
    )
    foreach ($relPath in $issueTemplates) {
        $src = Join-Path $templateDir $relPath
        $dest = Join-Path $repoPath $relPath
        if ((Test-Path $src) -and (-not (Test-Path $dest))) {
            $content = [System.IO.File]::ReadAllText($src)
            if ($relPath -eq ".github/ISSUE_TEMPLATE/config.yml") {
                $content = $content.Replace("CTOUT/Template", "CTOUT/$repoName")
            }
            if (-not $DryRun) {
                Write-Utf8Lf -Path $dest -Content $content
            }
            Write-Host "  [CREATE] $relPath" -ForegroundColor Cyan
        }
    }

    $issueConfigPath = Join-Path $repoPath ".github/ISSUE_TEMPLATE/config.yml"
    if (Test-Path $issueConfigPath) {
        $issueCfg = [System.IO.File]::ReadAllText($issueConfigPath)
        if ($issueCfg -match 'CTOUT/Template') {
            $repairedCfg = $issueCfg.Replace("CTOUT/Template", "CTOUT/$repoName")
            if (-not $DryRun) {
                Write-Utf8Lf -Path $issueConfigPath -Content $repairedCfg
            }
            Write-Host "  [REPAIR] .github/ISSUE_TEMPLATE/config.yml (CTOUT/Template -> CTOUT/$repoName)" -ForegroundColor Yellow
        }
    }

    # 6. Tailored Dependabot configuration (.github/dependabot.yml)
    $blocks = @(
@"
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
"@
    )

    $npmDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('package.json')
    foreach ($dir in $npmDirs) {
        $blocks += @"
  - package-ecosystem: "npm"
    directory: "$dir"
    schedule:
      interval: "weekly"
"@
    }

    $nugetDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('*.csproj', '*.slnx')
    if ($nugetDirs.Count -gt 0) {
        $blocks += @"
  - package-ecosystem: "nuget"
    directory: "/"
    schedule:
      interval: "weekly"
"@
    }

    $dockerDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('Dockerfile')
    foreach ($dir in $dockerDirs) {
        $blocks += @"
  - package-ecosystem: "docker"
    directory: "$dir"
    schedule:
      interval: "weekly"
"@
    }

    $composeDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('docker-compose*.yml', 'docker-compose*.yaml', 'compose*.yml', 'compose*.yaml')
    foreach ($dir in $composeDirs) {
        $blocks += @"
  - package-ecosystem: "docker-compose"
    directory: "$dir"
    schedule:
      interval: "weekly"
"@
    }

    $tfDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('*.tf')
    foreach ($dir in $tfDirs) {
        $blocks += @"
  - package-ecosystem: "terraform"
    directory: "$dir"
    schedule:
      interval: "weekly"
"@
    }

    $pipDirs = Get-RelativeDependabotDirectory -RepoPath $repoPath -Patterns @('requirements*.txt', 'pyproject.toml')
    foreach ($dir in $pipDirs) {
        $blocks += @"
  - package-ecosystem: "pip"
    directory: "$dir"
    schedule:
      interval: "weekly"
"@
    }

    $dependabotYaml = ("version: 2`n" + "updates:`n" + ($blocks -join "`n") + "`n").Replace("`r`n", "`n")
    $depDest = Join-Path $repoPath ".github/dependabot.yml"
    $depChanged = (-not (Test-Path $depDest)) -or ([System.IO.File]::ReadAllText($depDest).Replace("`r`n", "`n") -cne $dependabotYaml)
    if ($depChanged) {
        $depAction = if (Test-Path $depDest) { 'UPDATE TAILORED' } else { 'CREATE TAILORED' }
        if (-not $DryRun) {
            Write-Utf8Lf -Path $depDest -Content $dependabotYaml
        }
        Write-Host "  [$depAction] .github/dependabot.yml" -ForegroundColor Cyan
    }

    # 6.1 Enforce package.json Prettier & CSpell CI Script Parity
    $pkgPath = Join-Path $repoPath "package.json"
    if (Test-Path $pkgPath) {
        try {
            $pkgRaw = Get-Content $pkgPath -Raw
            $pkgObj = $pkgRaw | ConvertFrom-Json
            if ($pkgObj.scripts) {
                $pkgChanged = $false
                if ($pkgObj.scripts.PSObject.Properties['format'] -and $pkgObj.scripts.format -match 'prettier\s+--write\s+"\*\*/') {
                    $pkgObj.scripts.format = "prettier --write ."
                    $pkgChanged = $true
                }
                if ($pkgObj.scripts.PSObject.Properties['format:check'] -and $pkgObj.scripts.'format:check' -match 'prettier\s+--check\s+"\*\*/') {
                    $pkgObj.scripts.'format:check' = "prettier --check ."
                    $pkgChanged = $true
                }
                if ($pkgObj.scripts.PSObject.Properties['spellcheck'] -and $pkgObj.scripts.spellcheck -match 'cspell\s+"\*\*/\*\.') {
                    $pkgObj.scripts.spellcheck = 'cspell "**"'
                    $pkgChanged = $true
                }
                if ($pkgChanged) {
                    if (-not $DryRun) {
                        $pkgFormatted = ($pkgObj | ConvertTo-Json -Depth 10).Replace("`r`n", "`n") + "`n"
                        Write-Utf8Lf -Path $pkgPath -Content $pkgFormatted
                        npx prettier --write "$pkgPath" 2>$null
                    }
                    Write-Host "  [STANDARDIZE] package.json lint/format scripts aligned with CI" -ForegroundColor Cyan
                }
            }
        } catch {
            Write-Warning "  Failed to inspect package.json for ${repoName}: $_"
        }
    }

    # 7. CSpell Standardization (language en-GB, .trunk ignore, baseline & sorted words)
    $cspellPath = Join-Path $repoPath "cspell.json"
    $srcCspell = Join-Path $templateDir "cspell.json"
    $templateCspellWords = @((Get-Content $srcCspell -Raw -Encoding UTF8 | ConvertFrom-Json).words)
    if (-not (Test-Path $cspellPath)) {
        if (-not $DryRun) {
            Write-Utf8Lf -Path $cspellPath -Content ([System.IO.File]::ReadAllText($srcCspell))
        }
        Write-Host "  [CREATE] cspell.json" -ForegroundColor Cyan
    } else {
        try {
            $jsonRaw = Get-Content $cspellPath -Raw -Encoding UTF8
            $cspellObj = $jsonRaw | ConvertFrom-Json
            $origLang = $cspellObj.language
            $origIgnore = if ($cspellObj.ignorePaths) { @($cspellObj.ignorePaths) } else { @() }
            $needsTrunkIgnore = ($origIgnore.Count -gt 0) -and ('.trunk' -notin $origIgnore)
            $origWords = if ($cspellObj.words) { @($cspellObj.words) } else { @() }
            $mergedWords = @((@($origWords) + $templateCspellWords) | Sort-Object -Unique)
            $needsCspellUpdate = ($origLang -cne "en-GB") -or $needsTrunkIgnore -or (($origWords -join "`0") -cne ($mergedWords -join "`0"))
            if ($needsCspellUpdate) {
                $cspellObj.language = "en-GB"
                if ($needsTrunkIgnore) {
                    $cspellObj.ignorePaths = @($origIgnore + @('.trunk'))
                }
                $cspellObj.words = $mergedWords
                if (-not $DryRun) {
                    $formattedJson = ($cspellObj | ConvertTo-Json -Depth 10).Replace("`r`n", "`n") + "`n"
                    Write-Utf8Lf -Path $cspellPath -Content $formattedJson
                    npx prettier --write "$cspellPath" 2>$null
                }
                Write-Host "  [SORT/STANDARDIZE] cspell.json (en-GB, baseline & sorted words)" -ForegroundColor Cyan
            }
        } catch {
            Write-Warning "  Failed to format cspell.json for ${repoName}: $_"
        }
    }

    # 8. Apply Remote GitHub Settings (if -ApplyRemoteSettings flag passed)
    if ($ApplyRemoteSettings) {
        Write-Host "  [REMOTE] Applying GitHub remote settings for CTOUT/${repoName}..." -ForegroundColor Yellow
        try {
            gh repo edit "CTOUT/${repoName}" --enable-discussions --enable-issues --delete-branch-on-merge --enable-squash-merge --enable-wiki=false
            Write-Host "  [REMOTE OK] Settings applied successfully for CTOUT/${repoName}" -ForegroundColor Green
        } catch {
            Write-Warning "  Remote settings failed for CTOUT/${repoName}: $_"
        }
    }
}

Write-Host "`nSynchronization process complete." -ForegroundColor Green
