<#
.SYNOPSIS
    Triggers all 7 dispatch-based test workflows and reports results.

.DESCRIPTION
    Runs the 7 workflow_dispatch test workflows via 'gh workflow run', polls each run
    until completion, and prints a pass/fail summary table.

    The test-pr-diff.yml and test-push-diff.yml workflows are triggered by
    pull_request/push events and must be run separately via Step6-Run-PR-Test.ps1
    and Run-PushTest.ps1 respectively.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER TimeoutMinutes
    Maximum wait per workflow. Defaults to 15.

.PARAMETER WorkflowNames
    Specific workflows to run. Defaults to all 7 dispatch workflows.

.EXAMPLE
    .\Step5-Run-Tests.ps1
    .\Step5-Run-Tests.ps1 -WorkflowNames @("test-allowed.yml", "test-audit-only.yml")
    .\Step5-Run-Tests.ps1 -TimeoutMinutes 25
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [int]$TimeoutMinutes = 15,

    [Parameter()]
    [string[]]$WorkflowNames
)

$ErrorActionPreference = 'Stop'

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
    'test-fail-on-block.yml',
    'test-file-scan.yml'
)

function Invoke-WorkflowRun {
    param([string]$Repo, [string]$WorkflowFile, [int]$Timeout)

    $result = @{
        WorkflowFile = $WorkflowFile
        RunId        = $null
        Status       = 'unknown'
        Conclusion   = 'unknown'
        Duration     = ''
        Error        = $null
    }

    try {
        Write-Info "  Triggering $WorkflowFile..."
        gh workflow run $WorkflowFile --repo $Repo --ref main 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to trigger workflow." }

        # Wait for the run to appear
        $runId = $null
        for ($retry = 0; $retry -lt 10; $retry++) {
            Start-Sleep -Seconds 3
            $runJson = gh run list --repo $Repo --workflow $WorkflowFile --limit 1 --json databaseId,status,createdAt 2>$null
            if ($LASTEXITCODE -eq 0 -and $runJson) {
                $runs = $runJson | ConvertFrom-Json
                if ($runs -and $runs.Count -gt 0) { $runId = $runs[0].databaseId; break }
            }
        }
        if (-not $runId) { throw "Run not found after triggering." }

        $result.RunId = $runId
        Write-Info "  Run $runId — polling..."

        $deadline   = (Get-Date).AddMinutes($Timeout)
        $startTime  = Get-Date
        while ((Get-Date) -lt $deadline) {
            $statusJson = gh run view $runId --repo $Repo --json status,conclusion 2>$null
            if ($LASTEXITCODE -eq 0 -and $statusJson) {
                $s = $statusJson | ConvertFrom-Json
                if ($s.status -eq 'completed') {
                    $result.Status     = $s.status
                    $result.Conclusion = $s.conclusion
                    $result.Duration   = "$([math]::Round(((Get-Date) - $startTime).TotalSeconds))s"
                    break
                }
            }
            Start-Sleep -Seconds 10
        }
        if ($result.Status -ne 'completed') {
            $result.Status = 'timed_out'; $result.Conclusion = 'timed_out'
            $result.Duration = "${Timeout}m (timeout)"
        }
    }
    catch {
        $result.Status = 'error'; $result.Conclusion = 'error'
        $result.Error  = $_.Exception.Message
    }
    return $result
}

# ── Main ─────────────────────────────────────────────────────────────────────

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 5: Run E2E Test Workflows" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Test-Path $ConfigPath)) {
        throw "config.json not found at $ConfigPath."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    $repo = if ($config.consumerRepo) { $config.consumerRepo } else { $null }
    if (-not $repo) { throw "consumerRepo not set in config. Run Step4-Create-TestRepo.ps1 first." }
    Write-Ok "Testing repo: $repo"

    if ($config.policyName) {
        Write-Warn "DLP policy '$($config.policyName)' is configured."
        Write-Warn "Ensure it has been propagating for at least 30 minutes before running blocked/fail-on-block tests."
    }
    Write-Host ""

    $workflows = if ($WorkflowNames) { $WorkflowNames } else { $DefaultWorkflows }
    Write-Info "Running $($workflows.Count) workflow(s) with ${TimeoutMinutes}min timeout each..."
    Write-Host ""

    $results = @()
    foreach ($wf in $workflows) {
        Write-Step "Running: $wf"
        $result = Invoke-WorkflowRun -Repo $repo -WorkflowFile $wf -Timeout $TimeoutMinutes
        $results += $result

        $passed = $result.Conclusion -eq 'success'
        if ($passed)              { Write-Ok   "  $wf -> $($result.Conclusion) ($($result.Duration))" }
        elseif ($result.Error)    { Write-Fail "  $wf -> ERROR: $($result.Error)" }
        else                      { Write-Fail "  $wf -> $($result.Conclusion) ($($result.Duration))" }
        Write-Host ""
    }

    # Summary table
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Results Summary" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $tableRows = $results | ForEach-Object {
        [PSCustomObject]@{
            Workflow   = $_.WorkflowFile
            RunId      = if ($_.RunId) { $_.RunId } else { 'N/A' }
            Conclusion = $_.Conclusion
            Result     = if ($_.Conclusion -eq 'success') { 'PASS' } else { 'FAIL' }
            Duration   = $_.Duration
        }
    }
    $tableRows | Format-Table -AutoSize

    $passCount = ($results | Where-Object { $_.Conclusion -eq 'success' }).Count
    $total = $results.Count

    if ($passCount -eq $total) {
        Write-Ok "All tests passed: $passCount/$total"
    }
    else {
        Write-Fail "Passed: $passCount/$total"
        Write-Host ""
        $results | Where-Object { $_.Conclusion -ne 'success' -and $_.RunId } | ForEach-Object {
            Write-Info "  View logs: gh run view $($_.RunId) --repo $repo --log"
        }
    }

    Write-Host ""
    Write-Info "Run Step6-Run-PR-Test.ps1 and Run-PushTest.ps1 for event-triggered workflow tests."
    Write-Host ""
    exit $(if ($passCount -eq $total) { 0 } else { 1 })
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
