<#
.SYNOPSIS
    Master end-to-end automation script for Purview GitHub Action testing.

.DESCRIPTION
    Chains all setup and test steps in the correct order with minimal interactive prompts:

      1. Check-Prerequisites    - Verify az, gh, node, git are installed and authenticated
      2. Setup-AzureApp         - Create app registration, permissions, admin consent, find user
      3. Setup-ActionRepo       - Build and push action code to GitHub (skippable)
      4. Setup-GitHubLocal      - Create consumer test repo (action embedded locally)
      5. Setup-DLPPolicy        - Create DLP policy via Compliance PS (requires browser auth once)
      6. [Wait]                 - Wait for DLP policy propagation (configurable, skippable)
      7. Run-Tests              - Trigger 6 dispatch-based test workflows and report results
      8. Create-TestPR          - Create a PR to trigger the test-pr-diff.yml workflow (skippable)

    FRESH TENANT NOTE:
      If this is a new M365 E5 tenant, run .\Setup-TenantActivation.ps1 BEFORE this script.
      Fresh tenants require a one-time compliance portal activation and 24-72 hour provisioning
      delay before DLP cmdlets and Graph API endpoints work.

    Step 2 is fully automated via -NonInteractive.
    Step 5 requires one browser auth for Connect-IPPSSession (Compliance Admin).
    Use -SkipDlpSetup if the policy already exists.
    Use -SkipWait if the policy was already propagated.
    Use -SkipPrDiffTest to skip step 8.

.PARAMETER TestRepoName
    Name for the consumer test repository on GitHub.

.PARAMETER ClientSecret
    The Azure AD client secret created in step 2. If omitted, you will be prompted once
    after Setup-AzureApp completes (the secret is printed to the console at that point).

.PARAMETER UserId
    Azure AD User Object ID to use for testing. If omitted, the first E5-licensed user
    found in the tenant is used automatically.

.PARAMETER TenantId
    Azure AD Tenant ID. Auto-detected from 'az account' if omitted.

.PARAMETER ActionRepoName
    Name of the GitHub repo that holds the action code. Defaults to PurviewGithubActions.

.PARAMETER PropagationWaitMinutes
    Minutes to wait for DLP policy to propagate before running tests. Defaults to 35.

.PARAMETER SkipDlpSetup
    Skip the DLP policy setup step (step 5). Use this if the policy already exists.

.PARAMETER SkipWait
    Skip the DLP propagation wait (step 6). Use this if the policy was already propagated.

.PARAMETER SkipActionRepo
    Skip building and pushing the action repo (step 3). Use this if the action repo
    already exists and is up to date.

.PARAMETER SkipPrDiffTest
    Skip the PR diff test step (step 8). The test-pr-diff.yml workflow is triggered by
    pull_request events and requires creating an actual PR.

.PARAMETER AdminUpn
    UPN of the Compliance Admin account for Setup-DLPPolicy.ps1 (e.g. admin@tenant.com).
    If omitted, Connect-IPPSSession will prompt interactively.

.PARAMETER TimeoutMinutes
    Timeout per workflow run when monitoring tests. Defaults to 15.

.EXAMPLE
    # Fully automated run (policy already exists)
    .\Run-All.ps1 -TestRepoName "purview-e2e-test" -SkipDlpSetup -SkipWait

    # Full run with DLP setup (requires Compliance Admin browser auth for step 5)
    .\Run-All.ps1 -TestRepoName "purview-e2e-test"

    # Provide all values upfront for a CI pipeline
    .\Run-All.ps1 -TestRepoName "purview-e2e-test" `
                  -ClientSecret $env:AZURE_CLIENT_SECRET `
                  -UserId $env:PURVIEW_USER_ID `
                  -SkipDlpSetup -SkipWait -SkipPrDiffTest
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TestRepoName,

    [Parameter()]
    [string]$ClientSecret,

    [Parameter()]
    [string]$UserId,

    [Parameter()]
    [string]$TenantId,

    [Parameter()]
    [string]$ActionRepoName = "PurviewGithubActions",

    [Parameter()]
    [int]$PropagationWaitMinutes = 35,

    [Parameter()]
    [switch]$SkipDlpSetup,

    [Parameter()]
    [switch]$SkipWait,

    [Parameter()]
    [switch]$SkipActionRepo,

    [Parameter()]
    [switch]$SkipPrDiffTest,

    [Parameter()]
    [string]$AdminUpn,

    [Parameter()]
    [int]$TimeoutMinutes = 15
)

$ErrorActionPreference = 'Stop'
$ScriptDir = $PSScriptRoot
$ConfigPath = "$ScriptDir\config.json"

# --- Logging helpers ---
function Write-Banner { param([string]$Title)
    Write-Host ""
    Write-Host "════════════════════════════════════════" -ForegroundColor Magenta
    Write-Host "  $Title" -ForegroundColor Magenta
    Write-Host "════════════════════════════════════════" -ForegroundColor Magenta
    Write-Host ""
}
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

function Invoke-Step {
    param([string]$Name, [scriptblock]$Block)
    Write-Banner $Name
    try {
        & $Block
        Write-Ok "$Name completed."
    }
    catch {
        Write-Fail "$Name FAILED: $($_.Exception.Message)"
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
        throw
    }
}

# ─────────────────────────────────────────────
# STEP 1: Prerequisites
# ─────────────────────────────────────────────
Invoke-Step "Step 1/8: Check Prerequisites" {
    & "$ScriptDir\Check-Prerequisites.ps1"
    if ($LASTEXITCODE -ne 0) { throw "Prerequisites check failed." }
}

# ─────────────────────────────────────────────
# STEP 2: Azure App Registration
# ─────────────────────────────────────────────
Invoke-Step "Step 2/8: Azure AD App Registration" {
    $azArgs = @(
        '-NonInteractive'
        '-ConfigPath', $ConfigPath
    )
    if ($TenantId) { $azArgs += '-TenantId', $TenantId }
    if ($UserId)   { $azArgs += '-UserId', $UserId }

    & "$ScriptDir\Setup-AzureApp.ps1" @azArgs

    if (-not (Test-Path $ConfigPath)) {
        throw "config.json not created by Setup-AzureApp.ps1"
    }
}

# Prompt for client secret if not already provided
if (-not $ClientSecret) {
    Write-Host ""
    Write-Warn "The client secret was printed above. Copy it now — it cannot be retrieved again."
    Write-Host ""
    $secureSecret = Read-Host "Paste the client secret to continue" -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
    try {
        $ClientSecret = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    }
    finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

# ─────────────────────────────────────────────
# STEP 3: Build and push action repo
# ─────────────────────────────────────────────
if (-not $SkipActionRepo) {
    Invoke-Step "Step 3/8: Build and Publish Action Repo" {
        & "$ScriptDir\Setup-ActionRepo.ps1" `
            -RepoName $ActionRepoName `
            -ConfigPath $ConfigPath
    }
}
else {
    Write-Info "Step 3/8: Skipped (action repo already published)."
}

# ─────────────────────────────────────────────
# STEP 4: Create consumer test repo
# ─────────────────────────────────────────────
Invoke-Step "Step 4/8: Create Consumer Test Repo" {
    & "$ScriptDir\Setup-GitHubLocal.ps1" `
        -TestRepoName $TestRepoName `
        -ClientSecret $ClientSecret `
        -ConfigPath $ConfigPath
}

# ─────────────────────────────────────────────
# STEP 5: DLP Policy
# ─────────────────────────────────────────────
if (-not $SkipDlpSetup) {
    Write-Banner "Step 5/8: DLP Policy Setup"
    Write-Warn "DLP policy creation requires browser authentication (Compliance Admin)."
    Write-Warn "A browser window will open when Setup-DLPPolicy.ps1 calls Connect-IPPSSession."
    Write-Host ""
    Write-Info "Running Setup-DLPPolicy.ps1 now..."
    Write-Host ""

    $dlpArgs = @('-ConfigPath', $ConfigPath)
    if ($AdminUpn) { $dlpArgs += '-AdminUpn', $AdminUpn }

    try {
        & "$ScriptDir\Setup-DLPPolicy.ps1" @dlpArgs
        Write-Ok "Step 5/8: DLP Policy Setup completed."
    }
    catch {
        Write-Fail "Step 5/8 FAILED: $($_.Exception.Message)"
        Write-Warn "If this is a fresh tenant, run .\Setup-TenantActivation.ps1 first."
        Write-Warn "Then re-run Run-All.ps1 with -SkipDlpSetup once the policy is created."
        throw
    }
}
else {
    Write-Info "Step 5/8: Skipped (DLP policy already configured)."
}

# ─────────────────────────────────────────────
# STEP 6: Wait for DLP propagation
# ─────────────────────────────────────────────
if (-not $SkipWait) {
    Write-Banner "Step 6/8: Waiting $PropagationWaitMinutes min for DLP Propagation"
    Write-Info "DLP policies take 30-60 minutes to propagate. Waiting $PropagationWaitMinutes minutes..."
    Write-Info "Start time: $(Get-Date -Format 'HH:mm:ss')"
    Write-Info "Resume at:  $((Get-Date).AddMinutes($PropagationWaitMinutes).ToString('HH:mm:ss'))"
    Write-Host ""

    $deadline = (Get-Date).AddMinutes($PropagationWaitMinutes)
    while ((Get-Date) -lt $deadline) {
        $remaining = [math]::Ceiling(($deadline - (Get-Date)).TotalMinutes)
        Write-Host "`r  Waiting... $remaining minute(s) remaining   " -NoNewline
        Start-Sleep -Seconds 60
    }
    Write-Host ""
    Write-Ok "Propagation wait complete."
}
else {
    Write-Info "Step 6/8: Skipped (propagation wait)."
}

# ─────────────────────────────────────────────
# STEP 7: Run dispatch-triggered tests
# ─────────────────────────────────────────────
Invoke-Step "Step 7/8: Run E2E Test Workflows (dispatch)" {
    & "$ScriptDir\Run-Tests.ps1" `
        -ConfigPath $ConfigPath `
        -TimeoutMinutes $TimeoutMinutes
    if ($LASTEXITCODE -ne 0) { throw "One or more test workflows failed." }
}

# ─────────────────────────────────────────────
# STEP 8: PR diff test
# ─────────────────────────────────────────────
if (-not $SkipPrDiffTest) {
    Invoke-Step "Step 8/8: PR Diff Test (test-pr-diff.yml)" {
        & "$ScriptDir\Create-TestPR.ps1" `
            -ConfigPath $ConfigPath `
            -TimeoutMinutes $TimeoutMinutes
    }
}
else {
    Write-Info "Step 8/8: Skipped (PR diff test)."
    Write-Info "  Run manually: .\Create-TestPR.ps1"
}

# ─────────────────────────────────────────────
# Final summary
# ─────────────────────────────────────────────
Write-Banner "Run-All Complete"
Write-Ok "All steps finished successfully."
Write-Host ""
$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
Write-Host "  Consumer repo: https://github.com/$($config.consumerRepo)" -ForegroundColor White
Write-Host "  Correlation IDs are in each workflow run's Job Summary." -ForegroundColor White
Write-Host ""
Write-Host "To clean up resources when done:" -ForegroundColor Cyan
Write-Host "  .\Cleanup.ps1 -DeleteApp -DeleteRepo -DeletePolicy" -ForegroundColor White
Write-Host ""
