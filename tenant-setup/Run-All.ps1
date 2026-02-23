<#
.SYNOPSIS
    Master script — runs all tenant setup and test steps in sequence.

.DESCRIPTION
    Chains Steps 1-7 plus validation and event-triggered tests:

      0.  [Optional] Publish-Action    - Build & push action code to a GitHub repo
      1.  Step1-Activate-Tenant        - Verify compliance workload is provisioned
      2.  Step2-Create-AppRegistration  - Azure AD app, permissions, test user
      3.  Step3-Create-DLPPolicy        - Create DLP policy (browser auth for IPPS)
      4.  Step4-Create-TestRepo         - Consumer GitHub repo with 9 test workflows
      5.  [Optional wait]               - DLP propagation delay (30-60 min)
      6.  Validate-Setup                - Smoke test auth, permissions, DLP, repo
      7.  Step5-Run-Tests               - Trigger 7 dispatch workflows and report
      8.  Step6-Run-PR-Test             - Create PR to trigger test-pr-diff.yml
      9.  Run-PushTest                  - Push to trigger test-push-diff.yml
      10. [Optional] Step7-Cleanup      - Tear down all resources

    ACTION SOURCE: The action code must be available to test. Three options:
      A) Already published    — provide -ActionRef "owner/repo@main"
      B) Publish now          — provide -PublishAction (builds, pushes to GitHub)
      C) Embed locally        — provide -LocalActionPath "d:\GithubActionPurview"
         Copies action.yml + dist/ into the consumer repo; workflows use 'uses: ./'

    Prerequisites (run once in Cloud Shell before this script):
      az login
      gh auth login
      Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser -Force

    FRESH TENANT: Run Step1-Activate-Tenant.ps1 separately and wait 24-72h for the
    compliance workload to provision before using this script with -SkipTenantActivation.

.PARAMETER TestRepoName
    Name for the consumer test GitHub repository (e.g. "purview-test").

.PARAMETER ActionRef
    Full action reference (e.g. "myorg/PurviewGithubActions@main").
    Not required when -LocalActionPath or -PublishAction is provided.

.PARAMETER LocalActionPath
    Path to the action source directory (must contain action.yml).
    Embeds the action directly in the consumer repo (uses: ./).
    No separate action repo needed. See Step4 help for details.

.PARAMETER PublishAction
    Build and publish the action to its own GitHub repo before creating
    the test repo. Requires Node.js 20+ for the build step.

.PARAMETER ActionRepoName
    Name for the action GitHub repository when using -PublishAction.
    Defaults to "PurviewGithubActions".

.PARAMETER ActionSourcePath
    Path to the action source for -PublishAction. Defaults to the parent
    of tenant-setup (i.e. the repo root).

.PARAMETER ClientSecret
    Azure AD client secret from Step 2. If omitted, you are prompted after Step 2.

.PARAMETER UserId
    Azure AD User Object ID. If omitted, the first E5 user is auto-selected.

.PARAMETER AdminUpn
    Compliance Admin UPN for DLP policy setup (pre-fills the IPPS connect prompt).

.PARAMETER PropagationWaitMinutes
    Minutes to wait for DLP policy propagation before running tests. Defaults to 35.

.PARAMETER SkipTenantActivation
    Skip Step 1 (tenant activation check). Use if already verified.

.PARAMETER SkipDlpSetup
    Skip Step 3 (DLP policy creation). Use if the policy already exists.

.PARAMETER SkipWait
    Skip the DLP propagation wait. Use if the policy was already propagated.

.PARAMETER SkipValidation
    Skip the Validate-Setup smoke test.

.PARAMETER SkipPrDiffTest
    Skip the PR diff test.

.PARAMETER SkipPushDiffTest
    Skip the push diff test.

.PARAMETER Cleanup
    Run Step7-Cleanup.ps1 at the end to tear down all resources.

.PARAMETER TimeoutMinutes
    Timeout per workflow run. Defaults to 15.

.EXAMPLE
    # Action already published to a repo
    .\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main"

    # Build & publish the action, then test
    .\Run-All.ps1 -TestRepoName "purview-test" -PublishAction

    # Embed action locally (no separate repo needed)
    .\Run-All.ps1 -TestRepoName "purview-test" -LocalActionPath "d:\GithubActionPurview"

    # Policy already exists and propagated
    .\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main" -SkipDlpSetup -SkipWait

    # Full run with cleanup at the end
    .\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main" -Cleanup
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TestRepoName,

    [Parameter()]
    [string]$ActionRef,

    [Parameter()]
    [string]$LocalActionPath,

    [Parameter()]
    [switch]$PublishAction,

    [Parameter()]
    [string]$ActionRepoName = "PurviewGithubActions",

    [Parameter()]
    [string]$ActionSourcePath,

    [Parameter()]
    [string]$ClientSecret,

    [Parameter()]
    [string]$UserId,

    [Parameter()]
    [string]$AdminUpn,

    [Parameter()]
    [int]$PropagationWaitMinutes = 35,

    [Parameter()]
    [switch]$SkipTenantActivation,

    [Parameter()]
    [switch]$SkipDlpSetup,

    [Parameter()]
    [switch]$SkipWait,

    [Parameter()]
    [switch]$SkipValidation,

    [Parameter()]
    [switch]$SkipPrDiffTest,

    [Parameter()]
    [switch]$SkipPushDiffTest,

    [Parameter()]
    [switch]$Cleanup,

    [Parameter()]
    [int]$TimeoutMinutes = 15
)

$ErrorActionPreference = 'Stop'
$ScriptDir  = $PSScriptRoot
$ConfigPath = "$ScriptDir\config.json"

$TotalSteps = 10

function Write-Banner { param([string]$Title)
    Write-Host ""
    Write-Host "════════════════════════════════════════" -ForegroundColor Magenta
    Write-Host "  $Title" -ForegroundColor Magenta
    Write-Host "════════════════════════════════════════" -ForegroundColor Magenta
    Write-Host ""
}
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
# Validate action source mode
# ─────────────────────────────────────────────
if (-not $ActionRef -and -not $LocalActionPath -and -not $PublishAction) {
    Write-Host ""
    Write-Fail "No action source specified. Provide one of:"
    Write-Host ""
    Write-Host "  A) -ActionRef `"owner/PurviewGithubActions@main`"" -ForegroundColor White
    Write-Host "     Use a published action repo (requires the action to already be on GitHub)." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  B) -PublishAction" -ForegroundColor White
    Write-Host "     Build and push the action code to a new GitHub repo, then use it." -ForegroundColor DarkGray
    Write-Host "     Requires Node.js 20+. Optionally add -ActionRepoName `"MyAction`"." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  C) -LocalActionPath `"d:\GithubActionPurview`"" -ForegroundColor White
    Write-Host "     Embed the action directly in the consumer test repo (uses: ./)." -ForegroundColor DarkGray
    Write-Host "     No separate action repo needed. Requires dist/index.js (or Node.js to build)." -ForegroundColor DarkGray
    Write-Host ""
    exit 1
}

# ─────────────────────────────────────────────
# STEP 0 (optional): Publish Action
# ─────────────────────────────────────────────
if ($PublishAction) {
    Invoke-Step "Step 0: Publish Action to GitHub" {
        $pubArgs = @('-ActionRepoName', $ActionRepoName, '-ConfigPath', $ConfigPath)
        if ($ActionSourcePath) { $pubArgs += '-ActionSourcePath', $ActionSourcePath }
        & "$ScriptDir\Publish-Action.ps1" @pubArgs

        # Read the ActionRef back from config.json
        if (Test-Path $ConfigPath) {
            $cfg = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
            if ($cfg.actionRef) { $ActionRef = $cfg.actionRef }
        }
        if (-not $ActionRef) { throw "Publish-Action.ps1 did not write actionRef to config.json." }
        Write-Ok "ActionRef: $ActionRef"
    }
}

# ─────────────────────────────────────────────
# STEP 1: Tenant Activation
# ─────────────────────────────────────────────
if (-not $SkipTenantActivation) {
    Invoke-Step "Step 1/$TotalSteps`: Tenant Activation Check" {
        & "$ScriptDir\Step1-Activate-Tenant.ps1" $(if ($AdminUpn) { @('-AdminUpn', $AdminUpn) } else { @() })
    }
}
else {
    Write-Info "Step 1/$TotalSteps`: Skipped (tenant activation check)."
}

# ─────────────────────────────────────────────
# STEP 2: Azure AD App Registration
# ─────────────────────────────────────────────
Invoke-Step "Step 2/$TotalSteps`: Azure AD App Registration" {
    $args = @('-ConfigPath', $ConfigPath)
    if ($UserId) { $args += '-UserId', $UserId }
    & "$ScriptDir\Step2-Create-AppRegistration.ps1" @args
    if (-not (Test-Path $ConfigPath)) { throw "config.json not created." }
}

# Prompt for client secret if not provided
if (-not $ClientSecret) {
    Write-Host ""
    Write-Warn "The client secret was printed above. Copy it now — it cannot be retrieved again."
    Write-Host ""
    $secureSecret = Read-Host "Paste the client secret to continue" -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
    try { $ClientSecret = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# ─────────────────────────────────────────────
# STEP 3: DLP Policy
# ─────────────────────────────────────────────
if (-not $SkipDlpSetup) {
    Invoke-Step "Step 3/$TotalSteps`: DLP Policy Setup" {
        $args = @('-ConfigPath', $ConfigPath)
        if ($AdminUpn) { $args += '-AdminUpn', $AdminUpn }
        & "$ScriptDir\Step3-Create-DLPPolicy.ps1" @args
    }
}
else {
    Write-Info "Step 3/$TotalSteps`: Skipped (DLP policy already configured)."
}

# ─────────────────────────────────────────────
# STEP 4: Consumer Test Repo
# ─────────────────────────────────────────────
Invoke-Step "Step 4/$TotalSteps`: Create Consumer Test Repo" {
    $step4Args = @('-TestRepoName', $TestRepoName, '-ClientSecret', $ClientSecret, '-ConfigPath', $ConfigPath)
    if ($LocalActionPath) {
        $step4Args += '-LocalActionPath', $LocalActionPath
        if ($ActionRef -and $ActionRef -ne './') { $step4Args += '-ActionRef', $ActionRef }
    }
    elseif ($ActionRef) {
        $step4Args += '-ActionRef', $ActionRef
    }
    & "$ScriptDir\Step4-Create-TestRepo.ps1" @step4Args
}

# ─────────────────────────────────────────────
# STEP 5: Wait for DLP propagation
# ─────────────────────────────────────────────
if (-not $SkipWait) {
    Write-Banner "Step 5/$TotalSteps`: Waiting ${PropagationWaitMinutes} min for DLP Propagation"
    Write-Info "DLP policies take 30-60 minutes to propagate."
    Write-Info "Start:  $(Get-Date -Format 'HH:mm:ss')"
    Write-Info "Resume: $((Get-Date).AddMinutes($PropagationWaitMinutes).ToString('HH:mm:ss'))"
    Write-Host ""
    $deadline = (Get-Date).AddMinutes($PropagationWaitMinutes)
    while ((Get-Date) -lt $deadline) {
        $rem = [math]::Ceiling(($deadline - (Get-Date)).TotalMinutes)
        Write-Host "`r  Waiting... $rem minute(s) remaining   " -NoNewline
        Start-Sleep -Seconds 60
    }
    Write-Host ""
    Write-Ok "Propagation wait complete."
}
else {
    Write-Info "Step 5/$TotalSteps`: Skipped (propagation wait)."
}

# ─────────────────────────────────────────────
# STEP 6: Validate Setup
# ─────────────────────────────────────────────
if (-not $SkipValidation) {
    Invoke-Step "Step 6/$TotalSteps`: Validate Setup" {
        & "$ScriptDir\Validate-Setup.ps1" `
            -ConfigPath   $ConfigPath `
            -ClientSecret $ClientSecret
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Validation reported failures. Tests may not pass."
        }
    }
}
else {
    Write-Info "Step 6/$TotalSteps`: Skipped (validation)."
}

# ─────────────────────────────────────────────
# STEP 7: Run dispatch tests
# ─────────────────────────────────────────────
Invoke-Step "Step 7/$TotalSteps`: Run E2E Test Workflows" {
    & "$ScriptDir\Step5-Run-Tests.ps1" `
        -ConfigPath     $ConfigPath `
        -TimeoutMinutes $TimeoutMinutes
    if ($LASTEXITCODE -ne 0) { throw "One or more test workflows failed." }
}

# ─────────────────────────────────────────────
# STEP 8: PR diff test
# ─────────────────────────────────────────────
if (-not $SkipPrDiffTest) {
    Invoke-Step "Step 8/$TotalSteps`: PR Diff Test" {
        & "$ScriptDir\Step6-Run-PR-Test.ps1" `
            -ConfigPath     $ConfigPath `
            -TimeoutMinutes $TimeoutMinutes
    }
}
else {
    Write-Info "Step 8/$TotalSteps`: Skipped (PR diff test). Run .\Step6-Run-PR-Test.ps1 manually."
}

# ─────────────────────────────────────────────
# STEP 9: Push diff test
# ─────────────────────────────────────────────
if (-not $SkipPushDiffTest) {
    Invoke-Step "Step 9/$TotalSteps`: Push Diff Test" {
        & "$ScriptDir\Run-PushTest.ps1" `
            -ConfigPath     $ConfigPath `
            -TimeoutMinutes $TimeoutMinutes
    }
}
else {
    Write-Info "Step 9/$TotalSteps`: Skipped (push diff test). Run .\Run-PushTest.ps1 manually."
}

# ─────────────────────────────────────────────
# STEP 10: Optional cleanup
# ─────────────────────────────────────────────
if ($Cleanup) {
    Invoke-Step "Step 10/$TotalSteps`: Cleanup" {
        & "$ScriptDir\Step7-Cleanup.ps1" `
            -ConfigPath $ConfigPath `
            -DeleteRepo -DeleteApp -Force `
            $(if ($AdminUpn) { @('-AdminUpn', $AdminUpn) } else { @() })
    }
}
else {
    Write-Info "Step 10/$TotalSteps`: Skipped (cleanup). Run .\Step7-Cleanup.ps1 manually when done."
}

# ─────────────────────────────────────────────
# Done
# ─────────────────────────────────────────────
Write-Banner "All Steps Complete"
if (Test-Path $ConfigPath) {
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    Write-Ok "Test repo: https://github.com/$($config.consumerRepo)"
}
Write-Host ""
Write-Host "  Correlation IDs are in each workflow run's Job Summary." -ForegroundColor White
Write-Host ""
Write-Host "  Utility scripts:" -ForegroundColor White
Write-Host "    .\Retry-FailedTests.ps1   — re-run only failed workflows" -ForegroundColor White
Write-Host "    .\Diagnose.ps1            — collect diagnostic information" -ForegroundColor White
Write-Host "    .\Rotate-ClientSecret.ps1 — rotate the client secret" -ForegroundColor White
Write-Host "    .\Step7-Cleanup.ps1       — tear down all resources" -ForegroundColor White
Write-Host ""
