<#
.SYNOPSIS
    Guides through fresh E5 tenant activation for Microsoft Purview DLP testing.

.DESCRIPTION
    New Microsoft 365 E5 tenants (including developer sandbox tenants) require several
    one-time activation steps before the Purview DLP APIs and PowerShell cmdlets work:

      1. Global Admin must visit and accept terms at https://purview.microsoft.com
      2. Compliance workloads must be provisioned (automatic, but takes 24-72 hours)
      3. ExchangeOnlineManagement module must be installed

    This script:
      - Checks the ExchangeOnlineManagement module
      - Attempts to connect to IPPS and verify the compliance workload is provisioned
      - Provides guidance on what to do if not yet provisioned

    LICENSING NOTE:
      Standard M365 E5 includes Azure Information Protection (AIP) P2 and basic DLP.
      However, the Purview Data Security GitHub Action calls the Graph API endpoint:
        https://graph.microsoft.com/v1.0/users/{id}/dataSecurityAndGovernance/...
      This endpoint may require the M365 E5 Compliance add-on license in addition to
      standard E5. If you receive 403 errors from the action, verify your tenant has
      either the "Microsoft 365 E5 Compliance" or "Microsoft Purview" license.

.PARAMETER AdminUpn
    UPN of the Global Admin account (e.g. admin@tenant.onmicrosoft.com).

.EXAMPLE
    .\Setup-TenantActivation.ps1
    .\Setup-TenantActivation.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$AdminUpn
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# --- Main ---

Write-Host ""
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Purview Action - Fresh E5 Tenant Activation Check" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""
Write-Info "This script checks whether your M365 E5 tenant is activated for Purview DLP."
Write-Host ""

# ---- Step 1: Licensing reminder ----
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Step 1: Licensing Requirements" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""
Write-Info "The Purview Data Security GitHub Action requires:"
Write-Host ""
Write-Host "  Required: M365 E5 (includes AIP P2 + basic DLP)" -ForegroundColor White
Write-Host "  Recommended: M365 E5 Compliance add-on" -ForegroundColor Yellow
Write-Host ""
Write-Warn "The Graph API endpoint /dataSecurityAndGovernance/processContent"
Write-Warn "may return 403 Forbidden on standard E5 without the Compliance add-on."
Write-Warn "If your test returns 403, verify your tenant has one of:"
Write-Host "  - Microsoft 365 E5 Compliance" -ForegroundColor White
Write-Host "  - Microsoft Purview Information Protection and Governance" -ForegroundColor White
Write-Host "  - Microsoft 365 E5 (full bundle)" -ForegroundColor White
Write-Host ""

# ---- Step 2: Compliance portal activation ----
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Step 2: Compliance Portal First-Run Activation" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""
Write-Info "For new tenants, the Purview compliance portal must be activated once by"
Write-Info "a Global Administrator before DLP APIs and PowerShell cmdlets work."
Write-Host ""
Write-Host "  ACTION REQUIRED:" -ForegroundColor Yellow
Write-Host "  1. Open https://purview.microsoft.com in a browser" -ForegroundColor White
Write-Host "  2. Sign in with a Global Admin account" -ForegroundColor White
Write-Host "  3. Accept the data handling and privacy terms when prompted" -ForegroundColor White
Write-Host "  4. Allow 24-72 hours for the compliance workload to fully provision" -ForegroundColor White
Write-Host ""
Write-Warn "Until this first-run activation is complete, Connect-IPPSSession and"
Write-Warn "New-DlpCompliancePolicy will fail with 'tenant not onboarded' errors."
Write-Host ""

$confirmed = Read-Host "Have you completed the compliance portal activation? (Y/n)"
if ($confirmed -eq 'n') {
    Write-Host ""
    Write-Warn "Please complete the activation at https://purview.microsoft.com"
    Write-Warn "then re-run this script to verify provisioning."
    Write-Host ""
    exit 0
}
Write-Host ""

# ---- Step 3: Check ExchangeOnlineManagement ----
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Step 3: ExchangeOnlineManagement Module" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""
Write-Step "Checking ExchangeOnlineManagement module..."
$mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
if (-not $mod) {
    Write-Warn "ExchangeOnlineManagement is not installed."
    Write-Info "Installing now for CurrentUser scope..."
    try {
        Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
        Write-Ok "ExchangeOnlineManagement installed."
    }
    catch {
        Write-Fail "Auto-install failed: $($_.Exception.Message)"
        Write-Info "Run manually: Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser"
        exit 1
    }
}
else {
    $version = ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version.ToString()
    Write-Ok "ExchangeOnlineManagement v$version is installed."
}
Write-Host ""

# ---- Step 4: Verify compliance workload is provisioned ----
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Step 4: Verify Compliance Workload Provisioning" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""
Write-Step "Connecting to Security & Compliance PowerShell to test provisioning..."
Write-Warn "A browser window will open. Sign in with your Global Admin account."
Write-Host ""

$provisioned = $false
try {
    Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
    if ($AdminUpn) {
        Connect-IPPSSession -UserPrincipalName $AdminUpn -ErrorAction Stop
    }
    else {
        Connect-IPPSSession -ErrorAction Stop
    }

    # Try a simple cmdlet to verify the compliance workload is available
    $policies = Get-DlpCompliancePolicy -ErrorAction Stop
    Write-Ok "Compliance PowerShell is operational."
    Write-Ok "Existing DLP policies: $($policies.Count)"
    $provisioned = $true
}
catch {
    $msg = $_.Exception.Message
    if ($msg -match 'provisioned|onboard|not available|tenant') {
        Write-Fail "Compliance workload is NOT YET provisioned."
        Write-Host ""
        Write-Warn "This is expected for fresh tenants. The workload typically takes"
        Write-Warn "24-72 hours to provision after the compliance portal is first visited."
        Write-Host ""
        Write-Info "Try again after 24-48 hours."
    }
    else {
        Write-Fail "Connection failed: $msg"
        Write-Warn "Check that the activation step was completed at https://purview.microsoft.com"
    }
}

Write-Host ""

# ---- Summary ----
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Summary" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""

if ($provisioned) {
    Write-Ok "Tenant is ready for DLP policy setup."
    Write-Host ""
    Write-Host "Next step: Run .\Setup-DLPPolicy.ps1 to create the test DLP policy." -ForegroundColor Cyan
}
else {
    Write-Warn "Tenant compliance workload is not yet ready."
    Write-Host ""
    Write-Host "Checklist:" -ForegroundColor White
    Write-Host "  [ ] Visit https://purview.microsoft.com as Global Admin" -ForegroundColor White
    Write-Host "  [ ] Accept terms and complete first-run experience" -ForegroundColor White
    Write-Host "  [ ] Wait 24-72 hours for provisioning" -ForegroundColor White
    Write-Host "  [ ] Re-run this script to verify" -ForegroundColor White
    Write-Host ""
}
