# Testing Scripts

Fully automated end-to-end testing of the Purview Data Security GitHub Action.

> **Pre-Marketplace Testing:** This action does NOT need to be published to the GitHub Marketplace
> for testing. `Setup-GitHubLocal.ps1` embeds the action directly in the consumer repo and
> workflows reference it via `uses: ./`. No marketplace listing is required.

---

## Fresh E5 Tenant — First Steps

If this is a **new Microsoft 365 E5 tenant**, complete these steps before running any scripts:

1. Sign in to `https://compliance.microsoft.com` as **Global Admin** and accept terms.
2. Wait **24–72 hours** for the compliance workload to provision.
3. Run `.\Setup-TenantActivation.ps1` to verify readiness.

> **Licensing note:** The Purview DLP evaluation Graph API
> (`/dataSecurityAndGovernance/processContent`) may require the **M365 E5 Compliance** add-on
> in addition to standard M365 E5. If the action returns `403 Forbidden`, verify your tenant
> has the Compliance add-on license.

---

## Quick Start (Fully Automated)

```powershell
# 1. Install prerequisites (az, gh, node 20+, git) and authenticate:
az login
gh auth login

# 2. (Fresh tenant only) Verify compliance workload is ready:
.\Setup-TenantActivation.ps1

# 3. Run everything in one command (DLP policy already exists):
.\Run-All.ps1 -TestRepoName "purview-e2e-test" -SkipDlpSetup -SkipWait

# Full run including DLP policy creation (requires Compliance Admin browser auth for step 5):
.\Run-All.ps1 -TestRepoName "purview-e2e-test"
```

---

## Scripts

| Script | Purpose | Interactive? |
|--------|---------|-------------|
| `Check-Prerequisites.ps1` | Verify az, gh, node 20+, git, ExchangeOnlineManagement; licensing note | No |
| `Setup-TenantActivation.ps1` | Guide fresh E5 tenant compliance portal activation and verify readiness | Yes (browser auth) |
| `Setup-AzureApp.ps1` | Create Azure AD app registration, permissions, admin consent, find test user | No (`-NonInteractive`) |
| `Setup-ActionRepo.ps1` | Build and push action code to a public GitHub repo | No |
| `Setup-GitHubLocal.ps1` | Create consumer test repo with embedded action and 7 test workflows | No (with `-ClientSecret`) |
| `Setup-GitHub.ps1` | Alternative: create consumer repo referencing a separate action repo | No (with `-ClientSecret`) |
| `Setup-DLPPolicy.ps1` | Create DLP policy via Compliance PS (ThirdPartyApps scripted) | Yes (browser auth once) |
| `Run-Tests.ps1` | Trigger 6 dispatch test workflows via `gh workflow run` and report results | No |
| `Create-TestPR.ps1` | Create a PR to trigger the `test-pr-diff.yml` pull_request workflow | No |
| `Run-All.ps1` | **Master script** — chains all steps above in order (8 steps) | No (except DLP browser auth) |
| `Cleanup.ps1` | Remove Azure secrets, GitHub secrets, repos, app registration | No (with `-Force`) |

---

## Step-by-Step (Manual)

### 0. Fresh Tenant Activation (new tenants only)

```powershell
.\Setup-TenantActivation.ps1
```

Guides through the first-run activation at `https://compliance.microsoft.com` and verifies
the compliance workload is provisioned. Skip if the tenant is already activated.

### 1. Check Prerequisites

```powershell
.\Check-Prerequisites.ps1
```

Checks: Azure CLI, GitHub CLI, Node.js 20+, Git — all installed and authenticated.
Also shows ExchangeOnlineManagement module status and E5 Compliance licensing note.

### 2. Azure AD App Registration

```powershell
# Fully automated (auto-selects permissions and first E5 user):
.\Setup-AzureApp.ps1 -NonInteractive

# Specify a user explicitly (most reliable for automation):
.\Setup-AzureApp.ps1 -NonInteractive -UserId "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

# Specify tenant ID explicitly:
.\Setup-AzureApp.ps1 -NonInteractive -TenantId "11111111-..." -UserId "aaaaaaaa-..."
```

**Output:** Prints the client secret to the console (copy it — shown only once).
**Output:** Creates `scripts\config.json` with tenant ID, client ID, and user ID.

### 3. Build and Publish Action Repo

```powershell
.\Setup-ActionRepo.ps1
```

Runs `npm run all` (lint + test + build + package), creates a public GitHub repo, and pushes
the action code. **Skip with `-SkipActionRepo` in `Run-All.ps1`** if already done.

### 4. Create Consumer Test Repo

**Option A — Embed action locally (recommended for pre-marketplace testing):**

```powershell
.\Setup-GitHubLocal.ps1 -TestRepoName "purview-consumer-test" -ClientSecret "your-secret"
```

Workflows use `uses: ./` — no marketplace listing required.

**Option B — Reference a separate action repo:**

```powershell
.\Setup-GitHub.ps1 -TestRepoName "purview-consumer-test" -ClientSecret "your-secret"
```

Both options:
- Create a private GitHub repository with sample project files
- Deploy 7 test workflow YAML files
- Set the 5 required GitHub secrets (`AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `PURVIEW_USER_ID`, `ACTIONS_STEP_DEBUG`)

### 5. Configure DLP Policy

```powershell
.\Setup-DLPPolicy.ps1
# Or specify admin UPN to pre-fill the connect prompt:
.\Setup-DLPPolicy.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
```

Connects to Compliance PowerShell (browser auth required once) and **fully automates** policy
creation including the `ThirdPartyApps` location:

```powershell
New-DlpCompliancePolicy -Name "..." -ExchangeLocation All -ThirdPartyAppDlpLocation @{Name="All"} -Mode Enable
New-DlpComplianceRule   -Name "..." -Policy "..." -ContentContainsSensitiveInformation @{Name="Credit Card Number"; minCount="1"} -BlockAccess $true -BlockAccessScope All
```

**After creation:** Wait **30–60 minutes** for the policy to propagate before running tests that
expect `blocked` results.

If the tenant is fresh and you get a "not provisioned" error, run `.\Setup-TenantActivation.ps1`
and wait 24–72 hours for the compliance workload to provision.

### 6. Run Tests (dispatch workflows)

```powershell
.\Run-Tests.ps1
```

Triggers all 6 `workflow_dispatch` test workflows via `gh workflow run`, polls for completion,
and prints a pass/fail table.

Options:
```powershell
# Run specific workflows only:
.\Run-Tests.ps1 -WorkflowNames @("test-allowed.yml", "test-audit-only.yml")

# Extend timeout (default 15 min per workflow):
.\Run-Tests.ps1 -TimeoutMinutes 25
```

### 7. Run PR Diff Test

```powershell
.\Create-TestPR.ps1
```

Creates a PR with synthetic credit card content in the consumer repo to trigger the
`test-pr-diff.yml` pull_request workflow. Polls for the run to complete and reports
the result. Closes and deletes the test branch when done (use `-KeepPR` to leave it open).

### 8. Cleanup

```powershell
# Remove secrets, repos, and app registration:
.\Cleanup.ps1 -DeleteApp -DeleteRepo -DeletePolicy -Force
```

---

## Test Workflows

7 workflow templates are deployed to the consumer repo under `.github/workflows/`:

| File | Trigger | Expected Result | Notes |
|------|---------|-----------------|-------|
| `test-allowed.yml` | `workflow_dispatch` | `action-taken: allowed` | Benign content, no DLP match |
| `test-blocked.yml` | `workflow_dispatch` | `action-taken: blocked` | Credit card number, DLP policy must be propagated |
| `test-audit-only.yml` | `workflow_dispatch` | `action-taken: audit-only` | No `user-id`, guest path |
| `test-user-map.yml` | `workflow_dispatch` | `scopes-applicable: true` or `audit-only` | GitHub-to-Azure user map |
| `test-chunking.yml` | `workflow_dispatch` | `chunks-processed > 1` | ~10KB content, 1KB chunk size |
| `test-fail-on-block.yml` | `workflow_dispatch` | Scan step `outcome: failure` | `fail-on-block: true` with credit card |
| `test-pr-diff.yml` | `pull_request` | Depends on PR content | Use `.\Create-TestPR.ps1` to trigger |

---

## Configuration File (`config.json`)

Created automatically by `Setup-AzureApp.ps1`. Updated by subsequent scripts.

```json
{
  "tenantId": "...",
  "clientId": "...",
  "appObjectId": "...",
  "userId": "...",
  "userUpn": "...",
  "permissionNames": ["InformationProtectionPolicy.Read.All", "..."],
  "actionRepo": "org/PurviewGithubActions",
  "consumerRepo": "org/purview-consumer-test",
  "policyName": "Test - Block Credit Cards in GitHub",
  "createdAt": "2026-01-01T00:00:00Z"
}
```

> **Security:** `config.json` never stores the client secret. The secret is set directly as a
> GitHub repository secret by the setup scripts.

---

## Pre-Marketplace Action Testing

The action does **not** need to be published to the GitHub Marketplace to test it. Two approaches:

| Approach | Script | Workflow Reference | Notes |
|----------|--------|-------------------|-------|
| Embed locally (recommended) | `Setup-GitHubLocal.ps1` | `uses: ./` | Action code + `dist/` copied into consumer repo |
| Public action repo | `Setup-ActionRepo.ps1` + `Setup-GitHub.ps1` | `uses: org/repo@main` | Action must be in a public GitHub repo |

Both work without any marketplace listing. The `uses: ./` approach is simpler for
pre-publish testing since no separate public repo is needed.

---

## Unit Tests

The action's TypeScript source is covered by Jest unit tests (145 tests, ≥90% coverage).

```powershell
# Run from the repo root (not scripts/):
npm test -- --coverage
```

CI enforces coverage thresholds on every push via `.github/workflows/ci.yml`.
