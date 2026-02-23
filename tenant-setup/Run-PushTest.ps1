<#
.SYNOPSIS
    Pushes content to a test branch to trigger the test-push-diff.yml workflow.

.DESCRIPTION
    The test-push-diff.yml workflow fires on push events to 'test-push-diff/*'
    branches (not workflow_dispatch), so it cannot be triggered by 'gh workflow run'.
    This script automates the push-diff test:

      1. Clones the consumer test repo to a temp directory
      2. Creates a branch matching 'test-push-diff/<guid>'
      3. Adds content with synthetic credit card data
      4. Pushes the branch (triggering the workflow)
      5. Polls for the test-push-diff workflow to complete
      6. Deletes the remote branch (unless -KeepBranch)

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER TimeoutMinutes
    Maximum wait for the workflow run. Defaults to 15.

.PARAMETER KeepBranch
    Leave the remote branch after the test.

.EXAMPLE
    .\Run-PushTest.ps1
    .\Run-PushTest.ps1 -TimeoutMinutes 20 -KeepBranch
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [int]$TimeoutMinutes = 15,

    [Parameter()]
    [switch]$KeepBranch
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Push Diff Test" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $config = Test-ConfigJson -ConfigPath $ConfigPath -RequiredFields @('consumerRepo')
    $repo = $config.consumerRepo
    Write-Ok "Consumer repo: $repo"

    $suffix = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $branchName = "test-push-diff/$suffix"
    Write-Info "Test branch:   $branchName"
    Write-Host ""

    # Clone → branch → add content → push
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $tempDir = Join-Path $tempRoot "purview-push-$suffix"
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

        Write-Step "Adding test content..."
        $testDir = Join-Path $tempDir "test-data"
        if (-not (Test-Path $testDir)) { New-Item -ItemType Directory -Path $testDir -Force | Out-Null }
        @"
Push Diff Test Data (SYNTHETIC)
================================
Customer: Push Test User
Card Number: 4111-1111-1111-1111
Expiry: 06/2030
Branch: $branchName
Note: Synthetic test data for DLP validation via push diff.
"@ | Set-Content -Path (Join-Path $testDir "push-test.txt") -Encoding UTF8

        git add -A 2>$null
        git commit -m "test: push diff content ($branchName)" 2>$null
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
    Write-Host ""

    # Poll for workflow run
    Write-Step "Waiting for test-push-diff.yml workflow (up to ${TimeoutMinutes}min)..."
    $runId    = $null
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    for ($retry = 0; $retry -lt 24; $retry++) {
        Start-Sleep -Seconds 5
        $runJson = gh run list --repo $repo --workflow test-push-diff.yml --limit 1 `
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
        Write-Warn "Check manually: gh run list --repo $repo --workflow test-push-diff.yml"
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

        if     ($conclusion -eq 'success') { Write-Ok   "test-push-diff -> $conclusion" }
        elseif ($conclusion -eq 'unknown') { Write-Warn "test-push-diff -> TIMED OUT (gh run view $runId --repo $repo --log)" }
        else                               { Write-Fail "test-push-diff -> $conclusion (gh run view $runId --repo $repo --log)" }
    }

    # Cleanup branch
    if (-not $KeepBranch) {
        Write-Host ""
        Write-Step "Deleting remote branch $branchName..."
        gh api repos/$repo/git/refs/heads/$branchName -X DELETE 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Ok "Branch deleted." }
        else                     { Write-Warn "Could not delete branch. Delete manually." }
    }
    else {
        Write-Info "Branch left intact (-KeepBranch): $branchName"
    }

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Push Diff Test Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
