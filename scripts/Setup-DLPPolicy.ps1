<#
.SYNOPSIS
    Creates a DLP policy in Microsoft Purview for Purview GitHub Action testing.

.DESCRIPTION
    Connects to Security & Compliance PowerShell and creates a DLP policy that blocks
    credit card numbers across Exchange and third-party apps (which is how the Purview
    GitHub Action is evaluated).

    The DLP policy creation steps are fully automated once the IPPS session is
    established. The only interactive step is the browser authentication for
    Connect-IPPSSession, which requires a Global Admin or Compliance Admin account.

    Prerequisites:
      - ExchangeOnlineManagement module installed
      - Global Admin or Compliance Admin account
      - purview.microsoft.com must have been visited once (first-run activation)
        Run .\Setup-TenantActivation.ps1 if you have not done this yet.

.PARAMETER PolicyName
    Name for the DLP policy. Defaults to "Test - Block Credit Cards in GitHub".

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER AdminUpn
    UPN of the admin account to use for Connect-IPPSSession (e.g. admin@tenant.onmicrosoft.com).
    If omitted, Connect-IPPSSession will prompt for credentials.

.EXAMPLE
    .\Setup-DLPPolicy.ps1
    .\Setup-DLPPolicy.ps1 -PolicyName "My DLP Policy" -AdminUpn "admin@contoso.onmicrosoft.com"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$PolicyName = "Test - Block Credit Cards in GitHub",

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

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

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " DLP Policy Setup" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # Load config
    $clientId = ''
    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
        $clientId = $config.clientId
        Write-Ok "Config loaded. App Client ID: $clientId"
    }
    else {
        Write-Warn "No config.json found. You'll need your App Client ID for verification."
    }

    Write-Host ""
    Write-Info "Policy name: $PolicyName"
    Write-Info "This policy will:"
    Write-Info "  - Block credit card numbers across Exchange + Third-party apps"
    Write-Info "  - ThirdPartyApps location allows the GitHub Action's DLP evaluation"
    Write-Host ""

    # ---- STEP 1: Check ExchangeOnlineManagement ----
    Write-Step "Checking ExchangeOnlineManagement module..."
    $mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
    if (-not $mod) {
        Write-Fail "ExchangeOnlineManagement module is not installed."
        Write-Host ""
        Write-Info "Install it with:"
        Write-Host "  Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser" -ForegroundColor Yellow
        Write-Host ""
        Write-Info "Then re-run this script."
        exit 1
    }
    $modVersion = ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version.ToString()
    Write-Ok "ExchangeOnlineManagement v$modVersion found."
    Write-Host ""

    # ---- STEP 2: Connect to IPPS ----
    Write-Step "Connecting to Security & Compliance PowerShell..."
    Write-Warn "A browser window will open for admin authentication."
    Write-Warn "Sign in with a Global Admin or Compliance Admin account."
    Write-Host ""

    $alreadyConnected = $false
    try {
        Get-DlpCompliancePolicy -ErrorAction Stop | Out-Null
        Write-Ok "Already connected to Security & Compliance PowerShell."
        $alreadyConnected = $true
    }
    catch {
        # Not connected — attempt connection
        try {
            Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
            if ($AdminUpn) {
                Connect-IPPSSession -UserPrincipalName $AdminUpn
            }
            else {
                Connect-IPPSSession
            }
            Write-Ok "Connected to Security & Compliance PowerShell."
        }
        catch {
            Write-Fail "Connection failed: $($_.Exception.Message)"
            Write-Host ""
            Write-Warn "If you get a 'tenant not provisioned' error, run .\Setup-TenantActivation.ps1"
            Write-Warn "and wait 24-72 hours for the compliance workload to activate on a fresh tenant."
            exit 1
        }
    }
    Write-Host ""

    # ---- STEP 3: Check for existing policy ----
    Write-Step "Checking for existing policy '$PolicyName'..."
    $existing = Get-DlpCompliancePolicy -Identity $PolicyName -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Ok "Policy '$PolicyName' already exists."
        Write-Info "  Mode:    $($existing.Mode)"
        Write-Info "  Enabled: $($existing.Enabled)"
        Write-Host ""
        Write-Info "Verifying rule exists..."
        $existingRule = Get-DlpComplianceRule -Policy $PolicyName -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like "*Credit Card*" }
        if ($existingRule) {
            Write-Ok "Rule '$($existingRule.Name)' already exists. Nothing to create."
        }
        else {
            Write-Warn "Policy exists but rule not found. Creating rule..."
            $skipPolicyCreate = $true
        }
        if (-not $skipPolicyCreate) {
            # Update config and exit
            if (Test-Path $ConfigPath) {
                $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
                $config | Add-Member -NotePropertyName 'policyName' -NotePropertyValue $PolicyName -Force
                $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
                Write-Ok "Config updated with policyName."
            }
            Write-Host ""
            Write-Host "  Policy is already configured. Wait for propagation if recently created," -ForegroundColor Yellow
            Write-Host "  then run .\Run-Tests.ps1" -ForegroundColor Yellow
            Write-Host ""
            exit 0
        }
    }
    else {
        Write-Info "Policy not found. Creating it now..."
        Write-Host ""
        $skipPolicyCreate = $false
    }

    # ---- STEP 4: Create DLP Policy ----
    if (-not $skipPolicyCreate) {
        Write-Step "Creating DLP policy '$PolicyName'..."
        Write-Info "Locations: Exchange + Third-party apps (All)"
        try {
            New-DlpCompliancePolicy `
                -Name $PolicyName `
                -Comment "Test policy for Purview Data Security GitHub Action evaluation" `
                -ExchangeLocation All `
                -ThirdPartyAppDlpLocation @{Name="All"} `
                -Mode Enable
            Write-Ok "Policy created."
        }
        catch {
            Write-Fail "Failed to create policy: $($_.Exception.Message)"
            Write-Host ""
            if ($_.Exception.Message -match 'provisioned|onboard|not available') {
                Write-Warn "The compliance workload may not be provisioned yet."
                Write-Warn "Run .\Setup-TenantActivation.ps1 and wait 24-72 hours on a fresh tenant."
            }
            throw
        }
        Write-Host ""
    }

    # ---- STEP 5: Create DLP Rule ----
    Write-Step "Creating DLP rule 'Block Credit Card Numbers'..."
    try {
        New-DlpComplianceRule `
            -Name "Block Credit Card Numbers" `
            -Policy $PolicyName `
            -ContentContainsSensitiveInformation @{Name="Credit Card Number"; minCount="1"} `
            -BlockAccess $true `
            -BlockAccessScope All
        Write-Ok "Rule created."
    }
    catch {
        if ($_.Exception.Message -match 'already exists') {
            Write-Ok "Rule already exists."
        }
        else {
            Write-Fail "Failed to create rule: $($_.Exception.Message)"
            throw
        }
    }
    Write-Host ""

    # ---- STEP 6: Verify ----
    Write-Step "Verifying policy..."
    $verified = Get-DlpCompliancePolicy -Identity $PolicyName -ErrorAction SilentlyContinue
    if ($verified) {
        Write-Ok "Policy verified:"
        Write-Info "  Name:    $($verified.Name)"
        Write-Info "  Mode:    $($verified.Mode)"
        Write-Info "  Enabled: $($verified.Enabled)"
    }
    else {
        Write-Warn "Could not verify policy. It may still be creating."
    }
    Write-Host ""

    # ---- Update config ----
    if (Test-Path $ConfigPath) {
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
        $config | Add-Member -NotePropertyName 'policyName' -NotePropertyValue $PolicyName -Force
        $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
        Write-Ok "Config updated: policyName=$PolicyName"
    }

    # ---- Propagation Warning ----
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Yellow
    Write-Host " PROPAGATION WARNING" -ForegroundColor Yellow
    Write-Host "========================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  DLP policies take 30-60 minutes to propagate after creation." -ForegroundColor Yellow
    Write-Host "  Tests that expect 'blocked' results will return 'allowed' until" -ForegroundColor Yellow
    Write-Host "  the policy has propagated to all enforcement points." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Tests that expect 'allowed' or 'audit-only' work immediately." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Next step: Wait 30-60 minutes, then run .\Run-Tests.ps1" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Setup failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
