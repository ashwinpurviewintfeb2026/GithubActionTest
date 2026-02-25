<#
.SYNOPSIS
    Creates a test pull request to trigger the test-pr-diff.yml workflow.

.DESCRIPTION
    The test-pr-diff.yml workflow fires on pull_request events (not workflow_dispatch),
    so it cannot be triggered by 'gh workflow run'. This script automates it:

      1. Clones the consumer test repo to a temp directory
      2. Creates a branch with synthetic credit card content
      3. Pushes the branch and opens a pull request
      4. Polls for the test-pr-diff workflow to complete
      5. Closes the PR and deletes the branch (unless -KeepPR)

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER TimeoutMinutes
    Maximum wait for the workflow run. Defaults to 15.

.PARAMETER KeepPR
    Leave the PR open after the test (branch is not deleted).

.EXAMPLE
    .\Step6-Run-PR-Test.ps1
    .\Step6-Run-PR-Test.ps1 -TimeoutMinutes 20 -KeepPR
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [int]$TimeoutMinutes = 15,

    [Parameter()]
    [switch]$KeepPR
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
    Write-Host " Step 6: PR Diff Test" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Test-Path $ConfigPath)) {
        throw "config.json not found at $ConfigPath."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    $repo = if ($config.consumerRepo) { $config.consumerRepo } else { $null }
    if (-not $repo) { throw "consumerRepo not set in config. Run Step4-Create-TestRepo.ps1 first." }
    Write-Ok "Consumer repo: $repo"

    $branchName = "test-pr-diff-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    Write-Info "Test branch:   $branchName"
    Write-Host ""

    # Clone → branch → add content → push
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $tempDir = Join-Path $tempRoot "purview-pr-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        Push-Location $tempDir

        Write-Step "Cloning $repo..."
        git clone "https://github.com/$repo.git" . 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to clone $repo" }
        Write-Ok "Cloned."

        # Ensure git identity is configured (Cloud Shell may not have it)
        $gitUser = git config user.name 2>$null
        if (-not $gitUser) {
            $ghUser = gh api user --jq '.login' 2>$null
            if ($ghUser) {
                git config user.name $ghUser 2>$null
                git config user.email "$ghUser@users.noreply.github.com" 2>$null
            }
        }

        Write-Step "Creating branch $branchName..."
        git checkout -b $branchName 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to create branch" }

        Write-Step "Adding sensitive content..."
        $sensitiveDir = Join-Path $tempDir "test-data"
        if (-not (Test-Path $sensitiveDir)) { New-Item -ItemType Directory -Path $sensitiveDir -Force | Out-Null }
        @"
Customer Payment Record (TEST DATA - PR DIFF SCAN)
====================================================
Customer: Jane Smith
Payment Method: Visa
Card Number: 4111-1111-1111-1111
Expiry: 12/2029
Test branch: $branchName
Note: Synthetic test data for DLP validation via PR diff.
"@ | Set-Content -Path (Join-Path $sensitiveDir "sensitive.txt") -Encoding UTF8

        git add -A 2>$null
        git commit -m "test: sensitive content for PR diff scan ($branchName)" 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to commit" }

        Write-Step "Pushing branch..."
        git push origin $branchName 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to push branch" }
        Write-Ok "Branch pushed."
    }
    finally {
        Pop-Location
        if (Test-Path $tempDir) { Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # Create PR
    Write-Step "Creating pull request..."
    $prBody = "Automated test PR for Purview GitHub Action PR diff scanning.`nBranch: $branchName"
    $prUrl = gh pr create `
        --repo $repo --head $branchName --base main `
        --title "test: PR diff DLP scan ($branchName)" `
        --body $prBody 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Failed to create PR (branch was pushed but PR not created)." }
    $prNumber = ($prUrl -split '/')[-1]
    Write-Ok "PR #${prNumber}: $prUrl"
    Write-Host ""

    # Poll for workflow run
    Write-Step "Waiting for test-pr-diff.yml workflow (up to ${TimeoutMinutes}min)..."
    $runId   = $null
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    for ($retry = 0; $retry -lt 24; $retry++) {
        Start-Sleep -Seconds 5
        $runJson = gh run list --repo $repo --workflow test-pr-diff.yml --limit 1 `
                               --json databaseId,status,headBranch 2>$null
        if ($LASTEXITCODE -eq 0 -and $runJson) {
            $runs = $runJson | ConvertFrom-Json
            if ($runs -and $runs.Count -gt 0 -and $runs[0].headBranch -eq $branchName) {
                $runId = $runs[0].databaseId; break
            }
        }
        Write-Host "." -NoNewline
    }
    Write-Host ""

    $conclusion = 'unknown'
    if (-not $runId) {
        Write-Warn "No run found for branch $branchName within detection window."
        Write-Warn "Check manually: gh run list --repo $repo --workflow test-pr-diff.yml"
    }
    else {
        Write-Ok "Run ID: $runId — polling..."
        while ((Get-Date) -lt $deadline) {
            $statusJson = gh run view $runId --repo $repo --json status,conclusion 2>$null
            if ($LASTEXITCODE -eq 0 -and $statusJson) {
                $s = $statusJson | ConvertFrom-Json
                if ($s.status -eq 'completed') { $conclusion = $s.conclusion; break }
            }
            Write-Host "." -NoNewline
            Start-Sleep -Seconds 10
        }
        Write-Host ""

        if     ($conclusion -eq 'success') { Write-Ok   "test-pr-diff -> $conclusion" }
        elseif ($conclusion -eq 'unknown') { Write-Warn "test-pr-diff -> TIMED OUT (gh run view $runId --repo $repo --log)" }
        else                               { Write-Fail "test-pr-diff -> $conclusion (gh run view $runId --repo $repo --log)" }
    }

    # Close PR
    if (-not $KeepPR) {
        Write-Host ""
        Write-Step "Closing PR #$prNumber..."
        gh pr close $prNumber --repo $repo --delete-branch 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Ok "PR closed and branch deleted." }
        else                     { Write-Warn "Could not auto-close PR. Close manually: $prUrl" }
    }
    else {
        Write-Info "PR left open (-KeepPR): $prUrl"
    }

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 6 Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
