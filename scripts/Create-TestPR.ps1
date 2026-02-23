<#
.SYNOPSIS
    Creates a test pull request to trigger the test-pr-diff.yml workflow.

.DESCRIPTION
    The test-pr-diff.yml workflow is triggered by a pull_request event (not workflow_dispatch),
    so it cannot be triggered via 'gh workflow run'. This script automates the PR creation:

      1. Clones the consumer test repository locally.
      2. Creates a new branch with a unique name.
      3. Adds/modifies test-data/sensitive.txt with a credit card number.
      4. Pushes the branch and creates a pull request via gh CLI.
      5. Polls for the test-pr-diff workflow run to complete.
      6. Reports the result and optionally closes the PR.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER TimeoutMinutes
    Maximum time to wait for the workflow run to complete. Defaults to 15.

.PARAMETER KeepPR
    If specified, leaves the PR open after the test. By default, the PR is closed.

.EXAMPLE
    .\Create-TestPR.ps1
    .\Create-TestPR.ps1 -TimeoutMinutes 20 -KeepPR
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

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " PR Diff Test Runner" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # Load config
    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found at $ConfigPath. Run Setup-AzureApp.ps1 and Setup-GitHubLocal.ps1 first."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    $repo = if ($config.consumerRepo) { $config.consumerRepo } elseif ($config.githubRepo) { $config.githubRepo } else { $null }
    if (-not $repo) {
        throw "Neither consumerRepo nor githubRepo set in config. Run Setup-GitHubLocal.ps1 first."
    }
    Write-Ok "Consumer repo: $repo"
    Write-Host ""

    # Unique branch name
    $branchName = "test-pr-diff-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    Write-Info "Test branch:   $branchName"
    Write-Host ""

    # Clone repo to a temp directory
    $tempDir = Join-Path $env:TEMP "purview-pr-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    Write-Step "Cloning $repo..."

    try {
        Push-Location $tempDir

        git clone "https://github.com/$repo.git" . 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to clone $repo"
        }
        Write-Ok "Cloned."
        Write-Host ""

        # Create and switch to test branch
        Write-Step "Creating branch $branchName..."
        git checkout -b $branchName 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create branch $branchName"
        }
        Write-Ok "On branch $branchName"
        Write-Host ""

        # Add/modify test-data/sensitive.txt with credit card content
        Write-Step "Adding sensitive content to test-data/sensitive.txt..."
        $sensitiveContent = @"
Customer Payment Record (TEST DATA - PR DIFF SCAN)
====================================================
Customer: Jane Smith
Email: jane.smith@example.com
Payment Method: Visa
Card Number: 4111-1111-1111-1111
Expiry: 12/2029
Amount: `$299.99
Test run: $branchName

Note: This file contains synthetic test data for DLP policy validation via PR diff scanning.
"@
        $sensitiveDir = Join-Path $tempDir "test-data"
        if (-not (Test-Path $sensitiveDir)) {
            New-Item -ItemType Directory -Path $sensitiveDir -Force | Out-Null
        }
        $sensitiveContent | Set-Content -Path (Join-Path $sensitiveDir "sensitive.txt") -Encoding UTF8
        Write-Ok "File written."
        Write-Host ""

        # Commit the change
        Write-Step "Committing change..."
        git add -A 2>$null
        git commit -m "test: add sensitive content for PR diff DLP scan ($branchName)" 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to commit"
        }
        Write-Ok "Committed."
        Write-Host ""

        # Push the branch
        Write-Step "Pushing branch to $repo..."
        git push origin $branchName 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to push branch $branchName"
        }
        Write-Ok "Pushed."
        Write-Host ""
    }
    finally {
        Pop-Location
        # Clean up temp dir
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Create the PR
    Write-Step "Creating pull request..."
    $prBody = "Automated test PR for Purview Data Security GitHub Action PR diff scanning.`n`nBranch: $branchName`nThis PR adds synthetic credit card test data to trigger the DLP scan."
    $prUrl = gh pr create `
        --repo $repo `
        --head $branchName `
        --base main `
        --title "test: PR diff DLP scan ($branchName)" `
        --body $prBody 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create pull request. The branch was pushed but the PR was not created."
    }
    $prNumber = ($prUrl -split '/')[-1]
    Write-Ok "PR created: $prUrl"
    Write-Host ""

    # Wait for the workflow run to appear and complete
    Write-Step "Waiting for test-pr-diff workflow run..."
    Write-Info "Polling for up to $TimeoutMinutes minutes..."
    Write-Host ""

    $runId = $null
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    # Wait for the run to appear (PR triggers can take 10-30 seconds)
    for ($retry = 0; $retry -lt 20; $retry++) {
        Start-Sleep -Seconds 5
        $runJson = gh run list `
            --repo $repo `
            --workflow "test-pr-diff.yml" `
            --limit 1 `
            --json databaseId,status,createdAt,headBranch 2>$null
        if ($LASTEXITCODE -eq 0 -and $runJson) {
            $runs = $runJson | ConvertFrom-Json
            if ($runs -and $runs.Count -gt 0 -and $runs[0].headBranch -eq $branchName) {
                $runId = $runs[0].databaseId
                break
            }
        }
        Write-Host "." -NoNewline
    }
    Write-Host ""

    if (-not $runId) {
        Write-Warn "Could not find a workflow run for branch $branchName within the detection window."
        Write-Warn "The workflow may have been triggered but not yet visible."
        Write-Warn "Check manually: gh run list --repo $repo --workflow test-pr-diff.yml"
    }
    else {
        Write-Ok "Run ID: $runId"
        Write-Info "Polling for completion..."

        $conclusion = 'unknown'
        while ((Get-Date) -lt $deadline) {
            $statusJson = gh run view $runId --repo $repo --json status,conclusion 2>$null
            if ($LASTEXITCODE -eq 0 -and $statusJson) {
                $runStatus = $statusJson | ConvertFrom-Json
                if ($runStatus.status -eq 'completed') {
                    $conclusion = $runStatus.conclusion
                    break
                }
            }
            Write-Host "." -NoNewline
            Start-Sleep -Seconds 10
        }
        Write-Host ""

        if ($conclusion -eq 'success') {
            Write-Ok "test-pr-diff -> $conclusion"
        }
        elseif ($conclusion -eq 'unknown') {
            Write-Warn "test-pr-diff -> TIMED OUT (run ID: $runId)"
            Write-Info "Check: gh run view $runId --repo $repo --log"
        }
        else {
            Write-Fail "test-pr-diff -> $conclusion (run ID: $runId)"
            Write-Info "Check: gh run view $runId --repo $repo --log"
        }
    }

    # Close the PR (unless -KeepPR)
    if (-not $KeepPR) {
        Write-Host ""
        Write-Step "Closing test PR #$prNumber..."
        gh pr close $prNumber --repo $repo --delete-branch 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "PR #$prNumber closed and branch $branchName deleted."
        }
        else {
            Write-Warn "Could not close PR automatically. Close it manually at $prUrl"
        }
    }
    else {
        Write-Info "PR #$prNumber left open (-KeepPR specified): $prUrl"
    }

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " PR Diff Test Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "PR diff test failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
