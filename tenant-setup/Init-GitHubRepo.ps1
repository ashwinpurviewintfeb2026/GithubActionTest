<#
.SYNOPSIS
    Creates a GitHub repo for the tenant-setup scripts and pushes them — run from Azure Cloud Shell.

.DESCRIPTION
    Bootstrap script designed to run from the test tenant's Azure Cloud Shell.
    It creates a GitHub repository containing ONLY the tenant-setup scripts
    (and optionally docs), so you can clone them on any machine or Cloud Shell
    session and run the test pipeline.

    This repo does NOT contain the GitHub Action source code. The action lives
    in its own separate repo and is referenced via -ActionRef or -LocalActionPath
    when running the test pipeline.

    Typical flow from a fresh Cloud Shell session:

      1. Upload the tenant-setup folder (and optionally docs/) to Cloud Shell
      2. Run this script to create the GitHub repo and push the scripts
      3. Run the tenant setup pipeline:
           .\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "owner/ActionRepo@main"

    The script handles:
      - gh CLI authentication check (prompts if not logged in)
      - GitHub repo creation (private by default, -Public to make public)
      - .gitignore creation (excludes config.json which contains tenant-specific state)
      - git init, commit, and push
      - Outputs next-step instructions

    Azure Cloud Shell has git pre-installed.

.PARAMETER RepoName
    Name for the GitHub repository. Defaults to "PurviewTenantSetup".

.PARAMETER ProjectPath
    Path to the folder to push. Defaults to $PSScriptRoot (the tenant-setup folder).

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated gh user.

.PARAMETER Public
    Create the repo as public. Default is private.

.PARAMETER IncludeDocs
    Also include the docs/ folder (sibling of tenant-setup) in the repo.

.PARAMETER ConfigPath
    Path to config.json. Updated with setupRepo on success.

.EXAMPLE
    # Default — creates private repo with tenant-setup scripts
    .\Init-GitHubRepo.ps1

    # Custom repo name, public, include docs
    .\Init-GitHubRepo.ps1 -RepoName "MyTenantSetup" -Public -IncludeDocs

    # Specify org
    .\Init-GitHubRepo.ps1 -OrgOrUser "myorg"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RepoName = "PurviewTenantSetup",

    [Parameter()]
    [string]$ProjectPath,

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [switch]$Public,

    [Parameter()]
    [switch]$IncludeDocs,

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Init Tenant Setup Repo (Cloud Shell)" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # ── Resolve source path ───────────────────────────────────────────────
    if (-not $ProjectPath) {
        $ProjectPath = $PSScriptRoot
    }
    if (-not (Test-Path $ProjectPath)) {
        throw "Path not found: $ProjectPath"
    }
    $ProjectPath = (Resolve-Path $ProjectPath).Path
    Write-Info "Source: $ProjectPath"

    # Validate that this looks like the tenant-setup folder
    $runAll = Join-Path $ProjectPath "Run-All.ps1"
    $helpers = Join-Path $ProjectPath "Helpers.ps1"
    if (-not (Test-Path $runAll)) {
        Write-Warn "Run-All.ps1 not found in $ProjectPath — are you sure this is the tenant-setup folder?"
    }
    Write-Host ""

    # ── Check prerequisites ──────────────────────────────────────────────
    Write-Step "Checking prerequisites..."

    # git
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if (-not $gitCmd) { throw "git is not installed. In Cloud Shell it should be pre-installed." }
    Write-Ok "git available."

    # gh CLI
    $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
    if (-not $ghCmd) {
        Write-Warn "gh CLI not found. Installing..."
        # Cloud Shell (Ubuntu-based) — install via apt or conda
        if (Get-Command conda -ErrorAction SilentlyContinue) {
            conda install -y -c conda-forge gh 2>&1 | Out-Null
        }
        elseif (Get-Command apt-get -ErrorAction SilentlyContinue) {
            sudo apt-get update -qq 2>&1 | Out-Null
            sudo apt-get install -y gh 2>&1 | Out-Null
        }
        else {
            throw "gh CLI not found and cannot auto-install. Install manually: https://cli.github.com/"
        }
        $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
        if (-not $ghCmd) { throw "gh CLI installation failed." }
        Write-Ok "gh CLI installed."
    }
    else {
        Write-Ok "gh CLI available."
    }

    # gh auth check
    $authStatus = gh auth status 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Warn "gh CLI not authenticated. Starting login..."
        Write-Host ""
        Write-Host "  Follow the prompts to authenticate with GitHub." -ForegroundColor Yellow
        Write-Host "  For Cloud Shell, choose HTTPS protocol and 'Login with a web browser'." -ForegroundColor Yellow
        Write-Host ""
        gh auth login
        if ($LASTEXITCODE -ne 0) { throw "gh auth login failed." }
    }
    Write-Ok "gh CLI authenticated."

    # Resolve owner
    if (-not $OrgOrUser) {
        $OrgOrUser = gh api user --jq '.login' 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $OrgOrUser) {
            throw "Cannot determine GitHub user. Run 'gh auth login' first."
        }
    }
    Write-Ok "GitHub owner: $OrgOrUser"
    Write-Host ""

    # ── Stage files in a temp directory ────────────────────────────────────
    Write-Step "Staging tenant-setup files..."
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $tempDir = Join-Path $tempRoot "tenant-setup-init-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        # Copy tenant-setup folder
        $destSetup = Join-Path $tempDir "tenant-setup"
        Copy-Item -Path $ProjectPath -Destination $destSetup -Recurse

        # Remove config.json from the copy (contains tenant-specific secrets)
        $stagedConfig = Join-Path $destSetup "config.json"
        if (Test-Path $stagedConfig) {
            Remove-Item $stagedConfig -Force
        }

        # Optionally copy docs/
        if ($IncludeDocs) {
            $docsSource = Join-Path (Split-Path -Parent $ProjectPath) "docs"
            if (Test-Path $docsSource) {
                Copy-Item -Path $docsSource -Destination (Join-Path $tempDir "docs") -Recurse
                Write-Ok "docs/ folder included."
            }
            else {
                Write-Warn "docs/ folder not found at $docsSource — skipping."
            }
        }

        # Create .gitignore
        $gitignoreContent = @(
            'tenant-setup/config.json',
            '.env',
            'credentials.json'
        ) -join "`n"
        $gitignoreContent += "`n"
        Set-Content -Path (Join-Path $tempDir ".gitignore") -Value $gitignoreContent -Encoding UTF8 -NoNewline
        Write-Ok ".gitignore created."

        # Create a simple top-level README
        $readmeContent = @"
# Purview Tenant Setup

Scripts for configuring a test M365 E5 tenant and running end-to-end tests
against the Purview Data Security GitHub Action.

See [tenant-setup/README.md](tenant-setup/README.md) for full documentation.

## Quick Start

``````powershell
cd tenant-setup
az login
gh auth login

# Run the full pipeline (action must already be published)
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "owner/PurviewGithubActions@main"
``````
"@
        Set-Content -Path (Join-Path $tempDir "README.md") -Value $readmeContent -Encoding UTF8

        $fileCount = (Get-ChildItem -Path $tempDir -Recurse -File).Count
        Write-Ok "$fileCount files staged."
        Write-Host ""

        # ── Create GitHub repo ───────────────────────────────────────────────
        $repoFullName = "$OrgOrUser/$RepoName"
        Write-Step "Checking GitHub repository $repoFullName..."

        gh repo view $repoFullName --json name 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            $visibility = if ($Public) { '--public' } else { '--private' }
            Write-Step "Creating $($Public ? 'public' : 'private') repository $repoFullName..."
            gh repo create $repoFullName $visibility --description "Purview tenant setup and test scripts" 2>$null
            if ($LASTEXITCODE -ne 0) { throw "Failed to create repository: $repoFullName" }
            Write-Ok "Repository created."
        }
        else {
            Write-Warn "Repository $repoFullName already exists. Will push to it."
        }
        Write-Host ""

        # ── Git init and push ────────────────────────────────────────────────
        Write-Step "Initializing git and pushing..."
        Push-Location $tempDir
        try {
            git init 2>$null | Out-Null
            git branch -M main 2>$null

            # Ensure git identity is configured (Cloud Shell may not have it)
            $gitUser = git config user.name 2>$null
            if (-not $gitUser) {
                git config user.name $OrgOrUser 2>$null
                git config user.email "$OrgOrUser@users.noreply.github.com" 2>$null
            }

            $targetUrl = "https://github.com/$repoFullName.git"
            git remote add origin $targetUrl 2>$null

            git add -A 2>$null
            git commit -m "Initial commit: Purview tenant setup scripts" 2>$null
            if ($LASTEXITCODE -ne 0) { throw "git commit failed." }
            Write-Ok "Committed."

            Write-Step "Pushing to origin main..."
            git push -u origin main --force 2>$null
            if ($LASTEXITCODE -ne 0) { throw "git push failed. Check gh auth and repo permissions." }
            Write-Ok "Pushed to $repoFullName"
        }
        finally { Pop-Location }
    }
    finally {
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""

    # ── Update config.json ───────────────────────────────────────────────
    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    }
    else {
        $config = [PSCustomObject]@{}
    }
    $config | Add-Member -NotePropertyName 'setupRepo' -NotePropertyValue $repoFullName -Force
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
    Write-Ok "config.json updated: setupRepo = $repoFullName"

    # ── Summary ──────────────────────────────────────────────────────────
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Tenant Setup Repo Ready" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Repo:  https://github.com/$repoFullName" -ForegroundColor White
    Write-Host ""
    Write-Host "  This repo contains the tenant-setup scripts only." -ForegroundColor White
    Write-Host "  The GitHub Action source code lives in a separate repo." -ForegroundColor White
    Write-Host ""
    Write-Host "  To clone in Cloud Shell:" -ForegroundColor Cyan
    Write-Host "    gh repo clone $repoFullName" -ForegroundColor White
    Write-Host "    cd $RepoName/tenant-setup" -ForegroundColor White
    Write-Host ""
    Write-Host "  Next steps:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  # If the action is already in a GitHub repo:" -ForegroundColor DarkGray
    Write-Host "  .\Run-All.ps1 -TestRepoName `"purview-test`" -ActionRef `"owner/ActionRepo@main`"" -ForegroundColor White
    Write-Host ""
    Write-Host "  # If the action code is local (not yet published):" -ForegroundColor DarkGray
    Write-Host "  .\Publish-Action.ps1 -ActionSourcePath `"~/GithubActionPurview`"" -ForegroundColor White
    Write-Host "  .\Run-All.ps1 -TestRepoName `"purview-test`" -ActionRef `"owner/PurviewGithubActions@main`"" -ForegroundColor White
    Write-Host ""
    Write-Host "  # Or embed the action locally (no separate action repo):" -ForegroundColor DarkGray
    Write-Host "  .\Run-All.ps1 -TestRepoName `"purview-test`" -LocalActionPath `"~/GithubActionPurview`"" -ForegroundColor White
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
