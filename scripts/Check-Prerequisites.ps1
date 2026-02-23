<#
.SYNOPSIS
    Checks that all required tools are installed and authenticated for Purview Action testing.

.DESCRIPTION
    Verifies: az CLI, gh CLI, Node.js 20+, git, and optional ExchangeOnlineManagement module.
    Reports a status table and returns exit code 0 if all required items are ready.

.EXAMPLE
    .\Check-Prerequisites.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# --- Check functions ---

function Test-CommandExists {
    param([string]$Command)
    $null -ne (Get-Command -Name $Command -ErrorAction SilentlyContinue)
}

function Test-AzCli {
    Write-Step "Checking Azure CLI (az)..."
    if (-not (Test-CommandExists 'az')) {
        Write-Fail "az CLI not found."
        Write-Info "  Install from: https://aka.ms/installazurecliwindows"
        return @{ Status = 'Missing'; Details = 'Not installed' }
    }
    $version = (az version --output json 2>$null | ConvertFrom-Json).'azure-cli'
    Write-Ok "az CLI v$version"
    return @{ Status = 'Installed'; Details = "v$version" }
}

function Test-AzCliAuth {
    Write-Step "Checking az CLI authentication..."
    try {
        $account = az account show --output json 2>$null | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or -not $account) { throw "Not authenticated" }
        $tenant = $account.tenantId
        $sub = $account.name
        Write-Ok "Authenticated - Tenant: $tenant, Subscription: $sub"
        return @{ Status = 'Authenticated'; Details = "Tenant: $tenant" }
    }
    catch {
        Write-Fail "az CLI not authenticated."
        Write-Info "  Run: az login"
        return @{ Status = 'Not authenticated'; Details = 'Run: az login' }
    }
}

function Test-GhCli {
    Write-Step "Checking GitHub CLI (gh)..."
    if (-not (Test-CommandExists 'gh')) {
        Write-Fail "gh CLI not found."
        Write-Info "  Install from: https://cli.github.com"
        return @{ Status = 'Missing'; Details = 'Not installed' }
    }
    $version = (gh --version 2>$null | Select-Object -First 1) -replace 'gh version ', '' -replace ' .*', ''
    Write-Ok "gh CLI v$version"
    return @{ Status = 'Installed'; Details = "v$version" }
}

function Test-GhCliAuth {
    Write-Step "Checking gh CLI authentication..."
    $output = gh auth status 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "gh CLI not authenticated."
        Write-Info "  Run: gh auth login"
        return @{ Status = 'Not authenticated'; Details = 'Run: gh auth login' }
    }
    $user = gh api user --jq '.login' 2>$null
    Write-Ok "Authenticated as: $user"
    return @{ Status = 'Authenticated'; Details = "User: $user" }
}

function Test-NodeJs {
    Write-Step "Checking Node.js..."
    if (-not (Test-CommandExists 'node')) {
        Write-Fail "Node.js not found."
        Write-Info "  Install Node.js 20+ from: https://nodejs.org"
        return @{ Status = 'Missing'; Details = 'Not installed' }
    }
    $version = (node --version 2>$null).TrimStart('v')
    $major = [int]($version.Split('.')[0])
    if ($major -lt 20) {
        Write-Warn "Node.js v$version found, but v20+ is required."
        return @{ Status = 'Outdated'; Details = "v$version (need 20+)" }
    }
    Write-Ok "Node.js v$version"
    return @{ Status = 'Installed'; Details = "v$version" }
}

function Test-Git {
    Write-Step "Checking Git..."
    if (-not (Test-CommandExists 'git')) {
        Write-Fail "Git not found."
        Write-Info "  Install from: https://git-scm.com"
        return @{ Status = 'Missing'; Details = 'Not installed' }
    }
    $version = (git --version 2>$null) -replace 'git version ', ''
    Write-Ok "Git $version"
    return @{ Status = 'Installed'; Details = $version }
}

function Test-ExchangeOnlineModule {
    Write-Step "Checking ExchangeOnlineManagement module (needed for DLP policy setup)..."
    $mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
    if (-not $mod) {
        Write-Warn "ExchangeOnlineManagement not installed (needed for Setup-DLPPolicy.ps1)."
        Write-Info "  Install with: Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser"
        return @{ Status = 'Missing (optional)'; Details = 'Install-Module ExchangeOnlineManagement' }
    }
    $version = ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version.ToString()
    Write-Ok "ExchangeOnlineManagement v$version"
    return @{ Status = 'Installed'; Details = "v$version" }
}

function Test-LicensingNote {
    Write-Step "Checking licensing note for Purview DLP API..."
    Write-Warn "LICENSING: The Graph API /dataSecurityAndGovernance/processContent may require"
    Write-Warn "           M365 E5 Compliance (add-on) in addition to standard M365 E5."
    Write-Warn "           If the GitHub Action returns 403, verify your tenant has:"
    Write-Warn "             - M365 E5 Compliance, OR"
    Write-Warn "             - Microsoft Purview Information Protection and Governance"
    Write-Info "  See: .\Setup-TenantActivation.ps1 for fresh tenant activation steps."
    return @{ Status = 'See notes'; Details = 'E5 Compliance add-on may be required' }
}

# --- Main ---

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host " Purview Action - Prerequisites Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$results = [ordered]@{
    'Azure CLI (az)'           = Test-AzCli
    'az CLI Auth'              = Test-AzCliAuth
    'GitHub CLI (gh)'          = Test-GhCli
    'gh CLI Auth'              = Test-GhCliAuth
    'Node.js 20+'              = Test-NodeJs
    'Git'                      = Test-Git
    'ExchangeOnlineManagement' = Test-ExchangeOnlineModule
    'E5 Compliance Licensing'  = Test-LicensingNote
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host " Summary" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$tableRows = foreach ($key in $results.Keys) {
    [PSCustomObject]@{
        Prerequisite = $key
        Status       = $results[$key].Status
        Details      = $results[$key].Details
    }
}
$tableRows | Format-Table -AutoSize

# Check required items
$requiredKeys = @('Azure CLI (az)', 'az CLI Auth', 'GitHub CLI (gh)', 'gh CLI Auth', 'Node.js 20+', 'Git')
# Note: ExchangeOnlineManagement and E5 Compliance Licensing are warnings, not hard failures
$allReady = $true
foreach ($key in $requiredKeys) {
    $status = $results[$key].Status
    if ($status -notin @('Installed', 'Authenticated')) {
        $allReady = $false
    }
}

Write-Host ""
if ($allReady) {
    Write-Ok "All required prerequisites are ready. You can proceed with setup."
    exit 0
}
else {
    Write-Fail "Some required prerequisites are missing. Fix the items above before proceeding."
    exit 1
}
