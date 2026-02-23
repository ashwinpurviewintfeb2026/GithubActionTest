<#
.SYNOPSIS
    Triggers test workflows and monitors their results.

.DESCRIPTION
    Runs the 6 dispatchable test workflows via 'gh workflow run', monitors each run
    until completion, and produces a pass/fail summary table.

.PARAMETER TimeoutMinutes
    Maximum time to wait for each workflow run to complete.

.PARAMETER SkipPrDiff
    Skip the PR diff test (requires creating an actual PR).

.PARAMETER WorkflowNames
    Specific workflow files to run. If omitted, runs all 6 dispatchable workflows.

.EXAMPLE
    .\Run-Tests.ps1
    .\Run-Tests.ps1 -TimeoutMinutes 20 -WorkflowNames @("test-allowed.yml", "test-audit-only.yml")
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [string[]]$WorkflowNames,

    [Parameter()]
    [int]$TimeoutMinutes = 15,

    [Parameter()]
    [switch]$SkipPrDiff
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

$DefaultWorkflows = @(
    'test-allowed.yml',
    'test-blocked.yml',
    'test-audit-only.yml',
    'test-user-map.yml',
    'test-chunking.yml',
    'test-fail-on-block.yml'
)

function Invoke-WorkflowAndWait {
    param(
        [string]$Repo,
        [string]$WorkflowFile,
        [int]$Timeout
    )

    $result = @{
        WorkflowFile = $WorkflowFile
        RunId        = $null
        Status       = 'unknown'
        Conclusion   = 'unknown'
        Duration     = ''
        Error        = $null
    }

    try {
        # Trigger the workflow
        Write-Info "  Triggering $WorkflowFile..."
        gh workflow run $WorkflowFile --repo $Repo --ref main 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to trigger workflow"
        }

        # Wait for the run to appear (can take a few seconds)
        $runId = $null
        for ($retry = 0; $retry -lt 10; $retry++) {
            Start-Sleep -Seconds 3
            $runJson = gh run list --repo $Repo --workflow $WorkflowFile --limit 1 --json databaseId,status,createdAt 2>$null
            if ($LASTEXITCODE -eq 0 -and $runJson) {
                $runs = $runJson | ConvertFrom-Json
                if ($runs -and $runs.Count -gt 0) {
                    $runId = $runs[0].databaseId
                    break
                }
            }
        }

        if (-not $runId) {
            throw "Could not find workflow run after triggering"
        }

        $result.RunId = $runId
        Write-Info "  Run ID: $runId - waiting for completion..."

        # Poll for completion
        $deadline = (Get-Date).AddMinutes($Timeout)
        $startTime = Get-Date

        while ((Get-Date) -lt $deadline) {
            $statusJson = gh run view $runId --repo $Repo --json status,conclusion 2>$null
            if ($LASTEXITCODE -eq 0 -and $statusJson) {
                $runStatus = $statusJson | ConvertFrom-Json
                if ($runStatus.status -eq 'completed') {
                    $result.Status = $runStatus.status
                    $result.Conclusion = $runStatus.conclusion
                    $elapsed = (Get-Date) - $startTime
                    $result.Duration = "$([math]::Round($elapsed.TotalSeconds))s"
                    break
                }
            }
            Start-Sleep -Seconds 10
        }

        if ($result.Status -ne 'completed') {
            $result.Status = 'timed_out'
            $result.Conclusion = 'timed_out'
            $result.Duration = "${Timeout}m (timeout)"
        }
    }
    catch {
        $result.Status = 'error'
        $result.Conclusion = 'error'
        $result.Error = $_.Exception.Message
    }

    return $result
}

function Get-ExpectedConclusion {
    param([string]$WorkflowFile)
    # All workflows are designed to succeed at the workflow level.
    # test-fail-on-block uses continue-on-error on the scan step,
    # and a verification step that checks the outcome.
    return 'success'
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Test Runner" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # Load config
    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found at $ConfigPath. Run Setup-AzureApp.ps1 and Setup-GitHub.ps1 first."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    # Support both new (consumerRepo) and legacy (githubRepo) config format
    $repo = if ($config.consumerRepo) { $config.consumerRepo } elseif ($config.githubRepo) { $config.githubRepo } else { $null }
    if (-not $repo) {
        throw "Neither consumerRepo nor githubRepo set in config. Run Setup-GitHub.ps1 first."
    }
    Write-Ok "Testing repo: $repo"

    # Determine which workflows to run
    $workflows = if ($WorkflowNames) { $WorkflowNames } else { $DefaultWorkflows }
    Write-Info "Running $($workflows.Count) test workflow(s)..."
    Write-Host ""

    # DLP propagation warning
    if ($config.policyName) {
        Write-Warn "DLP policy '$($config.policyName)' is configured."
        Write-Warn "Ensure it has been propagating for at least 30 minutes before running block tests."
        Write-Host ""
    }

    # Run each workflow
    $results = @()
    foreach ($wf in $workflows) {
        Write-Step "Running: $wf"
        $result = Invoke-WorkflowAndWait -Repo $repo -WorkflowFile $wf -Timeout $TimeoutMinutes
        $results += $result

        $expected = Get-ExpectedConclusion -WorkflowFile $wf
        $passed = $result.Conclusion -eq $expected

        if ($passed) {
            Write-Ok "  $wf -> $($result.Conclusion) ($($result.Duration))"
        }
        elseif ($result.Error) {
            Write-Fail "  $wf -> ERROR: $($result.Error)"
        }
        else {
            Write-Fail "  $wf -> $($result.Conclusion) (expected: $expected) ($($result.Duration))"
        }
        Write-Host ""
    }

    # Summary table
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Test Results Summary" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $tableRows = foreach ($r in $results) {
        $expected = Get-ExpectedConclusion -WorkflowFile $r.WorkflowFile
        $passed = $r.Conclusion -eq $expected
        [PSCustomObject]@{
            Workflow   = $r.WorkflowFile
            RunId      = if ($r.RunId) { $r.RunId } else { 'N/A' }
            Status     = $r.Status
            Conclusion = $r.Conclusion
            Expected   = $expected
            Result     = if ($passed) { 'PASS' } else { 'FAIL' }
            Duration   = $r.Duration
        }
    }
    $tableRows | Format-Table -AutoSize

    $passCount = ($results | Where-Object { $_.Conclusion -eq (Get-ExpectedConclusion -WorkflowFile $_.WorkflowFile) }).Count
    $totalCount = $results.Count

    Write-Host ""
    if ($passCount -eq $totalCount) {
        Write-Ok "All tests passed: $passCount/$totalCount"
    }
    else {
        Write-Fail "Tests passed: $passCount/$totalCount"
        Write-Host ""
        Write-Info "To view logs for a failed run:"
        foreach ($r in $results) {
            $expected = Get-ExpectedConclusion -WorkflowFile $r.WorkflowFile
            if ($r.Conclusion -ne $expected -and $r.RunId) {
                Write-Host "  gh run view $($r.RunId) --repo $repo --log" -ForegroundColor Yellow
            }
        }
    }

    Write-Host ""
    exit $(if ($passCount -eq $totalCount) { 0 } else { 1 })
}
catch {
    Write-Fail "Test runner failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
