# Testing Guide: Purview Data Security GitHub Action

This document covers end-to-end testing of the Purview Data Security GitHub Action against a real Azure test tenant with Microsoft Purview.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Azure AD App Registration](#2-azure-ad-app-registration)
3. [Grant Microsoft Graph API Permissions](#3-grant-microsoft-graph-api-permissions)
4. [Create a Test User](#4-create-a-test-user)
5. [Configure a DLP Policy in Purview](#5-configure-a-dlp-policy-in-purview)
6. [Publish the Action to a GitHub Repository](#6-publish-the-action-to-a-github-repository)
7. [Configure GitHub Repository Secrets](#7-configure-github-repository-secrets)
8. [Test Workflows](#8-test-workflows)
9. [Expected Results by Scenario](#9-expected-results-by-scenario)
10. [Verifying Results in Purview](#10-verifying-results-in-purview)
11. [Debugging](#11-debugging)
12. [Troubleshooting](#12-troubleshooting)
13. [Cleanup](#13-cleanup)

---

## 1. Prerequisites

Before testing, ensure you have:

| Requirement | Details |
|------------|---------|
| Azure test tenant | An Azure AD / Entra ID tenant you control. A [free developer tenant](https://developer.microsoft.com/en-us/microsoft-365/dev-program) works. |
| Microsoft 365 E5 or E5 Compliance license | Required for Microsoft Purview DLP. Assign to at least one test user. The developer tenant includes E5. |
| Global Admin or Compliance Admin role | Needed to create DLP policies and grant Graph API permissions. |
| GitHub account | To create a test repository and configure the action. |
| Node.js 20+ | For local development and building the action. |
| Git | To push the action code to the test repository. |

---

## 2. Azure AD App Registration

### 2.1 Create the App Registration

1. Go to [Azure Portal > Entra ID > App Registrations](https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade).
2. Click **New registration**.
3. Fill in:
   - **Name**: `Purview GitHub Action (Test)`
   - **Supported account types**: "Accounts in this organizational directory only (Single tenant)"
   - **Redirect URI**: Leave blank (not needed for client credentials).
4. Click **Register**.
5. Record these values:

| Value | Where to Find | GitHub Secret Name |
|-------|--------------|-------------------|
| **Application (client) ID** | Overview page | `AZURE_CLIENT_ID` |
| **Directory (tenant) ID** | Overview page | `AZURE_TENANT_ID` |

### 2.2 Create a Client Secret

1. In the app registration, go to **Certificates & secrets > Client secrets**.
2. Click **New client secret**.
3. Description: `github-action-test`, Expiry: 6 months (or your preference).
4. Click **Add**.
5. **Copy the Value immediately** (it won't be shown again).

| Value | GitHub Secret Name |
|-------|-------------------|
| **Client secret Value** | `AZURE_CLIENT_SECRET` |

---

## 3. Grant Microsoft Graph API Permissions

### 3.1 Add API Permissions

1. In the app registration, go to **API permissions**.
2. Click **Add a permission > Microsoft Graph > Application permissions**.
3. Search for and add each of the following:

| Permission | Purpose |
|------------|---------|
| `InformationProtectionPolicy.Read.All` | Read DLP policies (Protection Scopes) |
| `InformationProtectionContent.Write.All` | Submit content for DLP evaluation (Process Content) |
| `InformationProtectionContent.Sign.All` | Content activity / audit logging |

> **Note:** The exact permission names may vary depending on your tenant's Purview API version. If the above permissions are not available, look for:
> - `ProtectionScopes.Compute.All`
> - `Content.Process.All`
> - `ContentActivity.Write`
>
> These are the permissions the Graph API endpoints require. Check the [Microsoft Graph permissions reference](https://learn.microsoft.com/en-us/graph/permissions-reference) for the latest names.

### 3.2 Grant Admin Consent

1. Still on the API permissions page, click **Grant admin consent for [Your Tenant]**.
2. Confirm by clicking **Yes**.
3. All permissions should show a green checkmark under "Status".

**Verification:** The status column should show "Granted for [Your Tenant]" for every permission.

---

## 4. Create a Test User

You need an Azure AD user whose ID you'll pass to the action. This user must have a Microsoft 365 E5 (or E5 Compliance) license assigned.

### 4.1 Create or Identify a User

1. Go to [Azure Portal > Entra ID > Users](https://entra.microsoft.com/#view/Microsoft_AAD_UsersManagementMenuBlade/AllUsers).
2. Either use an existing licensed user or create a new one:
   - **Display name**: `Purview Test User`
   - **User principal name**: `purviewtest@yourtenant.onmicrosoft.com`
3. Assign an **E5 license** to the user (Users > [user] > Licenses > Add assignment).
4. Record the user's **Object ID** (a GUID found on the user's Overview page).

| Value | GitHub Secret Name |
|-------|-------------------|
| **User Object ID** (GUID) | `PURVIEW_USER_ID` |

### 4.2 Note the App Location ID

The `app-location` input should be a value that matches a location in your DLP policy. For simplicity, use your **app registration's Application (client) ID** — the same value as `AZURE_CLIENT_ID`.

| Value | Workflow Input |
|-------|---------------|
| **Application (client) ID** | `app-location` |

---

## 5. Configure a DLP Policy in Purview

You need at least one DLP policy that will match the content you send. This is the critical step that determines whether the action gets "allowed", "blocked", or "audit-only" responses.

### 5.1 Create a DLP Policy (Block on Credit Card Numbers)

1. Go to [Microsoft Purview Compliance Portal](https://compliance.microsoft.com) > **Data loss prevention > Policies**.
2. Click **Create policy**.
3. Choose template: **Financial > U.S. Financial Data** (or start from a custom policy).
4. Name: `Test - Block Credit Cards in GitHub`
5. Configure locations:
   - Under **Locations**, select **Third-party apps** (or "Devices" if Third-party apps is not listed).
   - If prompted for specific apps, add your app registration's Application ID.
6. Configure rules:
   - **Low volume rule**: Condition = "Content contains Credit Card Number", Action = **Block access**.
   - **High volume rule**: Same pattern, also block.
7. Set the policy mode to **Turn on the policy** (not "test it first" — we want enforcement).
8. Click **Submit** / **Create**.

> **Important:** DLP policy propagation can take **up to 1 hour** after creation. Wait before testing.

### 5.2 Create a DLP Policy (Allow/Audit on General Content)

For testing the "allowed" path, you may not need a separate policy — any content that doesn't match a blocking rule will result in "allowed" if scopes apply, or "audit-only" if they don't.

### 5.3 Verify Policy is Active

1. Go to **DLP > Policies** and confirm the policy status is **On**.
2. Wait at least 30-60 minutes for policy propagation.

---

## 6. Publish the Action to a GitHub Repository

### 6.1 Create a Test Repository

1. Create a new GitHub repository (private is fine for testing): `purview-action-test`.
2. Push the action code:

```bash
cd d:\GithubActionPurview

# Initialize git if not already done
git init
git remote add origin https://github.com/YOUR_ORG/purview-action-test.git

# Build and package
npm run build
npm run package

# Commit everything
git add -A
git commit -m "Initial commit: Purview Data Security GitHub Action"
git push -u origin main
```

### 6.2 Create a Consumer Repository

Create a **second** repository to consume the action. This represents the repository whose content will be scanned.

1. Create: `purview-action-consumer-test`
2. Clone it locally.

This separation lets you test the action from a real workflow trigger (PR, push, custom content).

> **Alternative:** You can reference the action from the same repository using `uses: ./` in your workflow file instead of publishing separately. See the test workflows below for examples of both approaches.

---

## 7. Configure GitHub Repository Secrets

In the **consumer repository** (or the same repo if using `uses: ./`), configure these secrets:

1. Go to **Settings > Secrets and variables > Actions > New repository secret**.
2. Add each secret:

| Secret Name | Value |
|-------------|-------|
| `AZURE_TENANT_ID` | Your Azure AD Tenant ID (GUID) |
| `AZURE_CLIENT_ID` | Your App Registration's Application ID (GUID) |
| `AZURE_CLIENT_SECRET` | The client secret value you created |
| `PURVIEW_USER_ID` | The Object ID (GUID) of your test user |

---

## 8. Test Workflows

Create these workflow files in the consumer repository under `.github/workflows/`.

### Test 1: Custom Content — Expect ALLOWED

This sends benign content that should not trigger any DLP policy.

```yaml
# .github/workflows/test-allowed.yml
name: 'Test: Custom Content - Allowed'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (expect allowed)
        id: scan
        uses: YOUR_ORG/purview-action-test@main  # or use: ./
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: 'This is a completely benign test string with no sensitive info.'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify outputs
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Correlation ID: ${{ steps.scan.outputs.correlation-id }}"
          echo "Policy result: ${{ steps.scan.outputs.policy-result }}"
```

### Test 2: Custom Content — Expect BLOCKED

This sends content containing a fake credit card number that should trigger the DLP policy.

```yaml
# .github/workflows/test-blocked.yml
name: 'Test: Custom Content - Blocked'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (expect blocked)
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: |
            Customer payment details:
            Credit Card: 4111-1111-1111-1111
            Expiry: 12/2025
            Name: John Doe
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'false'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify blocked
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Expected: blocked"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          if [ "${{ steps.scan.outputs.action-taken }}" = "blocked" ]; then
            echo "SUCCESS: Content was correctly blocked"
          else
            echo "UNEXPECTED: Content was not blocked. Check DLP policy."
          fi
```

> **Note:** `fail-on-block` is set to `false` here so the workflow completes successfully and you can inspect outputs. Set it to `true` to test the failure path.

### Test 3: Guest / Audit-Only Mode (No User ID)

This tests the guest user path where no Azure AD user is provided.

```yaml
# .github/workflows/test-audit-only.yml
name: 'Test: Audit Only (Guest User)'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (guest audit)
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          # user-id intentionally omitted
          content-source: 'custom'
          custom-content: 'Testing guest user audit path'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify audit-only
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Expected: audit-only"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          if [ "${{ steps.scan.outputs.action-taken }}" = "audit-only" ]; then
            echo "SUCCESS: Guest audit path worked correctly"
          fi
```

### Test 4: PR Diff Scanning

This tests scanning actual PR diff content. Trigger it by opening a PR.

```yaml
# .github/workflows/test-pr-diff.yml
name: 'Test: PR Diff Scanning'
on:
  pull_request:
    types: [opened, synchronize]

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    permissions:
      pull-requests: read
      contents: read
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan PR Diff
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'pr-diff'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub PR Scanner'
          app-version: '1.0.0'
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}

      - name: Show results
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
```

**To test this:**
1. Create a branch: `git checkout -b test/sensitive-data`
2. Add a file `test-data.txt` with a fake credit card number: `4111-1111-1111-1111`
3. Push the branch and open a PR.
4. The workflow should trigger and the action should detect the sensitive content.

### Test 5: GitHub-to-Azure User Mapping

This tests the user mapping feature where a GitHub actor is resolved to an Azure AD user.

```yaml
# .github/workflows/test-user-map.yml
name: 'Test: User Mapping'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (user map)
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          # user-id intentionally omitted — resolved from map
          github-to-azure-user-map: '{"YOUR_GITHUB_USERNAME": "${{ secrets.PURVIEW_USER_ID }}"}'
          content-source: 'custom'
          custom-content: 'Testing user mapping resolution'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify scoped evaluation
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "If scopes-applicable is true, user mapping worked correctly"
```

Replace `YOUR_GITHUB_USERNAME` with your actual GitHub username.

### Test 6: Multi-Chunk Content

This tests content chunking with a small chunk size.

```yaml
# .github/workflows/test-chunking.yml
name: 'Test: Multi-Chunk Content'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Generate large content
        id: content
        run: |
          # Generate ~10KB of text (will be split into multiple 1KB chunks)
          python3 -c "print('This is test content line. ' * 500)" > /tmp/content.txt
          CONTENT=$(cat /tmp/content.txt)
          echo "content<<HEREDOC" >> $GITHUB_OUTPUT
          echo "$CONTENT" >> $GITHUB_OUTPUT
          echo "HEREDOC" >> $GITHUB_OUTPUT

      - name: Purview Scan (multi-chunk)
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: ${{ steps.content.outputs.content }}
          chunk-size-kb: '1'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify chunks
        if: always()
        run: |
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Expected: multiple chunks (>1)"
          CHUNKS="${{ steps.scan.outputs.chunks-processed }}"
          if [ "$CHUNKS" -gt 1 ]; then
            echo "SUCCESS: Content was split into $CHUNKS chunks"
          else
            echo "UNEXPECTED: Only $CHUNKS chunk(s) processed"
          fi
```

### Test 7: fail-on-block Behavior

This verifies the action fails the workflow when `fail-on-block: true` and content is blocked.

```yaml
# .github/workflows/test-fail-on-block.yml
name: 'Test: Fail on Block'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (should fail)
        id: scan
        uses: YOUR_ORG/purview-action-test@main
        continue-on-error: true
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: 'Credit Card: 4111-1111-1111-1111'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify step failed
        run: |
          echo "Step outcome: ${{ steps.scan.outcome }}"
          if [ "${{ steps.scan.outcome }}" = "failure" ]; then
            echo "SUCCESS: Action correctly failed on block"
          else
            echo "UNEXPECTED: Action did not fail. Outcome: ${{ steps.scan.outcome }}"
          fi
```

---

## 9. Expected Results by Scenario

| Test | `action-taken` | `scopes-applicable` | `chunks-processed` | Notes |
|------|---------------|---------------------|--------------------|----|
| Benign custom content + valid user | `allowed` | `true` | `1` | No DLP rules match |
| Credit card in custom content + valid user | `blocked` | `true` | `1` | DLP credit card rule triggers |
| No user-id provided | `audit-only` | `false` | `1` | Guest user, Content Activity only |
| Valid user but no matching DLP scopes | `audit-only` | `false` | `1` | Protection Scopes returns empty |
| Large content + small chunk-size-kb | `allowed` or `blocked` | `true` | `>1` | Depends on content |
| PR diff with sensitive data | `blocked` | `true` | `>=1` | Depends on diff size |

---

## 10. Verifying Results in Purview

### 10.1 Activity Explorer

1. Go to [Purview Compliance Portal](https://compliance.microsoft.com) > **Data loss prevention > Activity explorer**.
2. Filter by:
   - **Date range**: Last 24 hours
   - **Activity type**: "DLP policy matched" or "DLP rule matched"
   - **User**: Your test user's UPN
3. You should see entries corresponding to your test runs.

### 10.2 DLP Alerts

1. Go to **Data loss prevention > Alerts**.
2. Look for alerts triggered by your test policy.
3. Click into an alert to see:
   - Which policy matched
   - What sensitive info types were detected
   - The app location that reported the activity

### 10.3 Audit Log

1. Go to [Purview Compliance Portal](https://compliance.microsoft.com) > **Audit > Audit log search**.
2. Search for activities by your test user.
3. Content Activity calls should appear as audit entries.

> **Note:** Audit log entries may take up to 30 minutes to appear.

---

## 11. Debugging

### 11.1 Enable Debug Logging

To see detailed debug output from the action (API request/response details, internal state transitions), add the `ACTIONS_STEP_DEBUG` secret:

1. Go to your repository **Settings > Secrets and variables > Actions**.
2. Add a new secret:
   - **Name**: `ACTIONS_STEP_DEBUG`
   - **Value**: `true`
3. Re-run the workflow. The action's debug-level log lines will now appear in the workflow log.

### 11.2 Inspecting the Job Summary

After each run, go to the workflow run page and scroll down to the **Job Summary** section. The action writes a markdown summary table with:
- Action taken
- Scopes applicable
- Chunks processed / blocked
- Correlation ID

### 11.3 Using the Correlation ID

Each run produces a **correlation-id** output. Use this to trace the request through Purview:
1. Copy the correlation ID from the workflow output.
2. In Purview's Activity Explorer or Audit Log, search/filter by this ID.
3. All API calls for that run share the same correlation ID.

### 11.4 Local Testing (Without GitHub Actions)

You can test the core logic locally by calling the orchestrator directly. Create a file `test-local.ts`:

```typescript
import { ClientCredentialsTokenProvider } from './src/auth/graphAuth';
import { GraphClient } from './src/api/graphClient';
import { ProtectionScopesClient } from './src/api/protectionScopes';
import { ProcessContentClient } from './src/api/processContent';
import { ContentActivityClient } from './src/api/contentActivity';
import { Orchestrator, OrchestratorConfig } from './src/orchestrator';

// Minimal logger for local testing
const logger = {
  debug: (m: string) => console.log(`[DEBUG] ${m}`),
  info: (m: string) => console.log(`[INFO] ${m}`),
  warning: (m: string) => console.warn(`[WARN] ${m}`),
  error: (m: string) => console.error(`[ERROR] ${m}`),
  notice: (m: string) => console.log(`[NOTICE] ${m}`),
  startGroup: (n: string) => console.log(`--- ${n} ---`),
  endGroup: () => console.log('---'),
};

async function main() {
  const tenantId = process.env.AZURE_TENANT_ID!;
  const clientId = process.env.AZURE_CLIENT_ID!;
  const clientSecret = process.env.AZURE_CLIENT_SECRET!;
  const userId = process.env.PURVIEW_USER_ID!;

  const tokenProvider = new ClientCredentialsTokenProvider(
    tenantId, clientId, clientSecret, logger, fetch,
  );
  const graphClient = new GraphClient(tokenProvider, logger, fetch);
  const scopes = new ProtectionScopesClient(graphClient, logger);
  const process = new ProcessContentClient(graphClient, logger);
  const activity = new ContentActivityClient(graphClient, logger);

  // Simple collector that returns custom content
  const collector = {
    collect: async () => [{ source: 'custom', name: 'test', data: 'Test content here' }],
  };

  const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);

  const config: OrchestratorConfig = {
    userId,
    contentSource: 'custom',
    filePatterns: '',
    customContent: 'Test content here',
    chunkSizeKB: 4,
    appName: 'Local Test',
    appVersion: '1.0.0',
    appLocation: clientId,
    appLocationType: 'application',
    activityType: 'uploadText',
    failOnBlock: false,
  };

  const result = await orchestrator.run(config);
  console.log('\n=== RESULT ===');
  console.log(JSON.stringify(result, null, 2));
}

main().catch(console.error);
```

Run it with:
```bash
# Set environment variables
set AZURE_TENANT_ID=your-tenant-id
set AZURE_CLIENT_ID=your-client-id
set AZURE_CLIENT_SECRET=your-client-secret
set PURVIEW_USER_ID=your-user-id

# Compile and run
npx ts-node test-local.ts
```

---

## 12. Troubleshooting

### Authentication Errors

| Error | Cause | Fix |
|-------|-------|-----|
| `Authentication failed (401)` | Invalid client ID or secret | Verify `AZURE_CLIENT_ID` and `AZURE_CLIENT_SECRET` are correct. Regenerate the secret if expired. |
| `Authentication failed (403)` | Insufficient permissions | Grant the required Graph API permissions and admin consent (see Section 3). |
| `AADSTS700016: Application not found` | Wrong tenant ID or client ID | Verify `AZURE_TENANT_ID` matches the tenant where the app is registered. |
| `AADSTS7000218: Request body must contain client_assertion or client_secret` | Secret not passed correctly | Ensure `AZURE_CLIENT_SECRET` is set as a GitHub secret and referenced with `${{ secrets.AZURE_CLIENT_SECRET }}`. |

### API Errors

| Error | Cause | Fix |
|-------|-------|-----|
| `Graph API error: 402` | Purview license not available | Assign an E5 or E5 Compliance license to the test user. The action will gracefully fall through to audit-only mode. |
| `Graph API error: 404` | API endpoint not found | Verify your tenant has Purview DLP capabilities enabled. Check that the Graph API version is v1.0. |
| `Graph API error: 429` | Rate limited | The action retries automatically with exponential backoff. If persistent, reduce content size or add delays between test runs. |
| `Network error after retries` | Connectivity issues | Check that the runner can reach `login.microsoftonline.com` and `graph.microsoft.com`. |

### Policy Not Triggering

| Symptom | Cause | Fix |
|---------|-------|-----|
| Content with credit cards returns `allowed` | Policy not propagated yet | Wait up to 1 hour after creating/modifying the DLP policy. |
| Content with credit cards returns `audit-only` | Scopes not applicable | Verify the app-location matches the policy's location configuration. Check that the policy targets "Third-party apps". |
| `scopes-applicable` is always `false` | Policy not targeting the app | In the DLP policy, ensure the location includes your application ID. |
| `action-taken` is `audit-only` with valid user | 402 from Protection Scopes | The user needs an E5 license. Check debug logs for 402 warnings. |

### Content Collection Issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| `0 chunks processed` on PR diff | No PR context | Ensure the workflow triggers on `pull_request` events and the `GITHUB_TOKEN` is available. |
| `0 chunks processed` on push diff | No push context | Ensure the workflow triggers on `push` events. |
| Empty content collected | File patterns don't match | Check the `file-patterns` input. Default is `**/*`. |

---

## 13. Cleanup

After testing, clean up Azure resources to avoid security risks:

### 13.1 Revoke the Client Secret

1. Go to your app registration > **Certificates & secrets**.
2. Delete the test client secret.

### 13.2 Remove GitHub Secrets

1. Go to your test repository > **Settings > Secrets and variables > Actions**.
2. Delete all test secrets (`AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `PURVIEW_USER_ID`, `ACTIONS_STEP_DEBUG`).

### 13.3 Disable/Delete the DLP Policy

1. Go to Purview > **DLP > Policies**.
2. Turn off or delete the test policy.

### 13.4 Delete the App Registration (Optional)

1. Go to Entra ID > **App Registrations**.
2. Select the test app > **Delete**.

---

## Quick Reference: All Secrets and Inputs

| GitHub Secret | Source | Required |
|---------------|--------|----------|
| `AZURE_TENANT_ID` | Entra ID > App registration > Overview > Directory (tenant) ID | Yes |
| `AZURE_CLIENT_ID` | Entra ID > App registration > Overview > Application (client) ID | Yes |
| `AZURE_CLIENT_SECRET` | Entra ID > App registration > Certificates & secrets | Yes |
| `PURVIEW_USER_ID` | Entra ID > Users > [user] > Overview > Object ID | For non-guest tests |
| `ACTIONS_STEP_DEBUG` | Set to `true` for verbose logging | No, debugging only |

| Workflow Input | Value for Testing | Notes |
|----------------|-------------------|-------|
| `app-location` | Same as `AZURE_CLIENT_ID` | Must match DLP policy location |
| `app-location-type` | `application` | Matches the app registration |
| `content-source` | `custom` | Easiest for manual testing |
| `chunk-size-kb` | `4` (default) or `1` (to force chunking) | |
| `fail-on-block` | `false` for inspection, `true` for CI gating | |
| `activity-type` | `uploadText` | Default for text content |
