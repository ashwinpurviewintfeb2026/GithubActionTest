<#
.SYNOPSIS
    Builds and publishes the GitHub Action source code to a GitHub repository.

.DESCRIPTION
    When the action code hasn't been checked into any repo yet, this script:

      1. Locates the action source (action.yml, src/, package.json, etc.)
      2. Builds it if dist/index.js is missing (npm ci && npm run all)
      3. Creates a GitHub repo (or uses an existing one)
      4. Pushes the action code to the repo
      5. Outputs the ActionRef for use with Step4-Create-TestRepo.ps1

    After running this, you have a published action that can be referenced
    as 'uses: owner/repo@main' from any workflow.

    ALTERNATIVE: If you don't want a separate action repo, use Step4's
    -LocalActionPath parameter instead. That embeds the action in the
    consumer test repo and workflows use 'uses: ./' (no publishing needed).

.PARAMETER ActionSourcePath
    Path to the action source code (must contain action.yml).
    Defaults to the parent of tenant-setup (i.e. the repo root).

.PARAMETER ActionRepoName
    Name for the GitHub action repository.
    Defaults to "PurviewGithubActions".

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated user.

.PARAMETER SkipBuild
    Skip npm ci / npm run all. Use if dist/ is already built.

.PARAMETER ConfigPath
    Path to config.json.

.EXAMPLE
    # Publish from default source location
    .\Publish-Action.ps1 -ActionRepoName "PurviewGithubActions"

    # Already built, skip npm
    .\Publish-Action.ps1 -ActionRepoName "PurviewGithubActions" -SkipBuild

    # Specify source path explicitly
    .\Publish-Action.ps1 -ActionSourcePath "d:\GithubActionPurview" -ActionRepoName "PurviewGithubActions"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ActionSourcePath,

    [Parameter()]
    [string]$ActionRepoName = "PurviewGithubActions",

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [switch]$SkipBuild,

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Publish Action to GitHub" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # Resolve action source path
    if (-not $ActionSourcePath) {
        $ActionSourcePath = Split-Path -Parent $PSScriptRoot
    }
    $ActionSourcePath = (Resolve-Path $ActionSourcePath).Path
    Write-Info "Action source: $ActionSourcePath"

    # Validate action source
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

    # Check/build dist/
    $distIndex = Join-Path $ActionSourcePath "dist\index.js"
    if (-not (Test-Path $distIndex)) {
        if ($SkipBuild) {
            throw "dist/index.js not found and -SkipBuild was specified. Run 'npm run all' first."
        }
        Write-Step "dist/index.js not found. Building action..."

        # Check for node/npm
        $npmPath = Get-Command npm -ErrorAction SilentlyContinue
        if (-not $npmPath) {
            throw "npm not found. Install Node.js 20+ to build the action, or build on another machine and use -SkipBuild."
        }

        Push-Location $ActionSourcePath
        try {
            Write-Step "Running npm ci..."
            npm ci 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
            if ($LASTEXITCODE -ne 0) { throw "npm ci failed." }
            Write-Ok "Dependencies installed."

            Write-Step "Running npm run all (lint + test + build + package)..."
            npm run all 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
            if ($LASTEXITCODE -ne 0) { throw "npm run all failed." }
            Write-Ok "Build complete."
        }
        finally { Pop-Location }
    }
    else {
        Write-Ok "dist/index.js already exists."
    }
    Write-Host ""

    # Get GitHub user
    if (-not $OrgOrUser) {
        $OrgOrUser = gh api user --jq '.login' 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $OrgOrUser) {
            throw "gh CLI not authenticated. Run 'gh auth login' first."
        }
    }
    Write-Ok "GitHub owner: $OrgOrUser"

    $repoFullName = "$OrgOrUser/$ActionRepoName"
    Write-Info "Action repo: $repoFullName"
    Write-Host ""

    # Create repo if needed
    Write-Step "Checking GitHub repository $repoFullName..."
    gh repo view $repoFullName --json name 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Step "Creating public GitHub repository $repoFullName..."
        gh repo create $repoFullName --public --description "Purview Data Security GitHub Action" 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to create repository: $repoFullName" }
        Write-Ok "Repository created (public)."
    }
    else {
        Write-Warn "Repository already exists. Will force-push."
    }
    Write-Host ""

    # Stage and push action files
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $tempDir = Join-Path $tempRoot "purview-action-publish-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        Write-Step "Staging action files..."

        # Copy essential action files (not node_modules, not tenant-setup, not __tests__)
        $filesToCopy = @(
            'action.yml',
            'package.json',
            'package-lock.json',
            'tsconfig.json',
            '.gitignore'
        )
        foreach ($f in $filesToCopy) {
            $src = Join-Path $ActionSourcePath $f
            if (Test-Path $src) {
                Copy-Item -Path $src -Destination (Join-Path $tempDir $f)
            }
        }

        # Copy directories
        $dirsToCopy = @('src', 'lib', 'dist', '.github')
        foreach ($d in $dirsToCopy) {
            $src = Join-Path $ActionSourcePath $d
            if (Test-Path $src) {
                Copy-Item -Path $src -Destination (Join-Path $tempDir $d) -Recurse
            }
        }

        # Verify critical files are present
        if (-not (Test-Path (Join-Path $tempDir "action.yml"))) { throw "action.yml missing from staging" }
        if (-not (Test-Path (Join-Path $tempDir "dist\index.js"))) { throw "dist/index.js missing from staging" }
        Write-Ok "Files staged."

        Write-Step "Pushing to $repoFullName..."
        Push-Location $tempDir
        try {
            git init 2>$null | Out-Null
            git branch -M main 2>$null | Out-Null

            # Ensure git identity is configured (Cloud Shell may not have it)
            $gitUser = git config user.name 2>$null
            if (-not $gitUser) {
                git config user.name $OrgOrUser 2>$null
                git config user.email "$OrgOrUser@users.noreply.github.com" 2>$null
            }

            git remote add origin "https://github.com/$repoFullName.git" 2>$null | Out-Null
            git add -A 2>$null | Out-Null
            git commit -m "Publish: Purview Data Security GitHub Action" 2>$null | Out-Null
            git push -u origin main --force 2>$null
            if ($LASTEXITCODE -ne 0) { throw "Failed to push to $repoFullName" }
        }
        finally { Pop-Location }
        Write-Ok "Pushed to $repoFullName"
    }
    finally {
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""

    # Build the ActionRef
    $actionRef = "$repoFullName@main"

    # Update config.json
    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
        $config | Add-Member -NotePropertyName 'actionRef'  -NotePropertyValue $actionRef    -Force
        $config | Add-Member -NotePropertyName 'actionRepo' -NotePropertyValue $repoFullName -Force
        $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
        Write-Ok "config.json updated: actionRef=$actionRef"
    }

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Action Published" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Repo:       https://github.com/$repoFullName" -ForegroundColor White
    Write-Host "  ActionRef:  $actionRef" -ForegroundColor White
    Write-Host ""
    Write-Host "Next: use this ActionRef with Step4-Create-TestRepo.ps1:" -ForegroundColor Cyan
    Write-Host "  .\Step4-Create-TestRepo.ps1 -TestRepoName `"purview-test`" -ActionRef `"$actionRef`"" -ForegroundColor White
    Write-Host ""
    Write-Host "Or pass directly to Run-All.ps1:" -ForegroundColor Cyan
    Write-Host "  .\Run-All.ps1 -TestRepoName `"purview-test`" -ActionRef `"$actionRef`"" -ForegroundColor White
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
