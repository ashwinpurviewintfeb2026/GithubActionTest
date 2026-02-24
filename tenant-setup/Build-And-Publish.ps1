<#
.SYNOPSIS
    Builds and publishes the GitHub Action to a target GitHub repo.

.DESCRIPTION
    This script:
      1. Clones the action source from a GitHub repo (or uses a local path)
      2. Builds the action (npm ci && npm run all) unless -SkipBuild is set
      3. Pushes the built action to the target GitHub repo via force-push
      4. Updates config.json with the actionRef

    Designed to work from anywhere — local machine, Azure Cloud Shell, etc.

.PARAMETER SourceRepo
    GitHub repo slug (owner/repo) containing the action source code.
    The repo is cloned into a temp directory for building.
    Defaults to ashwinpurviewintfeb2026/GithubActionTest.

.PARAMETER ActionSourcePath
    Local path to the action source code (must contain action.yml).
    If provided, SourceRepo is ignored — no clone is performed.

.PARAMETER TargetRepo
    GitHub repo slug (owner/repo) to push the built action to.
    Defaults to ashwinpurviewintfeb2026/GithubActionTest.

.PARAMETER Branch
    Branch name to push to. Defaults to "main".

.PARAMETER SkipBuild
    Skip npm entirely. Use if dist/index.js is already up-to-date in the source.

.PARAMETER BuildOnly
    Run only 'npm run build && npm run package' (compile + bundle).
    Skips lint and tests for faster publishes.

.PARAMETER ConfigPath
    Path to config.json to update with actionRef.

.EXAMPLE
    # Clone from default source, build, push to default target (same repo)
    ./Build-And-Publish.ps1

    # Use a local checkout instead of cloning
    ./Build-And-Publish.ps1 -ActionSourcePath "d:\GithubActionPurview"

    # Clone from one repo, publish to another
    ./Build-And-Publish.ps1 -SourceRepo "myorg/action-source" -TargetRepo "myorg/action-published"

    # Skip build if dist/ is already committed in the source repo
    ./Build-And-Publish.ps1 -SkipBuild

    # Quick publish: compile + package only (no lint/tests)
    ./Build-And-Publish.ps1 -BuildOnly
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$SourceRepo = "ashwinpurviewintfeb2026/GithubActionTest",

    [Parameter()]
    [string]$ActionSourcePath,

    [Parameter()]
    [string]$TargetRepo = "ashwinpurviewintfeb2026/GithubActionTest",

    [Parameter()]
    [string]$Branch = "main",

    [Parameter()]
    [switch]$SkipBuild,

    [Parameter()]
    [switch]$BuildOnly,

    [Parameter()]
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'

# ── Inline helpers (script works standalone without Helpers.ps1) ──────────
$helpersPath = Join-Path $PSScriptRoot "Helpers.ps1"
if (Test-Path $helpersPath) {
    . $helpersPath
}
else {
    function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
    function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
    function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
    function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
    function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }
    function Test-GhCli {
        $user = gh api user --jq '.login' 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $user) {
            throw "gh CLI not authenticated. Run 'gh auth login' first."
        }
        return $user
    }
}

# Default ConfigPath to script directory if not specified
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot "config.json"
}

# Track whether we created a temp clone directory
$cloneDir = $null

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Build & Publish Action" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # ── 0. Verify prerequisites ───────────────────────────────────────────────
    Write-Step "Verifying gh CLI authentication..."
    $ghUser = Test-GhCli
    Write-Ok "Authenticated as: $ghUser"

    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if (-not $gitCmd) { throw "git not found. Install git first." }
    Write-Ok "git available."
    Write-Host ""

    # ── 1. Resolve action source ──────────────────────────────────────────────
    if ($ActionSourcePath) {
        # Local path provided — use it directly
        if (-not (Test-Path $ActionSourcePath)) {
            throw "ActionSourcePath not found: $ActionSourcePath"
        }
        $ActionSourcePath = (Resolve-Path $ActionSourcePath).Path
        Write-Info "Using local source: $ActionSourcePath"
    }
    else {
        # Clone from SourceRepo
        Write-Step "Cloning source repo: $SourceRepo..."
        $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
        $cloneDir = Join-Path $tempRoot "purview-clone-$([guid]::NewGuid().ToString('N').Substring(0,8))"

        gh repo clone $SourceRepo $cloneDir -- --depth 1 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to clone $SourceRepo. Check that the repo exists and gh is authenticated."
        }
        $ActionSourcePath = $cloneDir
        Write-Ok "Cloned to: $cloneDir"
    }
    Write-Host ""

    # Validate source
    $actionYml = Join-Path $ActionSourcePath "action.yml"
    if (-not (Test-Path $actionYml)) {
        throw "action.yml not found at: $actionYml. Is this the action source directory?"
    }
    Write-Ok "action.yml found."

    $packageJson = Join-Path $ActionSourcePath "package.json"
    if (-not (Test-Path $packageJson)) {
        throw "package.json not found at: $packageJson"
    }
    Write-Ok "package.json found."
    Write-Host ""

    # ── 2. Build ──────────────────────────────────────────────────────────────
    # Use platform-appropriate path separator for dist/index.js
    $distIndex = Join-Path $ActionSourcePath "dist" "index.js"

    if ($SkipBuild -and (Test-Path $distIndex)) {
        Write-Ok "Skipping build — dist/index.js already exists."
    }
    elseif ($SkipBuild) {
        throw "dist/index.js not found and -SkipBuild was specified. Build first or drop -SkipBuild."
    }
    else {
        $npmPath = Get-Command npm -ErrorAction SilentlyContinue
        if (-not $npmPath) {
            if (Test-Path $distIndex) {
                Write-Warn "npm not found but dist/index.js exists. Using pre-built dist/."
            }
            else {
                throw "npm not found and dist/index.js missing. Install Node.js 20+ to build, or commit dist/ to the source repo and use -SkipBuild."
            }
        }
        else {
            Push-Location $ActionSourcePath
            try {
                Write-Step "Installing dependencies (npm ci)..."
                npm ci 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                if ($LASTEXITCODE -ne 0) { throw "npm ci failed (exit code $LASTEXITCODE)." }
                Write-Ok "Dependencies installed."

                if ($BuildOnly) {
                    Write-Step "Compiling TypeScript (npm run build)..."
                    npm run build 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    if ($LASTEXITCODE -ne 0) { throw "npm run build failed (exit code $LASTEXITCODE)." }

                    Write-Step "Packaging with ncc (npm run package)..."
                    npm run package 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    if ($LASTEXITCODE -ne 0) { throw "npm run package failed (exit code $LASTEXITCODE)." }
                    Write-Ok "Build + package succeeded (lint/tests skipped)."
                }
                else {
                    Write-Step "Full build (npm run all = lint + test + build + package)..."
                    npm run all 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    if ($LASTEXITCODE -ne 0) { throw "npm run all failed (exit code $LASTEXITCODE)." }
                    Write-Ok "Full build succeeded."
                }
            }
            finally { Pop-Location }

            if (-not (Test-Path $distIndex)) {
                throw "Build completed but dist/index.js not found. Check build output."
            }
        }
    }
    Write-Host ""

    # ── 3. Verify target repo ─────────────────────────────────────────────────
    Write-Step "Verifying target repo: $TargetRepo..."
    gh repo view $TargetRepo --json name 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warn "Repository '$TargetRepo' not found. Creating it..."
        gh repo create $TargetRepo --public --description "Purview Data Security GitHub Action" 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to create repository: $TargetRepo" }
        Write-Ok "Repository created."
    }
    else {
        Write-Ok "Target repo exists."
    }
    Write-Host ""

    # ── 4. Stage files into temp directory ────────────────────────────────────
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $stageDir = Join-Path $tempRoot "purview-publish-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

    try {
        Write-Step "Staging action files..."

        # Essential root files
        $filesToCopy = @(
            'action.yml',
            'package.json',
            'package-lock.json',
            'tsconfig.json',
            'jest.config.ts',
            'eslint.config.mjs',
            '.gitignore'
        )
        foreach ($f in $filesToCopy) {
            $src = Join-Path $ActionSourcePath $f
            if (Test-Path $src) {
                Copy-Item -Path $src -Destination (Join-Path $stageDir $f)
            }
        }

        # Directories (action code + built output + CI + tests)
        $dirsToCopy = @('src', 'dist', '.github', '__tests__')
        foreach ($d in $dirsToCopy) {
            $src = Join-Path $ActionSourcePath $d
            if (Test-Path $src) {
                Copy-Item -Path $src -Destination (Join-Path $stageDir $d) -Recurse
            }
        }

        # Validation
        if (-not (Test-Path (Join-Path $stageDir "action.yml"))) { throw "Staging failed: action.yml missing" }
        $stagedDist = Join-Path $stageDir "dist" "index.js"
        if (-not (Test-Path $stagedDist)) { throw "Staging failed: dist/index.js missing" }

        $fileCount = (Get-ChildItem -Path $stageDir -Recurse -File).Count
        Write-Ok "Staged $fileCount files."
        Write-Host ""

        # ── 5. Push to target repo ───────────────────────────────────────────
        Write-Step "Pushing to $TargetRepo ($Branch)..."

        Push-Location $stageDir
        try {
            git init 2>$null | Out-Null
            git branch -M $Branch 2>$null | Out-Null

            # Ensure git identity
            $existingUser = git config user.name 2>$null
            if (-not $existingUser) {
                git config user.name $ghUser 2>$null
                git config user.email "$ghUser@users.noreply.github.com" 2>$null
            }

            git remote add origin "https://github.com/$TargetRepo.git" 2>$null | Out-Null
            git add -A 2>$null | Out-Null
            git commit -m "Publish: Purview Data Security GitHub Action" 2>$null | Out-Null

            $pushOutput = git push -u origin $Branch --force 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Host $pushOutput -ForegroundColor Red
                throw "git push failed (exit code $LASTEXITCODE)."
            }
            Write-Ok "Pushed to $TargetRepo ($Branch)."
        }
        finally { Pop-Location }
    }
    finally {
        # Clean up staging directory
        if (Test-Path $stageDir) {
            Remove-Item -Path $stageDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""

    # ── 6. Update config.json ─────────────────────────────────────────────────
    $actionRef = "$TargetRepo@$Branch"

    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
        $config | Add-Member -NotePropertyName 'actionRef'  -NotePropertyValue $actionRef   -Force
        $config | Add-Member -NotePropertyName 'actionRepo' -NotePropertyValue $TargetRepo  -Force
        $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
        Write-Ok "config.json updated: actionRef = $actionRef"
    }
    else {
        Write-Info "No config.json at $ConfigPath — skipped update (this is fine for standalone use)."
    }

    # ── Summary ───────────────────────────────────────────────────────────────
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Green
    Write-Host " Published Successfully" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Repo:       https://github.com/$TargetRepo" -ForegroundColor White
    Write-Host "  Branch:     $Branch" -ForegroundColor White
    Write-Host "  ActionRef:  $actionRef" -ForegroundColor White
    Write-Host ""
    Write-Host "  Use in workflows as:" -ForegroundColor Cyan
    Write-Host "    uses: $actionRef" -ForegroundColor White
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
finally {
    # Clean up clone directory if we created one
    if ($cloneDir -and (Test-Path $cloneDir)) {
        Remove-Item -Path $cloneDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
