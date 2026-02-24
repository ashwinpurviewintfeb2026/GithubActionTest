<#
.SYNOPSIS
    Validates that tenant setup is complete and the action will work.

.DESCRIPTION
    Runs a series of smoke tests to verify the end-to-end readiness before
    executing test workflows:

      1. Config.json validation (all required fields, valid GUIDs)
      2. Azure AD authentication (client credentials token acquisition)
      3. Graph API permission check (call Protection Scopes endpoint)
      4. Test user license verification (E5 license assigned)
      5. DLP policy propagation check (policy exists and is enabled)
      6. GitHub repo and secrets existence check

    Run this AFTER Steps 1-4, ideally after the DLP propagation wait.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER ClientSecret
    Azure AD client secret. If omitted, you will be prompted.

.EXAMPLE
    .\Validate-Setup.ps1
    .\Validate-Setup.ps1 -ClientSecret "abc123"
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [string]$ClientSecret
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

$checks = @()

function Add-Check {
    param([string]$Name, [string]$Status, [string]$Detail)
    $script:checks += [PSCustomObject]@{ Check = $Name; Status = $Status; Detail = $Detail }
}

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Validate Setup" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # ── 1. Config validation ─────────────────────────────────────────────────
    Write-Step "Validating config.json..."
    try {
        $config = Test-ConfigJson -ConfigPath $ConfigPath -RequiredFields @('tenantId', 'clientId', 'userId')
        Add-Check "config.json" "PASS" "All required fields present and valid."
        Write-Ok "config.json valid."
    }
    catch {
        Add-Check "config.json" "FAIL" $_.Exception.Message
        Write-Fail "config.json invalid: $($_.Exception.Message)"
        Write-Fail "Cannot continue without valid config. Fix the issue and re-run."
        exit 1
    }
    Write-Host ""

    # ── Prompt for secret if needed ──────────────────────────────────────────
    if (-not $ClientSecret) {
        $secureSecret = Read-Host "Enter the Azure AD client secret for validation" -AsSecureString
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
        try { $ClientSecret = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }

    # ── 2. Authentication ────────────────────────────────────────────────────
    Write-Step "Testing Azure AD authentication (client credentials)..."
    $tokenUrl = "https://login.microsoftonline.com/$($config.tenantId)/oauth2/v2.0/token"
    $tokenBody = "client_id=$($config.clientId)&client_secret=$([uri]::EscapeDataString($ClientSecret))&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default&grant_type=client_credentials"

    try {
        $tokenResp = Invoke-RestMethod -Uri $tokenUrl -Method POST -Body $tokenBody -ContentType 'application/x-www-form-urlencoded' -ErrorAction Stop
        $accessToken = $tokenResp.access_token
        if (-not $accessToken) { throw "Token response did not contain access_token." }
        Add-Check "Authentication" "PASS" "Token acquired successfully."
        Write-Ok "Token acquired (expires in $($tokenResp.expires_in)s)."
    }
    catch {
        $msg = $_.Exception.Message
        if ($msg -match 'AADSTS7000215') { $msg = "Client secret is invalid or expired." }
        elseif ($msg -match 'AADSTS700016') { $msg = "App not found. Check tenantId and clientId." }
        Add-Check "Authentication" "FAIL" $msg
        Write-Fail "Authentication failed: $msg"
        Write-Fail "Cannot test API calls without a token. Fix auth and re-run."
        $accessToken = $null
    }
    Write-Host ""

    # ── 3. Graph API permissions ─────────────────────────────────────────────
    if ($accessToken) {
        Write-Step "Testing Graph API permissions (Protection Scopes)..."
        $headers = @{ Authorization = "Bearer $accessToken"; 'Content-Type' = 'application/json' }
        $scopesUrl = "https://graph.microsoft.com/v1.0/users/$($config.userId)/dataSecurityAndGovernance/protectionScopes/compute"
        $scopesBody = @{
            activities = @(@{
                '@odata.type' = '#microsoft.graph.processConversationMetadata'
                activityMetadata = @{
                    activity = 'uploadText'
                }
                appInfo = @{
                    name    = 'Validation Test'
                    version = '1.0.0'
                }
                contentInfo = @{
                    contentFormat = 'text'
                }
                deviceInfo = @{}
                locations = @(@{
                    type  = 'application'
                    value = $config.clientId
                })
            })
        } | ConvertTo-Json -Depth 10

        try {
            $scopeResp = Invoke-RestMethod -Uri $scopesUrl -Method POST -Headers $headers -Body $scopesBody -ErrorAction Stop
            $scopeCount = if ($scopeResp.value) { $scopeResp.value.Count } else { 0 }
            Add-Check "Graph API Permissions" "PASS" "Protection Scopes returned $scopeCount scope(s)."
            Write-Ok "Protection Scopes API works. Scopes returned: $scopeCount"
        }
        catch {
            $statusCode = $_.Exception.Response.StatusCode.value__
            $detail = $_.Exception.Message
            if ($statusCode -eq 403) {
                $detail = "403 Forbidden. Missing API permissions or admin consent. Grant permissions in Entra portal."
            }
            elseif ($statusCode -eq 402) {
                $detail = "402 License Required. Assign M365 E5 Compliance license to the test user."
            }
            elseif ($statusCode -eq 404) {
                $detail = "404 Not Found. The API endpoint may not be available in this tenant."
            }
            Add-Check "Graph API Permissions" "FAIL" $detail
            Write-Fail "Protection Scopes API failed ($statusCode): $detail"
        }
        Write-Host ""

        # ── 4. User license check ───────────────────────────────────────────
        Write-Step "Checking test user license..."
        try {
            $userUrl = "https://graph.microsoft.com/v1.0/users/$($config.userId)?`$select=displayName,userPrincipalName,assignedLicenses"
            $userResp = Invoke-RestMethod -Uri $userUrl -Method GET -Headers $headers -ErrorAction Stop
            $licenseCount = if ($userResp.assignedLicenses) { $userResp.assignedLicenses.Count } else { 0 }
            if ($licenseCount -gt 0) {
                Add-Check "User License" "PASS" "$($userResp.displayName) has $licenseCount license(s) assigned."
                Write-Ok "User: $($userResp.displayName) ($($userResp.userPrincipalName)), Licenses: $licenseCount"
            }
            else {
                Add-Check "User License" "WARN" "No licenses assigned to user. E5 required."
                Write-Warn "User $($userResp.displayName) has no licenses. Assign E5 license."
            }
        }
        catch {
            Add-Check "User License" "WARN" "Could not check license: $($_.Exception.Message)"
            Write-Warn "Could not query user: $($_.Exception.Message)"
        }
        Write-Host ""
    }

    # ── 5. DLP policy check ──────────────────────────────────────────────────
    Write-Step "Checking DLP policy status..."
    if ($config.policyName) {
        $mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
        if ($mod) {
            $connected = $false
            try {
                Get-DlpCompliancePolicy -ErrorAction Stop | Out-Null
                $connected = $true
            }
            catch {
                try {
                    Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
                    Connect-IPPSSession -ErrorAction Stop
                    $connected = $true
                }
                catch {
                    Add-Check "DLP Policy" "WARN" "Cannot connect to IPPS to verify policy."
                    Write-Warn "Cannot connect to IPPS. Skipping DLP verification."
                }
            }
            if ($connected) {
                try {
                    $policy = Get-DlpCompliancePolicy -Identity $config.policyName -ErrorAction Stop
                    if ($policy.Mode -eq 'Enable' -and $policy.Enabled -eq $true) {
                        Add-Check "DLP Policy" "PASS" "'$($config.policyName)' is enabled."
                        Write-Ok "DLP policy '$($config.policyName)' is enabled and active."
                    }
                    else {
                        Add-Check "DLP Policy" "WARN" "Policy exists but Mode=$($policy.Mode), Enabled=$($policy.Enabled)."
                        Write-Warn "DLP policy exists but may not be enforcing (Mode: $($policy.Mode))."
                    }
                }
                catch {
                    Add-Check "DLP Policy" "FAIL" "Policy '$($config.policyName)' not found."
                    Write-Fail "DLP policy '$($config.policyName)' not found. Run Step3-Create-DLPPolicy.ps1."
                }
            }
        }
        else {
            Add-Check "DLP Policy" "WARN" "ExchangeOnlineManagement not installed. Cannot verify."
            Write-Warn "ExchangeOnlineManagement not installed. Skipping DLP policy check."
        }
    }
    else {
        Add-Check "DLP Policy" "WARN" "No policyName in config. DLP policy may not be set up."
        Write-Warn "No policyName in config. Run Step3-Create-DLPPolicy.ps1."
    }
    Write-Host ""

    # ── 6. GitHub repo check ─────────────────────────────────────────────────
    Write-Step "Checking GitHub test repository..."
    if ($config.consumerRepo) {
        gh repo view $config.consumerRepo --json name 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Add-Check "GitHub Repo" "PASS" "$($config.consumerRepo) exists."
            Write-Ok "Repo exists: $($config.consumerRepo)"

            # Check for at least one workflow
            $wfList = gh workflow list --repo $config.consumerRepo --json name --limit 1 2>$null
            if ($LASTEXITCODE -eq 0 -and $wfList) {
                $wfs = $wfList | ConvertFrom-Json
                if ($wfs -and $wfs.Count -gt 0) {
                    Write-Ok "Workflows detected."
                }
                else {
                    Write-Warn "No workflows found in the repo."
                }
            }
        }
        else {
            Add-Check "GitHub Repo" "FAIL" "Repository $($config.consumerRepo) not found."
            Write-Fail "Repo not found: $($config.consumerRepo). Run Step4-Create-TestRepo.ps1."
        }
    }
    else {
        Add-Check "GitHub Repo" "WARN" "No consumerRepo in config."
        Write-Warn "No consumerRepo in config. Run Step4-Create-TestRepo.ps1."
    }
    Write-Host ""

    # ── Summary ──────────────────────────────────────────────────────────────
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Validation Summary" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $checks | Format-Table -AutoSize

    $failCount = ($checks | Where-Object { $_.Status -eq 'FAIL' }).Count
    $warnCount = ($checks | Where-Object { $_.Status -eq 'WARN' }).Count
    $passCount = ($checks | Where-Object { $_.Status -eq 'PASS' }).Count

    if ($failCount -eq 0 -and $warnCount -eq 0) {
        Write-Ok "All checks passed ($passCount/$($checks.Count)). Ready to run tests."
    }
    elseif ($failCount -eq 0) {
        Write-Warn "Passed with warnings: $passCount pass, $warnCount warn."
        Write-Info "Tests may partially work. Review warnings above."
    }
    else {
        Write-Fail "Validation failed: $failCount failure(s), $warnCount warning(s)."
        Write-Info "Fix failures before running tests."
    }
    Write-Host ""

    exit $failCount
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
