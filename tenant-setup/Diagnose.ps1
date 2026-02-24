<#
.SYNOPSIS
    Collects diagnostic information for troubleshooting tenant-setup issues.

.DESCRIPTION
    Gathers and prints a diagnostic report covering:
      - config.json contents (secrets redacted)
      - Azure AD app registration status and permissions
      - DLP policy status
      - Test user license assignments
      - GitHub repo existence and recent workflow run statuses
      - CLI tool versions and auth status

    Useful when tests are failing and you need to determine what went wrong.
    This script is read-only and does not modify any resources.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER AdminUpn
    Compliance Admin UPN for IPPS connection (optional).

.EXAMPLE
    .\Diagnose.ps1
    .\Diagnose.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [string]$AdminUpn
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

Write-Host ""
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Magenta
Write-Host "  Diagnostic Report — $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss UTC' -AsUTC)" -ForegroundColor Magenta
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Magenta
Write-Host ""

# ── 1. CLI Versions & Auth ───────────────────────────────────────────────────
Write-Host "── CLI Tools ──────────────────────────────────────────" -ForegroundColor Cyan

# az CLI
try {
    $azVersion = az version --output json 2>$null | ConvertFrom-Json
    Write-Info "az CLI:     $($azVersion.'azure-cli')"
    $azAcct = az account show --output json 2>$null | ConvertFrom-Json
    if ($azAcct) {
        Write-Ok   "az auth:    Tenant=$($azAcct.tenantId), Sub=$($azAcct.name)"
    }
    else { Write-Fail "az auth:    Not authenticated" }
}
catch { Write-Fail "az CLI:     Not installed or not in PATH" }

# gh CLI
try {
    $ghVersion = gh version 2>$null | Select-Object -First 1
    Write-Info "gh CLI:     $ghVersion"
    $ghUser = gh api user --jq '.login' 2>$null
    if ($LASTEXITCODE -eq 0 -and $ghUser) { Write-Ok "gh auth:    $ghUser" }
    else { Write-Fail "gh auth:    Not authenticated" }
}
catch { Write-Fail "gh CLI:     Not installed or not in PATH" }

# PowerShell module
$mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
if ($mod) {
    $ver = ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version
    Write-Ok   "EXO module: v$ver"
}
else { Write-Warn "EXO module: Not installed" }

Write-Host ""

# ── 2. Config.json ───────────────────────────────────────────────────────────
Write-Host "── config.json ────────────────────────────────────────" -ForegroundColor Cyan
if (Test-Path $ConfigPath) {
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    Write-Info "  tenantId:        $($config.tenantId)"
    Write-Info "  clientId:        $($config.clientId)"
    Write-Info "  appObjectId:     $($config.appObjectId)"
    Write-Info "  userId:          $($config.userId)"
    Write-Info "  userUpn:         $($config.userUpn)"
    Write-Info "  permissionNames: $($config.permissionNames -join ', ')"
    Write-Info "  consumerRepo:    $($config.consumerRepo)"
    Write-Info "  actionRef:       $($config.actionRef)"
    Write-Info "  policyName:      $($config.policyName)"
    Write-Info "  createdAt:       $($config.createdAt)"

    # Validate GUIDs
    $guidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    foreach ($f in @('tenantId','clientId','userId')) {
        $v = $config.$f
        if ($v -and $v -notmatch $guidRegex) { Write-Warn "  $f is not a valid GUID" }
    }
}
else {
    Write-Fail "  Not found: $ConfigPath"
    Write-Fail "  Run Step2-Create-AppRegistration.ps1 first."
    Write-Host ""
    exit 1
}
Write-Host ""

# ── 3. Azure AD App Registration ────────────────────────────────────────────
Write-Host "── Azure AD App Registration ──────────────────────────" -ForegroundColor Cyan
try {
    $appJson = az ad app show --id $config.appObjectId --output json 2>$null
    if ($LASTEXITCODE -eq 0 -and $appJson) {
        $app = $appJson | ConvertFrom-Json
        Write-Ok   "  App exists: $($app.displayName)"
        Write-Info "  AppId:      $($app.appId)"

        # Check permissions
        if ($app.requiredResourceAccess) {
            foreach ($rra in $app.requiredResourceAccess) {
                Write-Info "  Resource:   $($rra.resourceAppId)"
                foreach ($ra in $rra.resourceAccess) {
                    Write-Info "    Role:     $($ra.id) (type=$($ra.type))"
                }
            }
        }
        else { Write-Warn "  No API permissions configured." }

        # Check credentials
        $credsUrl = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/passwordCredentials"
        $creds = az rest --method GET --url $credsUrl --output json 2>$null | ConvertFrom-Json
        if ($creds -and $creds.value) {
            foreach ($c in $creds.value) {
                $expiry = [datetime]::Parse($c.endDateTime)
                $daysLeft = ($expiry - (Get-Date)).Days
                $status = if ($daysLeft -gt 30) { "OK ($daysLeft days left)" }
                           elseif ($daysLeft -gt 0) { "EXPIRING SOON ($daysLeft days)" }
                           else { "EXPIRED" }
                $color = if ($daysLeft -le 0) { 'Red' } elseif ($daysLeft -le 30) { 'Yellow' } else { 'Green' }
                Write-Host "  Secret:     $($c.displayName) — hint: $($c.hint)*** — $status" -ForegroundColor $color
            }
        }
        else { Write-Warn "  No client secrets found." }

        # Check service principal
        $spId = az ad sp list --filter "appId eq '$($app.appId)'" --query "[0].id" --output tsv 2>$null
        if ($spId) { Write-Ok "  SP exists:  $spId" }
        else       { Write-Fail "  No service principal. Run Step2 again." }

        # Check admin consent
        if ($spId) {
            $grantUrl = "https://graph.microsoft.com/v1.0/servicePrincipals/$spId/appRoleAssignments"
            $grants = az rest --method GET --url $grantUrl --output json 2>$null | ConvertFrom-Json
            $grantCount = if ($grants.value) { $grants.value.Count } else { 0 }
            if ($grantCount -gt 0) { Write-Ok "  Consent:    $grantCount role assignment(s) granted." }
            else                   { Write-Warn "  Consent:    No role assignments. Admin consent may be missing." }
        }
    }
    else {
        Write-Fail "  App not found (objectId: $($config.appObjectId))."
    }
}
catch {
    Write-Fail "  Error querying app: $($_.Exception.Message)"
}
Write-Host ""

# ── 4. Test User ─────────────────────────────────────────────────────────────
Write-Host "── Test User ──────────────────────────────────────────" -ForegroundColor Cyan
if ($config.userId) {
    try {
        $userUrl = "https://graph.microsoft.com/v1.0/users/$($config.userId)?`$select=id,displayName,userPrincipalName,assignedLicenses,accountEnabled"
        $userJson = az rest --method GET --url $userUrl --output json 2>$null | ConvertFrom-Json
        if ($userJson) {
            Write-Info "  Name:       $($userJson.displayName)"
            Write-Info "  UPN:        $($userJson.userPrincipalName)"
            Write-Info "  Enabled:    $($userJson.accountEnabled)"
            $licCount = if ($userJson.assignedLicenses) { $userJson.assignedLicenses.Count } else { 0 }
            if ($licCount -gt 0) {
                Write-Ok "  Licenses:   $licCount assigned"
                foreach ($lic in $userJson.assignedLicenses) {
                    Write-Info "    SKU:      $($lic.skuId)"
                }
            }
            else { Write-Warn "  Licenses:   NONE — assign M365 E5" }
        }
        else {
            Write-Fail "  User not found: $($config.userId)"
        }
    }
    catch {
        Write-Fail "  Error querying user: $($_.Exception.Message)"
    }
}
else { Write-Warn "  No userId in config." }
Write-Host ""

# ── 5. DLP Policy ───────────────────────────────────────────────────────────
Write-Host "── DLP Policy ─────────────────────────────────────────" -ForegroundColor Cyan
if ($config.policyName -and $mod) {
    $connected = $false
    try {
        Get-DlpCompliancePolicy -ErrorAction Stop | Out-Null
        $connected = $true
    }
    catch {
        try {
            Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
            if ($AdminUpn) { Connect-IPPSSession -UserPrincipalName $AdminUpn -ErrorAction Stop }
            else           { Connect-IPPSSession -ErrorAction Stop }
            $connected = $true
        }
        catch { Write-Warn "  Cannot connect to IPPS. Skipping DLP check." }
    }
    if ($connected) {
        try {
            $policy = Get-DlpCompliancePolicy -Identity $config.policyName -ErrorAction Stop
            Write-Ok   "  Policy:     $($policy.Name)"
            Write-Info "  Mode:       $($policy.Mode)"
            Write-Info "  Enabled:    $($policy.Enabled)"
            Write-Info "  Workload:   $($policy.Workload)"

            $rules = Get-DlpComplianceRule -Policy $config.policyName -ErrorAction SilentlyContinue
            if ($rules) {
                foreach ($r in $rules) {
                    Write-Info "  Rule:       $($r.Name) (Disabled=$($r.Disabled), BlockAccess=$($r.BlockAccess))"
                }
            }
            else { Write-Warn "  No rules found for this policy." }
        }
        catch {
            Write-Fail "  Policy '$($config.policyName)' not found."
        }
    }
}
elseif (-not $config.policyName) { Write-Warn "  No policyName in config." }
else { Write-Warn "  ExchangeOnlineManagement not installed. Skipping DLP check." }
Write-Host ""

# ── 6. GitHub Repository ────────────────────────────────────────────────────
Write-Host "── GitHub Repository ──────────────────────────────────" -ForegroundColor Cyan
if ($config.consumerRepo) {
    gh repo view $config.consumerRepo --json name,visibility,defaultBranchRef 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $repoInfo = gh repo view $config.consumerRepo --json name,visibility,defaultBranchRef 2>$null | ConvertFrom-Json
        Write-Ok   "  Repo:       $($config.consumerRepo)"
        Write-Info "  Visibility: $($repoInfo.visibility)"

        # List workflows
        Write-Info "  Workflows:"
        $wfList = gh workflow list --repo $config.consumerRepo --json name,state --limit 20 2>$null | ConvertFrom-Json
        if ($wfList) {
            foreach ($wf in $wfList) {
                $color = if ($wf.state -eq 'active') { 'Green' } else { 'Yellow' }
                Write-Host "    $($wf.name) [$($wf.state)]" -ForegroundColor $color
            }
        }
        else { Write-Warn "    No workflows found." }

        # Recent runs
        Write-Host ""
        Write-Info "  Recent workflow runs (last 10):"
        $runList = gh run list --repo $config.consumerRepo --limit 10 --json workflowName,status,conclusion,createdAt,databaseId 2>$null | ConvertFrom-Json
        if ($runList -and $runList.Count -gt 0) {
            foreach ($run in $runList) {
                $color = switch ($run.conclusion) {
                    'success' { 'Green' }
                    'failure' { 'Red' }
                    default   { 'Yellow' }
                }
                $time = if ($run.createdAt) { ([datetime]$run.createdAt).ToString('MM-dd HH:mm') } else { '???' }
                Write-Host "    [$time] $($run.workflowName) — $($run.conclusion) (ID: $($run.databaseId))" -ForegroundColor $color
            }
        }
        else { Write-Info "    No runs yet." }

        # Check secrets exist
        Write-Host ""
        Write-Info "  Secrets (existence check):"
        $secretList = gh secret list --repo $config.consumerRepo --json name 2>$null | ConvertFrom-Json
        if ($secretList) {
            $expectedSecrets = @('AZURE_TENANT_ID','AZURE_CLIENT_ID','AZURE_CLIENT_SECRET','PURVIEW_USER_ID')
            foreach ($s in $expectedSecrets) {
                $found = $secretList | Where-Object { $_.name -eq $s }
                if ($found) { Write-Ok   "    $s" }
                else        { Write-Fail "    $s — MISSING" }
            }
        }
        else { Write-Warn "    Could not list secrets (may not have permission)." }
    }
    else {
        Write-Fail "  Repo not found: $($config.consumerRepo)"
    }
}
else { Write-Warn "  No consumerRepo in config." }

Write-Host ""
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Magenta
Write-Host "  End of Diagnostic Report" -ForegroundColor Magenta
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Magenta
Write-Host ""
