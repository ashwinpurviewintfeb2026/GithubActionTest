<#
.SYNOPSIS
    Creates a DLP policy for Purview GitHub Action testing.

.DESCRIPTION
    Connects to Security & Compliance PowerShell and creates:
      - A DLP policy covering Exchange + Third-party apps (All)
      - A rule that blocks credit card numbers

    The only interactive step is the Connect-IPPSSession browser authentication.
    All policy/rule creation is automated.

    Run AFTER Step1-Activate-Tenant.ps1 — the compliance workload must be provisioned.

.PARAMETER PolicyName
    Name for the DLP policy.

.PARAMETER AdminUpn
    UPN of the Compliance Admin account. Pre-fills the Connect-IPPSSession prompt.

.PARAMETER ConfigPath
    Path to config.json.

.EXAMPLE
    .\Step3-Create-DLPPolicy.ps1
    .\Step3-Create-DLPPolicy.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$PolicyName = "Test - Block Credit Cards in GitHub",

    [Parameter()]
    [string]$AdminUpn,

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 3: Create DLP Policy" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Info "Policy: $PolicyName"
    Write-Info "Covers: Exchange + Third-party apps"
    Write-Info "Rule:   Block credit card numbers"
    Write-Host ""

    # ---- Check module ----
    Write-Step "Checking ExchangeOnlineManagement module..."
    $mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
    if (-not $mod) {
        Write-Info "Installing ExchangeOnlineManagement..."
        Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
        Write-Ok "Installed."
    }
    else {
        Write-Ok "ExchangeOnlineManagement v$(($mod | Sort-Object Version -Descending | Select-Object -First 1).Version)"
    }
    Write-Host ""

    # ---- Connect to IPPS ----
    Write-Step "Connecting to Security & Compliance PowerShell..."
    Write-Warn "A browser window will open for Compliance Admin authentication."
    Write-Host ""

    $connected = $false
    try {
        Get-DlpCompliancePolicy -ErrorAction Stop | Out-Null
        Write-Ok "Already connected."
        $connected = $true
    }
    catch {
        try {
            Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
            if ($AdminUpn) { Connect-IPPSSession -UserPrincipalName $AdminUpn }
            else           { Connect-IPPSSession }
            Write-Ok "Connected."
            $connected = $true
        }
        catch {
            $msg = $_.Exception.Message
            Write-Fail "Connection failed: $msg"
            if ($msg -match 'provisioned|onboard|not available') {
                Write-Warn "Compliance workload not provisioned. Run Step1-Activate-Tenant.ps1 first."
            }
            exit 1
        }
    }
    Write-Host ""

    # ---- Check for existing policy ----
    Write-Step "Checking for existing policy '$PolicyName'..."
    $existing = Get-DlpCompliancePolicy -Identity $PolicyName -ErrorAction SilentlyContinue
    $ruleExists = $false
    if ($existing) {
        Write-Ok "Policy '$PolicyName' already exists (Mode: $($existing.Mode))."
        $existingRule = Get-DlpComplianceRule -Policy $PolicyName -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like "*Credit Card*" }
        if ($existingRule) {
            Write-Ok "Rule already exists: $($existingRule.Name)"
            $ruleExists = $true
        }
    }
    Write-Host ""

    # ---- Create policy ----
    if (-not $existing) {
        Write-Step "Creating DLP policy '$PolicyName'..."
        New-DlpCompliancePolicy `
            -Name $PolicyName `
            -Comment "Test policy for Purview Data Security GitHub Action evaluation" `
            -ExchangeLocation All `
            -ThirdPartyAppDlpLocation @{Name="All"} `
            -Mode Enable
        Write-Ok "Policy created."
        Write-Host ""
    }

    # ---- Create rule ----
    if (-not $ruleExists) {
        Write-Step "Creating rule 'Block Credit Card Numbers'..."
        New-DlpComplianceRule `
            -Name "Block Credit Card Numbers" `
            -Policy $PolicyName `
            -ContentContainsSensitiveInformation @{Name="Credit Card Number"; minCount="1"} `
            -BlockAccess $true `
            -BlockAccessScope All
        Write-Ok "Rule created."
        Write-Host ""
    }

    # ---- Verify ----
    Write-Step "Verifying policy..."
    $verified = Get-DlpCompliancePolicy -Identity $PolicyName -ErrorAction SilentlyContinue
    if ($verified) {
        Write-Ok "Verified: Name=$($verified.Name), Mode=$($verified.Mode), Enabled=$($verified.Enabled)"
    }
    Write-Host ""

    # ---- Update config ----
    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
        $config | Add-Member -NotePropertyName 'policyName' -NotePropertyValue $PolicyName -Force
        $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
        Write-Ok "config.json updated: policyName=$PolicyName"
    }
    Write-Host ""

    # ---- Propagation warning ----
    Write-Host "  ╔═══════════════════════════════════════════════════════╗" -ForegroundColor Yellow
    Write-Host "  ║  PROPAGATION WARNING                                  ║" -ForegroundColor Yellow
    Write-Host "  ║                                                       ║" -ForegroundColor Yellow
    Write-Host "  ║  DLP policies take 30-60 minutes to propagate.        ║" -ForegroundColor Yellow
    Write-Host "  ║  Tests expecting 'blocked' will show 'allowed'        ║" -ForegroundColor Yellow
    Write-Host "  ║  until the policy has fully propagated.               ║" -ForegroundColor Yellow
    Write-Host "  ║                                                       ║" -ForegroundColor Yellow
    Write-Host "  ║  Tests for 'allowed' and 'audit-only' work now.       ║" -ForegroundColor Yellow
    Write-Host "  ╚═══════════════════════════════════════════════════════╝" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Next: .\Step4-Create-TestRepo.ps1 -TestRepoName <name> -ActionRef <ref> -ClientSecret <secret>" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
