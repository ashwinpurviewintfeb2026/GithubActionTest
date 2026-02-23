<#
.SYNOPSIS
    Creates an Azure AD app registration with Purview API permissions for the test tenant.

.DESCRIPTION
    Automates the full app registration setup:
      1. Creates the app registration (or reuses an existing one)
      2. Creates a 1-year client secret (printed once — copy it)
      3. Creates the service principal
      4. Discovers and adds Purview API permissions from Graph
      5. Grants admin consent
      6. Finds an E5-licensed test user
      7. Saves config.json

    Run from Azure Cloud Shell (PowerShell) after 'az login'.
    The az CLI is used for all Azure AD operations — no MSOnline or AzureAD module needed.

.PARAMETER TenantId
    Azure AD Tenant ID. Auto-detected from az account if omitted.

.PARAMETER AppDisplayName
    Display name for the app registration. Defaults to "Purview GitHub Action (Test)".

.PARAMETER UserId
    Azure AD User Object ID to use for testing. If omitted, the script auto-selects
    the first E5-licensed user found in the tenant.

.PARAMETER ConfigPath
    Path to write config.json. Defaults to config.json in the same folder as this script.

.EXAMPLE
    .\Step2-Create-AppRegistration.ps1
    .\Step2-Create-AppRegistration.ps1 -UserId "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$TenantId,

    [Parameter()]
    [string]$AppDisplayName = "Purview GitHub Action (Test)",

    [Parameter()]
    [string]$UserId,

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

$GuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$GraphResourceAppId = '00000003-0000-0000-c000-000000000000'

# Known E5 SKU IDs
$E5Skus = @(
    '06ebc4ee-1bb5-47dd-8120-11324bc54e06',  # Microsoft 365 E5
    'c7df2760-2c81-4ef7-b578-5b5392b571df',  # Office 365 E5
    '184efa21-98c3-4e5d-95ab-d07571f1ee18',  # Microsoft 365 E5 Developer
    'a403ebcc-fae0-4ca2-8c8c-7a907fd6c235'   # Microsoft 365 E5 Compliance
)

# ── Helpers ──────────────────────────────────────────────────────────────────

function Get-TenantIdValue {
    if ($TenantId -and $TenantId -match $GuidRegex) { return $TenantId }
    Write-Step "Auto-detecting Tenant ID from az account..."
    $acct = az account show --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $acct) { throw "Not authenticated. Run 'az login' first." }
    Write-Ok "Tenant ID: $($acct.tenantId)"
    return $acct.tenantId
}

function Find-ExistingApp {
    param([string]$DisplayName)
    Write-Step "Checking for existing app '$DisplayName'..."
    $apps = az ad app list --filter "displayName eq '$DisplayName'" --output json 2>$null | ConvertFrom-Json
    if ($apps -and $apps.Count -gt 0) {
        Write-Warn "App already exists: $($apps[0].appId)"
        return $apps[0]
    }
    return $null
}

function New-AzureAdApp {
    param([string]$DisplayName)
    Write-Step "Creating app registration '$DisplayName'..."
    $appJson = az ad app create --display-name $DisplayName --sign-in-audience AzureADMyOrg --output json 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Failed to create app registration." }
    $app = $appJson | ConvertFrom-Json
    Write-Ok "App created: ClientId=$($app.appId), ObjectId=$($app.id)"
    return $app
}

function New-ClientSecret {
    param([string]$AppObjectId)
    Write-Step "Creating client secret (valid 1 year)..."
    $expiry = (Get-Date).AddYears(1).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $body = @{ passwordCredential = @{ displayName = 'github-action-test'; endDateTime = $expiry } } | ConvertTo-Json -Depth 5
    $url = "https://graph.microsoft.com/v1.0/applications/$AppObjectId/addPassword"
    $result = az rest --method POST --url $url --body $body --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $result) { throw "Failed to create client secret." }
    $secret = $result.secretText
    Write-Host ""
    Write-Host "  ╔═══════════════════════════════════════════════════╗" -ForegroundColor Yellow
    Write-Host "  ║  COPY THIS SECRET NOW — it cannot be retrieved    ║" -ForegroundColor Yellow
    Write-Host "  ║                                                   ║" -ForegroundColor Yellow
    Write-Host "  ║  Client Secret: $secret" -ForegroundColor White
    Write-Host "  ╚═══════════════════════════════════════════════════╝" -ForegroundColor Yellow
    Write-Host ""
    return $secret
}

function Ensure-ServicePrincipal {
    param([string]$ClientId)
    Write-Step "Ensuring service principal exists..."
    $existing = az ad sp list --filter "appId eq '$ClientId'" --query "[0].id" --output tsv 2>$null
    if ($existing) { Write-Ok "SP already exists: $existing"; return $existing }
    $sp = az ad sp create --id $ClientId --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw "Failed to create service principal." }
    Write-Ok "Service principal created: $($sp.id)"
    return $sp.id
}

function Discover-And-Add-Permissions {
    param([string]$AppObjectId, [string]$GraphSpObjectId)
    Write-Step "Discovering Purview permissions from Graph service principal..."

    $allRoles = @()
    $url = "https://graph.microsoft.com/v1.0/servicePrincipals/$GraphSpObjectId/appRoles"
    while ($url) {
        $resp = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
        if ($resp.value) { $allRoles += $resp.value }
        $url = $resp.'@odata.nextLink'
    }

    $searchTerms = @('ProtectionScope','Content.Process','ContentActivity','InformationProtection','DataSecurity')
    $wellKnown   = @('InformationProtectionPolicy.Read.All','InformationProtectionContent.Write.All','InformationProtectionContent.Sign.All')

    $discovered = @()
    foreach ($role in $allRoles) {
        foreach ($term in $searchTerms) {
            if ($role.value -like "*$term*" -and $role.isEnabled) { $discovered += $role; break }
        }
    }

    # Try well-known names if nothing found
    if ($discovered.Count -eq 0) {
        Write-Warn "No Purview permissions found by keyword search. Trying well-known names..."
        foreach ($name in $wellKnown) {
            $found = $allRoles | Where-Object { $_.value -eq $name -and $_.isEnabled }
            if ($found) { $discovered += $found; Write-Ok "  Found: $name" }
        }
    }

    if ($discovered.Count -eq 0) {
        Write-Warn "No Purview permissions discovered. You must add them manually in Entra portal."
        Write-Info "  Expected: $($wellKnown -join ', ')"
        return @()
    }

    Write-Host ""
    Write-Host "  Permissions to add:" -ForegroundColor Cyan
    $discovered | ForEach-Object { Write-Host "    $($_.value)" -ForegroundColor White }
    Write-Host ""

    # Add permissions to app
    $resourceAccess = $discovered | ForEach-Object { @{ id = $_.id; type = 'Role' } }
    $body = @{
        requiredResourceAccess = @(@{
            resourceAppId  = $GraphResourceAppId
            resourceAccess = @($resourceAccess)
        })
    } | ConvertTo-Json -Depth 10

    Write-Step "Adding permissions to app registration..."
    az rest --method PATCH --url "https://graph.microsoft.com/v1.0/applications/$AppObjectId" --body $body --output none 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Failed to add API permissions." }
    Write-Ok "Permissions added."
    return $discovered | ForEach-Object { $_.value }
}

function Grant-AdminConsent {
    param([string]$ClientId)
    Write-Step "Granting admin consent (waiting 10s for propagation)..."
    Start-Sleep -Seconds 10
    for ($i = 1; $i -le 3; $i++) {
        az ad app permission admin-consent --id $ClientId 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Ok "Admin consent granted."; return }
        Write-Warn "Attempt $i failed. Retrying in 15s..."
        Start-Sleep -Seconds 15
    }
    Write-Warn "Automated consent failed. Grant manually:"
    Write-Info "  https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationMenuBlade/~/CallAnAPI/appId/$ClientId"
    Write-Info "  Click 'Grant admin consent for [Tenant]' then 'Yes'."
    Read-Host "Press Enter after granting consent manually"
}

function Find-TestUser {
    Write-Step "Finding E5-licensed test user..."
    $url = "https://graph.microsoft.com/v1.0/users?`$select=id,displayName,userPrincipalName,assignedLicenses&`$top=100"
    $resp = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $resp) {
        Write-Warn "Could not query users. You may need User.Read.All permission."
        $uid = Read-Host "Enter Azure AD User Object ID manually"
        return @{ id = $uid; displayName = '(manual)'; userPrincipalName = '(manual)' }
    }

    $e5Users = $resp.value | Where-Object {
        $_.assignedLicenses -and ($_.assignedLicenses | Where-Object { $_.skuId -in $E5Skus })
    }

    if (-not $e5Users -or $e5Users.Count -eq 0) {
        Write-Warn "No E5-licensed users found. Listing all users:"
        $resp.value | ForEach-Object { Write-Host "  $($_.displayName) ($($_.userPrincipalName)) — $($_.id)" }
        $uid = Read-Host "Enter the User Object ID"
        return @{ id = $uid; displayName = '(manual)'; userPrincipalName = '(manual)' }
    }

    if ($e5Users.Count -eq 1) {
        Write-Ok "Auto-selected: $($e5Users[0].displayName)"
        return $e5Users[0]
    }

    Write-Host ""
    Write-Host "  E5-licensed users:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $e5Users.Count; $i++) {
        Write-Host "  [$($i+1)] $($e5Users[$i].displayName) ($($e5Users[$i].userPrincipalName))" -ForegroundColor White
        Write-Host "       ID: $($e5Users[$i].id)" -ForegroundColor Gray
    }
    $choice = Read-Host "Select user (1-$($e5Users.Count))"
    return $e5Users[[int]$choice - 1]
}

# ── Main ─────────────────────────────────────────────────────────────────────

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 2: Azure AD App Registration" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $tid = Get-TenantIdValue
    Write-Host ""

    $app = Find-ExistingApp -DisplayName $AppDisplayName
    if (-not $app) { $app = New-AzureAdApp -DisplayName $AppDisplayName }
    $clientId = $app.appId
    $appObjectId = $app.id
    Write-Host ""

    $clientSecret = New-ClientSecret -AppObjectId $appObjectId
    Write-Host ""

    Ensure-ServicePrincipal -ClientId $clientId | Out-Null
    Write-Host ""

    # Get Graph SP
    Write-Step "Looking up Microsoft Graph service principal..."
    $graphSpId = az ad sp list --filter "appId eq '$GraphResourceAppId'" --query "[0].id" --output tsv 2>$null
    if (-not $graphSpId) { throw "Cannot find Microsoft Graph service principal." }
    Write-Ok "Graph SP: $graphSpId"
    Write-Host ""

    $permNames = Discover-And-Add-Permissions -AppObjectId $appObjectId -GraphSpObjectId $graphSpId
    Write-Host ""

    Grant-AdminConsent -ClientId $clientId
    Write-Host ""

    # Test user
    if ($UserId) {
        Write-Step "Using provided -UserId: $UserId"
        $user = @{ id = $UserId; displayName = '(provided)'; userPrincipalName = '(provided)' }
    }
    else {
        $user = Find-TestUser
    }
    Write-Host ""

    # Save config
    Write-Step "Saving config.json..."
    $config = @{
        tenantId        = $tid
        clientId        = $clientId
        appObjectId     = $appObjectId
        userId          = $user.id
        userUpn         = $user.userPrincipalName
        permissionNames = @($permNames)
        consumerRepo    = ''
        actionRef       = ''
        policyName      = ''
        createdAt       = (Get-Date).ToUniversalTime().ToString('o')
    }
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
    Write-Ok "config.json saved to: $ConfigPath"

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 2 Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Tenant ID:   $tid" -ForegroundColor White
    Write-Host "  Client ID:   $clientId" -ForegroundColor White
    Write-Host "  User ID:     $($user.id)" -ForegroundColor White
    Write-Host "  User UPN:    $($user.userPrincipalName)" -ForegroundColor White
    Write-Host "  Permissions: $($permNames -join ', ')" -ForegroundColor White
    Write-Host ""
    Write-Host "  Client secret was shown above — ensure you copied it." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Next: .\Step3-Create-DLPPolicy.ps1" -ForegroundColor Cyan
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
