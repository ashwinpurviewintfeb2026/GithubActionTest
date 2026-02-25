/**
 * main.ts - Composition root. The ONLY file that imports @actions/core and @actions/github.
 * Intentionally thin. NOT unit tested (covered by E2E only).
 */
import * as core from '@actions/core';
import * as github from '@actions/github';
import { CoreLogger } from './logging/logger';
import { ClientCredentialsTokenProvider } from './auth/graphAuth';
import { GraphClient } from './api/graphClient';
import { ProtectionScopesClient } from './api/protectionScopes';
import { ProcessContentClient } from './api/processContent';
import { ContentActivityClient } from './api/contentActivity';
import { GitHubContentCollector } from './content/collector';
import { Orchestrator, OrchestratorConfig } from './orchestrator';
import { Reporter } from './reporting/reporter';
import { resolveUser } from './utils/userResolver';
import {
  validateGuid,
  validateEnum,
  parseAndValidateInt,
  validateFilePatterns,
} from './utils/inputValidator';
import {
  VALID_CONTENT_SOURCES,
  VALID_APP_LOCATION_TYPES,
  VALID_ACTIVITY_TYPES,
} from './utils/constants';

async function run(): Promise<void> {
  try {
    // Read inputs
    const tenantId = core.getInput('azure-tenant-id', { required: true });
    const clientId = core.getInput('azure-client-id', { required: true });
    const clientSecret = core.getInput('azure-client-secret', { required: true });

    // Immediately mask secrets
    core.setSecret(clientSecret);

    const rawUserId = core.getInput('user-id');
    const userMap = core.getInput('github-to-azure-user-map');
    const contentSource = core.getInput('content-source') || 'pr-diff';
    const filePatterns = core.getInput('file-patterns') || '**/*';
    const customContent = core.getInput('custom-content') || '';
    const chunkSizeStr = core.getInput('chunk-size-kb') || '4';
    const appName = core.getInput('app-name') || 'GitHub Purview Action';
    const appVersion = core.getInput('app-version') || '1.0.0';
    const appLocation = core.getInput('app-location', { required: true });
    const appLocationType = core.getInput('app-location-type') || 'application';
    const failOnBlock = core.getBooleanInput('fail-on-block');
    const activityType = core.getInput('activity-type') || 'uploadText';

    // Validate inputs
    validateGuid(tenantId, 'azure-tenant-id');
    validateGuid(clientId, 'azure-client-id');
    validateEnum(contentSource, VALID_CONTENT_SOURCES, 'content-source');
    validateEnum(appLocationType, VALID_APP_LOCATION_TYPES, 'app-location-type');
    validateEnum(activityType, VALID_ACTIVITY_TYPES, 'activity-type');
    validateFilePatterns(filePatterns, 'file-patterns');
    const chunkSizeKB = parseAndValidateInt(chunkSizeStr, 1, 100, 'chunk-size-kb');

    // Resolve user context
    const resolvedUser = resolveUser({
      userId: rawUserId,
      githubActor: github.context.actor,
      userMap,
    });

    // Wire dependencies
    const logger = new CoreLogger(core);
    const tokenProvider = new ClientCredentialsTokenProvider(
      tenantId,
      clientId,
      clientSecret,
      logger,
      fetch,
      (secret) => core.setSecret(secret),
    );

    const graphClient = new GraphClient(tokenProvider, logger, fetch);

    const protectionScopesClient = new ProtectionScopesClient(graphClient, logger);
    const processContentClient = new ProcessContentClient(graphClient, logger);
    const contentActivityClient = new ContentActivityClient(graphClient, logger);

    const githubToken = core.getInput('github-token') || process.env.GITHUB_TOKEN || '';
    const octokit = github.getOctokit(githubToken);
    const contentCollector = new GitHubContentCollector(
      octokit,
      {
        repo: github.context.repo,
        payload: github.context.payload,
      },
      logger,
    );

    const orchestrator = new Orchestrator(
      protectionScopesClient,
      processContentClient,
      contentActivityClient,
      contentCollector,
      logger,
    );

    const config: OrchestratorConfig = {
      userId: resolvedUser.userId,
      contentSource,
      filePatterns,
      customContent,
      chunkSizeKB,
      appName,
      appVersion,
      appLocation,
      appLocationType,
      activityType,
      failOnBlock,
    };

    // Run orchestrator
    const result = await orchestrator.run(config);

    // Report results
    const summaryWriter: import('./api/interfaces').ISummaryWriter = {
      addHeading(text: string) { core.summary.addHeading(text); return summaryWriter; },
      addTable(rows) { core.summary.addTable(rows.map(r => r.map(c => typeof c === 'string' ? c : c))); return summaryWriter; },
      addRaw(text: string) { core.summary.addRaw(text); return summaryWriter; },
      async write() { await core.summary.write(); },
    };

    const reporter = new Reporter(
      logger,
      { setOutput: (name: string, value: string) => core.setOutput(name, value) },
      summaryWriter,
    );

    await reporter.report(result);

    // Fail if blocked and fail-on-block is true
    if (failOnBlock && result.actionTaken === 'blocked') {
      core.setFailed(
        `Purview returned BLOCK for ${result.chunksBlocked} of ${result.chunksProcessed} chunk(s). Correlation ID: ${result.correlationId}`,
      );
    }
  } catch (error: unknown) {
    const message = error instanceof Error ? error.message : String(error);
    core.setFailed(`Action failed: ${message}`);
  }
}

run();
