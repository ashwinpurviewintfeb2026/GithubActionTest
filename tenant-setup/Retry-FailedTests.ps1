<#
.SYNOPSIS
    Re-runs only the failed test workflows from the most recent test run.

.DESCRIPTION
    Inspects the most recent run of each dispatch-based test workflow in the
    consumer repo. If a run concluded with anything other than 'success',
    it is re-triggered and monitored.

    This is a convenience wrapper around Step5-Run-Tests.ps1 that automatically
    identifies which workflows need re-running.

    Common use case: DLP policy hadn't propagated, so test-blocked and
    test-fail-on-block failed. After waiting, run this to retry only those two.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER TimeoutMinutes
    Maximum wait per workflow. Defaults to 15.

.EXAMPLE
    .\Retry-FailedTests.ps1
    .\Retry-FailedTests.ps1 -TimeoutMinutes 20
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [int]$TimeoutMinutes = 15
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

$AllWorkflows = @(
    'test-allowed.yml',
    'test-blocked.yml',
    'test-audit-only.yml',
    'test-user-map.yml',
    'test-chunking.yml',
    'test-fail-on-block.yml',
    'test-file-scan.yml'
)

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Retry Failed Tests" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $config = Test-ConfigJson -ConfigPath $ConfigPath -RequiredFields @('consumerRepo')
    $repo = $config.consumerRepo
    Write-Ok "Repo: $repo"
    Write-Host ""

    # Check most recent run for each workflow
    Write-Step "Checking latest run status for each workflow..."
    $failed = @()
    $neverRun = @()

    foreach ($wf in $AllWorkflows) {
        $runJson = gh run list --repo $repo --workflow $wf --limit 1 --json conclusion,status 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $runJson) {
            $neverRun += $wf
            continue
        }
        $runs = $runJson | ConvertFrom-Json
        if (-not $runs -or $runs.Count -eq 0) {
            $neverRun += $wf
            continue
        }
        $last = $runs[0]
        if ($last.status -ne 'completed') {
            Write-Info "  $wf — still running, skipping."
        }
        elseif ($last.conclusion -ne 'success') {
            Write-Fail "  $wf — last run: $($last.conclusion)"
            $failed += $wf
        }
        else {
            Write-Ok "  $wf — passed"
        }
    }
    Write-Host ""

    if ($neverRun.Count -gt 0) {
        Write-Info "Never run: $($neverRun -join ', ')"
        Write-Host ""
    }

    if ($failed.Count -eq 0) {
        Write-Ok "No failed workflows to retry. All passing."
        Write-Host ""
        exit 0
    }

    Write-Warn "$($failed.Count) workflow(s) to retry: $($failed -join ', ')"
    Write-Host ""

    # Delegate to Step5
    Write-Step "Re-running failed workflows via Step5-Run-Tests.ps1..."
    & "$PSScriptRoot\Step5-Run-Tests.ps1" `
        -ConfigPath     $ConfigPath `
        -TimeoutMinutes $TimeoutMinutes `
        -WorkflowNames  $failed

    exit $LASTEXITCODE
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
