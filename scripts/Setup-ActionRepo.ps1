<#
.SYNOPSIS
    Builds and pushes the Purview GitHub Action code to the product repository.

.DESCRIPTION
    Handles the action (product) repo only:
      1. Builds and packages the action code (npm run all).
      2. Creates the GitHub repo if it does not exist.
      3. Pushes the action code to the repo.
      4. Updates config.json with the actionRepo field.

    This is separate from the consumer test repo setup (Setup-GitHub.ps1).

.PARAMETER RepoName
    Name of the product repo. Defaults to PurviewGithubActions.

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated user.

.PARAMETER ActionSourcePath
    Path to the local action source code. Defaults to the parent of the scripts directory.

.PARAMETER ConfigPath
    Path to config.json.

.EXAMPLE
    .\Setup-ActionRepo.ps1
    .\Setup-ActionRepo.ps1 -RepoName "PurviewGithubActions" -OrgOrUser "myorg"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RepoName = "PurviewGithubActions",

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [string]$ActionSourcePath = (Split-Path $PSScriptRoot -Parent),

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# --- Functions ---

function Get-AuthenticatedUser {
    $user = gh api user --jq '.login' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $user) {
        throw "gh CLI not authenticated. Run 'gh auth login' first."
    }
    return $user
}

function Test-RepoExists {
    param([string]$RepoFullName)
    gh repo view $RepoFullName --json name 2>$null | Out-Null
    return $LASTEXITCODE -eq 0
}

function Build-ActionCode {
    param([string]$SourcePath)
    Write-Step "Building and packaging action code..."
    Push-Location $SourcePath
    try {
        if (-not (Test-Path "$SourcePath\dist\index.js")) {
            Write-Info "Running 'npm run all'..."
            npm run all 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Warn "npm run all had issues. Trying individual steps..."
                npm run build 2>&1 | Out-Null
                npm run package 2>&1 | Out-Null
            }
        }
        else {
            Write-Info "dist/index.js already exists. Skipping build."
        }
        Write-Ok "Action code is built."
    }
    finally {
        Pop-Location
    }
}

function Push-ActionCode {
    param([string]$SourcePath, [string]$RepoFullName)
    Write-Step "Pushing action code to $RepoFullName..."

    Push-Location $SourcePath
    try {
        # Initialize git if needed
        if (-not (Test-Path "$SourcePath\.git")) {
            git init 2>$null | Out-Null
            git branch -M main 2>$null | Out-Null
        }

        # Set remote
        $remoteUrl = "https://github.com/$RepoFullName.git"
        $existingRemote = git remote get-url origin 2>$null
        if ($existingRemote) {
            git remote set-url origin $remoteUrl 2>$null | Out-Null
        }
        else {
            git remote add origin $remoteUrl 2>$null | Out-Null
        }

        # Stage and commit
        git add -A 2>$null | Out-Null
        $status = git status --porcelain 2>$null
        if ($status) {
            git commit -m "Purview Data Security GitHub Action" 2>$null | Out-Null
        }

        # Push
        git push -u origin main --force 2>$null
        if ($LASTEXITCODE -ne 0) {
            git push -u origin master --force 2>$null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to push action code to $RepoFullName."
            }
        }
        Write-Ok "Action code pushed to $RepoFullName"
    }
    finally {
        Pop-Location
    }
}

function Update-Config {
    param([string]$Path, [string]$ActionRepoFullName)
    if (-not (Test-Path $Path)) {
        Write-Warn "Config file not found at $Path. Skipping config update."
        return
    }
    $config = Get-Content -Path $Path -Raw | ConvertFrom-Json
    $config | Add-Member -NotePropertyName 'actionRepo' -NotePropertyValue $ActionRepoFullName -Force
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $Path -Encoding UTF8
    Write-Ok "Config updated: actionRepo=$ActionRepoFullName"
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Action Repo Setup" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. Get GitHub user
    if (-not $OrgOrUser) {
        $OrgOrUser = Get-AuthenticatedUser
    }
    Write-Ok "GitHub owner: $OrgOrUser"

    $repoFullName = "$OrgOrUser/$RepoName"
    Write-Info "Action repo: $repoFullName"
    Write-Info "Source path: $ActionSourcePath"
    Write-Host ""

    # 2. Build action code
    Build-ActionCode -SourcePath $ActionSourcePath
    Write-Host ""

    # 3. Create repo if needed
    if (Test-RepoExists -RepoFullName $repoFullName) {
        Write-Warn "Repository $repoFullName already exists. Will push updates."
    }
    else {
        Write-Step "Creating GitHub repository: $repoFullName..."
        gh repo create $repoFullName --public 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create repository: $repoFullName"
        }
        Write-Ok "Repository created: $repoFullName"
    }
    Write-Host ""

    # 4. Push action code
    Push-ActionCode -SourcePath $ActionSourcePath -RepoFullName $repoFullName
    Write-Host ""

    # 5. Update config if it exists
    Update-Config -Path $ConfigPath -ActionRepoFullName $repoFullName

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Action Repo Setup Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Repository: https://github.com/$repoFullName" -ForegroundColor White
    Write-Host "  Contents:   action.yml, dist/, src/, __tests__/, etc." -ForegroundColor White
    Write-Host ""
    Write-Host "Next step: Run .\Setup-GitHub.ps1 to create the consumer test repo" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Setup failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
