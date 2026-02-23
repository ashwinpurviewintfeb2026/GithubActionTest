<#
.SYNOPSIS
    Creates an Azure AD app registration with Purview API permissions for testing.

.DESCRIPTION
    Automates: app registration, client secret, Purview permission discovery,
    API permission assignment, admin consent, service principal creation,
    and E5-licensed user discovery.

.PARAMETER TenantId
    Azure AD Tenant ID. Auto-detected from az account if omitted.

.PARAMETER AppDisplayName
    Display name for the app registration.

.PARAMETER ConfigPath
    Path to save the config JSON file.

.PARAMETER NonInteractive
    Skip all Read-Host prompts. All discovered permissions are selected automatically,
    admin consent failures become non-fatal warnings, and the first E5 user found is used.
    Required for CI/CD pipelines and fully automated runs.

.PARAMETER UserId
    Provide a specific Azure AD User Object ID (GUID). Skips E5 user discovery entirely.
    Combine with -NonInteractive for a fully scripted run.

.EXAMPLE
    .\Setup-AzureApp.ps1
    .\Setup-AzureApp.ps1 -TenantId "11111111-2222-3333-4444-555555555555"
    .\Setup-AzureApp.ps1 -NonInteractive
    .\Setup-AzureApp.ps1 -NonInteractive -UserId "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$TenantId,

    [Parameter()]
    [string]$AppDisplayName = "Purview GitHub Action (Test)",

    [Parameter()]
    [string]$SecretDescription = "github-action-test",

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [switch]$NonInteractive,

    [Parameter()]
    [string]$UserId
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

$GuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$GraphResourceAppId = '00000003-0000-0000-c000-000000000000'

# --- Helper functions ---

function Get-TenantId {
    if ($script:TenantId -and $script:TenantId -match $GuidRegex) {
        return $script:TenantId
    }
    Write-Step "Auto-detecting Tenant ID from az account..."
    $account = az account show --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $account) {
        throw "Failed to get account info. Run 'az login' first."
    }
    $tid = $account.tenantId
    Write-Ok "Tenant ID: $tid"
    return $tid
}

function Find-ExistingApp {
    param([string]$DisplayName)
    Write-Step "Checking for existing app registration '$DisplayName'..."
    $apps = az ad app list --filter "displayName eq '$DisplayName'" --output json 2>$null | ConvertFrom-Json
    if ($apps -and $apps.Count -gt 0) {
        $app = $apps[0]
        Write-Warn "App registration already exists: $($app.appId) (Object ID: $($app.id))"
        return $app
    }
    return $null
}

function New-AzureAdApp {
    param([string]$DisplayName)
    Write-Step "Creating app registration '$DisplayName'..."
    $appJson = az ad app create --display-name $DisplayName --sign-in-audience AzureADMyOrg --output json 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create app registration."
    }
    $app = $appJson | ConvertFrom-Json
    Write-Ok "App created: ClientId=$($app.appId), ObjectId=$($app.id)"
    return $app
}

function New-ClientSecret {
    param([string]$AppObjectId, [string]$Description)
    Write-Step "Creating client secret..."
    $expiryDate = (Get-Date).AddYears(1).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $body = @{
        passwordCredential = @{
            displayName  = $Description
            endDateTime  = $expiryDate
        }
    } | ConvertTo-Json -Depth 5

    $url = "https://graph.microsoft.com/v1.0/applications/$AppObjectId/addPassword"
    $result = az rest --method POST --url $url --body $body --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $result) {
        throw "Failed to create client secret."
    }
    $secret = $result.secretText
    Write-Ok "Client secret created (expires: $expiryDate)"
    Write-Host ""
    Write-Host "  =============================================" -ForegroundColor Yellow
    Write-Host "  IMPORTANT: Copy this secret NOW. It cannot be" -ForegroundColor Yellow
    Write-Host "  retrieved again after this script completes." -ForegroundColor Yellow
    Write-Host "  Client Secret: $secret" -ForegroundColor White
    Write-Host "  =============================================" -ForegroundColor Yellow
    Write-Host ""
    return $secret
}

function New-AppServicePrincipal {
    param([string]$ClientId)
    Write-Step "Creating service principal..."
    $existing = az ad sp list --filter "appId eq '$ClientId'" --query "[0].id" --output tsv 2>$null
    if ($existing) {
        Write-Ok "Service principal already exists: $existing"
        return $existing
    }
    $sp = az ad sp create --id $ClientId --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create service principal."
    }
    Write-Ok "Service principal created: $($sp.id)"
    return $sp.id
}

function Get-GraphServicePrincipalId {
    Write-Step "Looking up Microsoft Graph service principal..."
    $spId = az ad sp list --filter "appId eq '$GraphResourceAppId'" --query "[0].id" --output tsv 2>$null
    if (-not $spId) {
        throw "Could not find Microsoft Graph service principal in this tenant."
    }
    Write-Ok "Graph SP Object ID: $spId"
    return $spId
}

function Discover-PurviewPermissions {
    param([string]$GraphSpObjectId)
    Write-Step "Discovering Purview API permissions from Graph service principal..."

    # Get all app roles (may be paginated)
    $allRoles = @()
    $url = "https://graph.microsoft.com/v1.0/servicePrincipals/$GraphSpObjectId/appRoles"
    while ($url) {
        $response = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
        if ($response.value) {
            $allRoles += $response.value
        }
        $url = $response.'@odata.nextLink'
    }

    Write-Info "Found $($allRoles.Count) total app roles. Searching for Purview-related permissions..."

    # Search patterns for Purview DLP permissions
    $searchTerms = @(
        'ProtectionScope',
        'Content.Process',
        'ContentActivity',
        'InformationProtection',
        'DataSecurity',
        'DlpPolicy'
    )

    $discovered = @()
    foreach ($role in $allRoles) {
        foreach ($term in $searchTerms) {
            if ($role.value -like "*$term*" -and $role.isEnabled) {
                $discovered += $role
                break
            }
        }
    }

    if ($discovered.Count -eq 0) {
        Write-Warn "No Purview-specific permissions found in app roles."
        Write-Info ""
        Write-Info "This can happen if:"
        Write-Info "  - The tenant does not have Purview DLP APIs enabled"
        Write-Info "  - The permissions use non-standard names"
        Write-Info ""
        Write-Info "Known permission names from the spec:"
        Write-Info "  1. InformationProtectionPolicy.Read.All"
        Write-Info "  2. InformationProtectionContent.Write.All"
        Write-Info "  3. InformationProtectionContent.Sign.All"
        Write-Info ""
        Write-Info "You can try adding these by name, or enter permission GUIDs manually."
        Write-Info ""

        # Try to find by exact well-known names
        $wellKnown = @(
            'InformationProtectionPolicy.Read.All',
            'InformationProtectionContent.Write.All',
            'InformationProtectionContent.Sign.All'
        )
        foreach ($name in $wellKnown) {
            $found = $allRoles | Where-Object { $_.value -eq $name -and $_.isEnabled }
            if ($found) {
                $discovered += $found
                Write-Ok "Found well-known permission: $name ($($found.id))"
            }
        }
    }

    if ($discovered.Count -gt 0) {
        Write-Host ""
        Write-Host "Discovered Purview-related permissions:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $discovered.Count; $i++) {
            $role = $discovered[$i]
            Write-Host "  [$($i + 1)] $($role.value)" -ForegroundColor White
            Write-Host "      ID: $($role.id)" -ForegroundColor Gray
            Write-Host "      Description: $($role.description)" -ForegroundColor Gray
        }
        Write-Host ""

        if ($script:NonInteractive) {
            Write-Info "NonInteractive: auto-selecting all $($discovered.Count) discovered permissions."
        }
        else {
            $confirm = Read-Host "Use all $($discovered.Count) discovered permissions? (Y/n)"
            if ($confirm -eq 'n' -or $confirm -eq 'N') {
                $selected = Read-Host "Enter comma-separated numbers to select (e.g. 1,2,3)"
                $indices = $selected.Split(',') | ForEach-Object { [int]$_.Trim() - 1 }
                $discovered = $indices | ForEach-Object { $discovered[$_] }
            }
        }

        return $discovered | ForEach-Object { @{ id = $_.id; value = $_.value } }
    }

    # Manual fallback
    if ($script:NonInteractive) {
        Write-Warn "NonInteractive: no Purview permissions discovered. You must add them manually in the Azure portal."
        return @()
    }
    Write-Host ""
    $manual = Read-Host "Enter permission GUIDs separated by commas (or press Enter to skip)"
    if (-not $manual) {
        Write-Warn "No permissions will be added. You can add them manually in the Azure portal."
        return @()
    }
    return $manual.Split(',') | ForEach-Object {
        @{ id = $_.Trim(); value = 'manual' }
    }
}

function Add-ApiPermissions {
    param([string]$AppObjectId, [array]$Permissions)
    if ($Permissions.Count -eq 0) {
        Write-Warn "No permissions to add. Skipping."
        return
    }

    Write-Step "Adding $($Permissions.Count) API permission(s) to app registration..."

    $resourceAccess = $Permissions | ForEach-Object {
        @{ id = $_.id; type = 'Role' }
    }

    $body = @{
        requiredResourceAccess = @(
            @{
                resourceAppId  = $GraphResourceAppId
                resourceAccess = @($resourceAccess)
            }
        )
    } | ConvertTo-Json -Depth 10

    $url = "https://graph.microsoft.com/v1.0/applications/$AppObjectId"
    az rest --method PATCH --url $url --body $body --output none 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to add API permissions."
    }
    Write-Ok "API permissions added."
}

function Grant-AdminConsentWithRetry {
    param([string]$ClientId)
    Write-Step "Granting admin consent..."
    Write-Info "Waiting 10 seconds for permission propagation..."
    Start-Sleep -Seconds 10

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        az ad app permission admin-consent --id $ClientId 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "Admin consent granted."
            return
        }
        Write-Warn "Admin consent attempt $attempt failed. Retrying in 15 seconds..."
        Start-Sleep -Seconds 15
    }

    Write-Warn "Automated admin consent failed. Please grant consent manually:"
    Write-Info "  1. Go to: https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationMenuBlade/~/CallAnAPI/appId/$ClientId"
    Write-Info "  2. Click 'Grant admin consent for [Your Tenant]'"
    Write-Info "  3. Confirm with 'Yes'"
    Write-Host ""
    if (-not $script:NonInteractive) {
        Read-Host "Press Enter after granting consent manually"
    }
}

function Find-E5Users {
    Write-Step "Looking for E5-licensed users..."

    # Known E5 SKU IDs
    $e5Skus = @(
        '06ebc4ee-1bb5-47dd-8120-11324bc54e06',  # Microsoft 365 E5
        'c7df2760-2c81-4ef7-b578-5b5392b571df',  # Office 365 E5
        '184efa21-98c3-4e5d-95ab-d07571f1ee18',  # Microsoft 365 E5 Developer
        'a403ebcc-fae0-4ca2-8c8c-7a907fd6c235'   # Microsoft 365 E5 Compliance
    )

    $url = "https://graph.microsoft.com/v1.0/users?`$select=id,displayName,userPrincipalName,assignedLicenses&`$top=100"
    $response = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $response) {
        Write-Warn "Could not query users. You may lack User.Read.All permission."
        if ($script:NonInteractive) {
            throw "NonInteractive: cannot query users and no -UserId was provided. Pass -UserId to skip this step."
        }
        $userIdInput = Read-Host "Enter the Azure AD User Object ID (GUID) manually"
        return @{ id = $userIdInput; displayName = '(manual)'; userPrincipalName = '(manual)' }
    }

    $e5Users = @()
    foreach ($user in $response.value) {
        if ($user.assignedLicenses) {
            foreach ($license in $user.assignedLicenses) {
                if ($license.skuId -in $e5Skus) {
                    $e5Users += $user
                    break
                }
            }
        }
    }

    if ($e5Users.Count -eq 0) {
        Write-Warn "No E5-licensed users found in the first 100 users."
        if ($script:NonInteractive) {
            throw "NonInteractive: no E5-licensed users found. Pass -UserId to specify one explicitly."
        }
        Write-Info "Listing all users so you can select one:"
        $response.value | ForEach-Object {
            Write-Info "  $($_.displayName) ($($_.userPrincipalName)) - ID: $($_.id)"
        }
        $userIdInput = Read-Host "Enter the User Object ID (GUID)"
        $selectedUser = $response.value | Where-Object { $_.id -eq $userIdInput }
        if ($selectedUser) { return $selectedUser }
        return @{ id = $userIdInput; displayName = '(manual)'; userPrincipalName = '(manual)' }
    }

    Write-Host ""
    Write-Host "E5-licensed users found:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $e5Users.Count; $i++) {
        $u = $e5Users[$i]
        Write-Host "  [$($i + 1)] $($u.displayName) ($($u.userPrincipalName))" -ForegroundColor White
        Write-Host "      Object ID: $($u.id)" -ForegroundColor Gray
    }
    Write-Host ""

    if ($e5Users.Count -eq 1 -or $script:NonInteractive) {
        if ($script:NonInteractive -and $e5Users.Count -gt 1) {
            Write-Info "NonInteractive: auto-selecting first E5 user: $($e5Users[0].displayName)"
        }
        else {
            Write-Info "Auto-selecting the only E5 user."
        }
        $selectedUser = $e5Users[0]
    }
    else {
        $choice = Read-Host "Select a user (1-$($e5Users.Count))"
        $selectedUser = $e5Users[[int]$choice - 1]
    }
    Write-Ok "Selected user: $($selectedUser.displayName) ($($selectedUser.id))"
    return $selectedUser
}

function Save-Config {
    param(
        [string]$Path,
        [string]$TenantId,
        [string]$ClientId,
        [string]$AppObjectId,
        [string]$UserId,
        [string]$UserUpn,
        [array]$PermissionNames
    )
    $config = @{
        tenantId            = $TenantId
        clientId            = $ClientId
        appObjectId         = $AppObjectId
        clientSecretStored  = 'github-secrets'
        userId              = $UserId
        userUpn             = $UserUpn
        permissionNames     = @($PermissionNames)
        githubRepo          = ''
        actionRepo          = ''
        consumerRepo        = ''
        policyName          = ''
        createdAt           = (Get-Date).ToUniversalTime().ToString('o')
    }
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $Path -Encoding UTF8
    Write-Ok "Config saved to: $Path"
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Azure AD App Registration Setup" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. Tenant ID
    $tenantId = Get-TenantId
    Write-Host ""

    # 2. Find or create app registration
    $app = Find-ExistingApp -DisplayName $AppDisplayName
    if (-not $app) {
        $app = New-AzureAdApp -DisplayName $AppDisplayName
    }
    $clientId = $app.appId
    $appObjectId = $app.id
    Write-Host ""

    # 3. Create client secret
    $clientSecret = New-ClientSecret -AppObjectId $appObjectId -Description $SecretDescription
    Write-Host ""

    # 4. Create service principal
    New-AppServicePrincipal -ClientId $clientId | Out-Null
    Write-Host ""

    # 5. Discover and add Purview permissions
    $graphSpId = Get-GraphServicePrincipalId
    Write-Host ""

    $permissions = Discover-PurviewPermissions -GraphSpObjectId $graphSpId
    Write-Host ""

    Add-ApiPermissions -AppObjectId $appObjectId -Permissions $permissions
    Write-Host ""

    # 6. Grant admin consent
    Grant-AdminConsentWithRetry -ClientId $clientId
    Write-Host ""

    # 7. Find E5 user (or use the explicitly provided -UserId)
    if ($UserId) {
        Write-Step "Using provided -UserId: $UserId"
        $user = @{ id = $UserId; displayName = '(provided)'; userPrincipalName = '(provided)' }
    }
    else {
        $user = Find-E5Users
    }
    Write-Host ""

    # 8. Save config
    $permNames = @($permissions | ForEach-Object { $_.value })
    Save-Config -Path $ConfigPath `
        -TenantId $tenantId `
        -ClientId $clientId `
        -AppObjectId $appObjectId `
        -UserId $user.id `
        -UserUpn $user.userPrincipalName `
        -PermissionNames $permNames

    # 9. Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Setup Complete - Summary" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Tenant ID:        $tenantId" -ForegroundColor White
    Write-Host "  Client ID:        $clientId" -ForegroundColor White
    Write-Host "  App Object ID:    $appObjectId" -ForegroundColor White
    Write-Host "  User ID:          $($user.id)" -ForegroundColor White
    Write-Host "  User UPN:         $($user.userPrincipalName)" -ForegroundColor White
    Write-Host "  Permissions:      $($permNames -join ', ')" -ForegroundColor White
    Write-Host "  Config saved to:  $ConfigPath" -ForegroundColor White
    Write-Host ""
    Write-Host "  Client Secret:    (shown above - copy it now!)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Next steps:" -ForegroundColor Cyan
    Write-Host "  1. Run .\Setup-ActionRepo.ps1              (push action code to product repo)" -ForegroundColor White
    Write-Host "  2. Run .\Setup-GitHub.ps1 -TestRepoName <name>  (create consumer test repo)" -ForegroundColor White
    Write-Host ""
}
catch {
    Write-Fail "Setup failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
