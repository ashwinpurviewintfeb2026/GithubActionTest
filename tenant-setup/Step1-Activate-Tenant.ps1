<#
.SYNOPSIS
    Verifies that a fresh M365 E5 tenant is ready for Purview DLP testing.

.DESCRIPTION
    New M365 E5 tenants require a one-time activation before DLP APIs and PowerShell
    cmdlets work. This script checks readiness and guides through any missing steps.

    Required steps for a fresh tenant:
      1. Global Admin visits https://purview.microsoft.com and accepts first-run terms
      2. Wait 24-72 hours for the compliance workload to provision
      3. ExchangeOnlineManagement module must be installed

    LICENSING NOTE:
      Standard M365 E5 includes AIP P2 and basic DLP.
      The Graph API /dataSecurityAndGovernance/processContent (called by the GitHub Action)
      may additionally require the M365 E5 Compliance add-on. If you receive 403 errors
      from the action, verify your tenant has:
        - Microsoft 365 E5 Compliance, OR
        - Microsoft Purview Information Protection and Governance

.PARAMETER AdminUpn
    UPN of the Global Admin account (e.g. admin@contoso.onmicrosoft.com).

.EXAMPLE
    .\Step1-Activate-Tenant.ps1
    .\Step1-Activate-Tenant.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$AdminUpn
)

$ErrorActionPreference = 'Stop'

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

Write-Host ""
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host " Step 1: Verify Tenant Activation for Purview DLP" -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host ""

# ---- Licensing note ----
Write-Host "  LICENSING REQUIREMENTS" -ForegroundColor Yellow
Write-Host "  ─────────────────────────────────────────────────────" -ForegroundColor DarkGray
Write-Host "  Required:    M365 E5 (includes AIP P2 + DLP)" -ForegroundColor White
Write-Host "  Recommended: M365 E5 Compliance add-on" -ForegroundColor Yellow
Write-Host ""
Write-Host "  The Graph API /dataSecurityAndGovernance/processContent" -ForegroundColor White
Write-Host "  may return 403 without the E5 Compliance add-on." -ForegroundColor White
Write-Host "  If tests fail with 403, add one of:" -ForegroundColor White
Write-Host "    - Microsoft 365 E5 Compliance" -ForegroundColor White
Write-Host "    - Microsoft Purview Information Protection and Governance" -ForegroundColor White
Write-Host ""

# ---- Check az CLI ----
Write-Step "Checking az CLI authentication..."
$account = az account show --output json 2>$null | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $account) {
    Write-Fail "Not authenticated to Azure. Run 'az login' first."
    exit 1
}
Write-Ok "Authenticated — Tenant: $($account.tenantId)"
Write-Host ""

# ---- First-run activation guidance ----
Write-Host "  COMPLIANCE PORTAL FIRST-RUN ACTIVATION" -ForegroundColor Yellow
Write-Host "  ─────────────────────────────────────────────────────" -ForegroundColor DarkGray
Write-Info "For new tenants, a Global Admin must visit the compliance portal once"
Write-Info "to accept data handling terms before DLP APIs and PowerShell work."
Write-Host ""
Write-Host "  ACTION: Open https://purview.microsoft.com in a browser" -ForegroundColor White
Write-Host "          Sign in as Global Admin and complete the first-run experience." -ForegroundColor White
Write-Host ""

$confirmed = Read-Host "Has a Global Admin already visited purview.microsoft.com? (Y/n)"
if ($confirmed -eq 'n') {
    Write-Host ""
    Write-Warn "Please complete the activation, then wait 24-72 hours and re-run this script."
    exit 0
}
Write-Host ""

# ---- Install ExchangeOnlineManagement ----
Write-Step "Checking ExchangeOnlineManagement module..."
$mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
if (-not $mod) {
    Write-Warn "ExchangeOnlineManagement is not installed. Installing now..."
    Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
    Write-Ok "ExchangeOnlineManagement installed."
}
else {
    $ver = ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version
    Write-Ok "ExchangeOnlineManagement v$ver"
}
Write-Host ""

# ---- Verify IPPS / compliance workload ----
Write-Step "Verifying compliance workload provisioning (IPPS connection)..."
Write-Warn "A browser window will open. Sign in with your Global Admin account."
Write-Host ""

$provisioned = $false
try {
    Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
    # Workaround: EOM v3.x has a bug where Connect-IPPSSession internally defaults
    # LogLevel to null, which fails its own [ValidateNotNullOrEmpty()] check.
    # Setting $PSDefaultParameterValues supplies a valid default before binding runs.
    if (-not $PSDefaultParameterValues) { $PSDefaultParameterValues = @{} }
    $PSDefaultParameterValues['Connect-IPPSSession:LogLevel'] = 'Default'
    if ($AdminUpn) {
        Connect-IPPSSession -UserPrincipalName $AdminUpn -ErrorAction Stop
    }
    else {
        Connect-IPPSSession -ErrorAction Stop
    }
    $policies = Get-DlpCompliancePolicy -ErrorAction Stop
    Write-Ok "Compliance workload is operational."
    Write-Ok "Existing DLP policies: $($policies.Count)"
    $provisioned = $true
}
catch {
    $msg = $_.Exception.Message
    if ($msg -match 'provisioned|onboard|not available') {
        Write-Fail "Compliance workload not yet provisioned."
        Write-Warn "Wait 24-72 hours after first visiting purview.microsoft.com, then retry."
    }
    else {
        Write-Fail "Connection error: $msg"
    }
}

Write-Host ""
Write-Host "  RESULT" -ForegroundColor Cyan
Write-Host "  ─────────────────────────────────────────────────────" -ForegroundColor DarkGray
if ($provisioned) {
    Write-Ok "Tenant is ready. Proceed to Step 2."
    Write-Host ""
    Write-Host "  Next: .\Step2-Create-AppRegistration.ps1" -ForegroundColor Cyan
}
else {
    Write-Warn "Tenant is not yet ready."
    Write-Host ""
    Write-Host "  Checklist:" -ForegroundColor White
    Write-Host "    [ ] Visit https://purview.microsoft.com as Global Admin" -ForegroundColor White
    Write-Host "    [ ] Accept first-run terms" -ForegroundColor White
    Write-Host "    [ ] Wait 24-72 hours for provisioning" -ForegroundColor White
    Write-Host "    [ ] Re-run this script to verify" -ForegroundColor White
}
Write-Host ""
