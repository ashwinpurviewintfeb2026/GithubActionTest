/**
 * Orchestrator: the core logic that ties all API clients together.
 * TypeScript equivalent of ScopedProcessingHandler.PSPCAsync().
 *
 * No direct dependency on @actions/core, fetch, or any concrete implementation.
 */
import { v4 as uuidv4 } from 'uuid';
import {
  IProtectionScopesClient,
  IProcessContentClient,
  IContentActivityClient,
  IContentCollector,
} from './api/interfaces';
import { shouldBlock, hasRestrictions } from './api/processContent';
import { Logger } from './logging/logger';
import { chunkContent } from './content/chunker';
import {
  ActionResult,
  ActionTaken,
  ContentChunk,
  ContentToProcess,
  PolicyResultDetail,
  PolicyLocation,
} from './models/common';
import { ProtectionScopesComputeRequest } from './models/protectionScopes';
import { ProcessContentRequestBody } from './models/processContent';
import { ContentActivityRequest } from './models/contentActivity';
import {
  GUEST_USER_ID,
  ODATA_TYPES,
} from './utils/constants';

export interface OrchestratorConfig {
  userId: string | null;
  contentSource: string;
  filePatterns: string;
  customContent: string;
  chunkSizeKB: number;
  appName: string;
  appVersion: string;
  appLocation: string;
  appLocationType: string;
  activityType: string;
  failOnBlock: boolean;
}

export class Orchestrator {
  constructor(
    private readonly protectionScopes: IProtectionScopesClient,
    private readonly processContent: IProcessContentClient,
    private readonly contentActivity: IContentActivityClient,
    private readonly contentCollector: IContentCollector,
    private readonly logger: Logger,
  ) {}

  async run(config: OrchestratorConfig): Promise<ActionResult> {
    const correlationId = uuidv4();

    this.logger.info(`Starting Purview Data Security scan (correlationId: ${correlationId})`);

    // Step 1: Collect content
    this.logger.startGroup('Content Collection');
    const collectedContent = await this.contentCollector.collect(
      config.contentSource,
      config.filePatterns,
      config.customContent,
    );

    if (collectedContent.length === 0) {
      this.logger.warning('No content collected. Nothing to scan.');
      this.logger.endGroup();
      return {
        actionTaken: 'allowed',
        scopesApplicable: false,
        chunksProcessed: 0,
        chunksBlocked: 0,
        correlationId,
        policyResult: [],
      };
    }

    // Step 2: Chunk content
    const allChunks: ContentChunk[] = [];
    for (const content of collectedContent) {
      const chunks = chunkContent(
        content.data,
        config.chunkSizeKB,
        correlationId,
        content.name,
      );
      allChunks.push(...chunks);
    }

    this.logger.info(`${collectedContent.length} content item(s) -> ${allChunks.length} chunk(s)`);
    this.logger.endGroup();

    // Step 3: Branch based on user context
    if (!config.userId) {
      return this.runGuestAudit(config, allChunks, correlationId);
    }

    return this.runUserWorkflow(config, allChunks, correlationId);
  }

  private async runGuestAudit(
    config: OrchestratorConfig,
    chunks: ContentChunk[],
    correlationId: string,
  ): Promise<ActionResult> {
    this.logger.startGroup('Content Activity (Guest Audit)');
    this.logger.info('No user context. Running in guest/audit-only mode.');

    for (let i = 0; i < chunks.length; i++) {
      const chunk = chunks[i];
      this.logger.info(`Auditing chunk ${i + 1}/${chunks.length}`);
      const request = this.buildContentActivityRequest(config, chunk);
      await this.contentActivity.create(GUEST_USER_ID, request);
    }

    this.logger.endGroup();

    return {
      actionTaken: 'audit-only',
      scopesApplicable: false,
      chunksProcessed: chunks.length,
      chunksBlocked: 0,
      correlationId,
      policyResult: [],
    };
  }

  private async runUserWorkflow(
    config: OrchestratorConfig,
    chunks: ContentChunk[],
    correlationId: string,
  ): Promise<ActionResult> {
    const userId = config.userId!;

    // Step 4: Call Protection Scopes
    this.logger.startGroup('Protection Scopes');
    const scopeRequest = this.buildProtectionScopesRequest(config);
    const scopes = await this.protectionScopes.compute(userId, scopeRequest);
    let etag = scopes.etag;
    this.logger.endGroup();

    // Step 5: Check if scopes apply
    if (scopes.value.length === 0) {
      this.logger.startGroup('Content Activity (Audit - No Scopes)');
      this.logger.info('No protection scopes applicable. Falling through to audit.');

      for (let i = 0; i < chunks.length; i++) {
        const chunk = chunks[i];
        this.logger.info(`Auditing chunk ${i + 1}/${chunks.length}`);
        const request = this.buildContentActivityRequest(config, chunk);
        await this.contentActivity.create(userId, request);
      }

      this.logger.endGroup();

      return {
        actionTaken: 'audit-only',
        scopesApplicable: false,
        chunksProcessed: chunks.length,
        chunksBlocked: 0,
        correlationId,
        policyResult: [],
      };
    }

    // Step 6: Process Content (scopes applicable)
    this.logger.startGroup(`Process Content (${chunks.length} chunks)`);

    let overallAction: ActionTaken = 'allowed';
    let chunksBlocked = 0;
    const policyResults: PolicyResultDetail[] = [];

    for (let i = 0; i < chunks.length; i++) {
      const chunk = chunks[i];
      this.logger.info(
        `Processing chunk ${i + 1}/${chunks.length} (${new TextEncoder().encode(chunk.data).length} bytes)`,
      );

      try {
        const request = this.buildProcessContentRequest(config, chunk);
        const result = await this.processContent.process(userId, request, etag);

        // Handle scope state refresh
        if (result.protectionScopeState === 'modified') {
          this.logger.info('Protection scope state modified. Refreshing scopes.');
          const refreshedScopes = await this.protectionScopes.compute(userId, scopeRequest);
          etag = refreshedScopes.etag;

          if (refreshedScopes.value.length === 0) {
            this.logger.info('Scopes no longer applicable after refresh. Switching to audit.');
            const activityRequest = this.buildContentActivityRequest(config, chunk);
            await this.contentActivity.create(userId, activityRequest);
            policyResults.push({
              chunkIndex: i,
              actions: [],
              errors: ['Scopes no longer applicable after refresh'],
            });
            continue;
          }
        }

        // Evaluate policy actions
        const actions = result.policyActions ?? [];
        const errors = (result.processingErrors ?? []).map((e: { code: string; message: string }) => `${e.code}: ${e.message}`);

        policyResults.push({ chunkIndex: i, actions, errors });

        if (shouldBlock(actions)) {
          this.logger.warning(`Chunk ${i + 1}/${chunks.length}: BLOCKED`);
          overallAction = 'blocked';
          chunksBlocked++;
        } else if (hasRestrictions(actions) && overallAction !== 'blocked') {
          this.logger.info(`Chunk ${i + 1}/${chunks.length}: restricted`);
          overallAction = 'restricted';
        } else {
          this.logger.info(`Chunk ${i + 1}/${chunks.length}: allowed`);
        }

        if (errors.length > 0) {
          this.logger.warning(`Chunk ${i + 1} processing errors: ${errors.join('; ')}`);
        }
      } catch (err: unknown) {
        const message = err instanceof Error ? err.message : String(err);
        this.logger.error(`Chunk ${i + 1}/${chunks.length} failed: ${message}`);
        policyResults.push({
          chunkIndex: i,
          actions: [],
          errors: [message],
        });
      }
    }

    this.logger.endGroup();

    return {
      actionTaken: overallAction,
      scopesApplicable: true,
      chunksProcessed: chunks.length,
      chunksBlocked,
      correlationId,
      policyResult: policyResults,
    };
  }

  private buildPolicyLocation(config: OrchestratorConfig): PolicyLocation {
    const typeMap: Record<string, string> = {
      application: ODATA_TYPES.POLICY_LOCATION_APP,
      domain: ODATA_TYPES.POLICY_LOCATION_DOMAIN,
      url: ODATA_TYPES.POLICY_LOCATION_URL,
    };

    return {
      '@odata.type': typeMap[config.appLocationType] ?? ODATA_TYPES.POLICY_LOCATION_APP,
      value: config.appLocation,
    } as PolicyLocation;
  }

  private buildProtectionScopesRequest(
    config: OrchestratorConfig,
  ): ProtectionScopesComputeRequest {
    return {
      activities: config.activityType,
      locations: [this.buildPolicyLocation(config)],
      integratedAppMetadata: {
        name: config.appName,
        version: config.appVersion,
      },
    };
  }

  private buildProcessContentRequest(
    config: OrchestratorConfig,
    chunk: ContentChunk,
  ): ProcessContentRequestBody {
    const contentToProcess = this.buildContentToProcess(config, chunk, true);
    return { contentToProcess };
  }

  private buildContentActivityRequest(
    config: OrchestratorConfig,
    chunk: ContentChunk,
  ): ContentActivityRequest {
    // Content activity: same structure but WITHOUT content.data
    const contentToProcess = this.buildContentToProcess(config, chunk, false);
    return { contentToProcess };
  }

  private buildContentToProcess(
    config: OrchestratorConfig,
    chunk: ContentChunk,
    includeContent: boolean,
  ): ContentToProcess {
    const now = new Date().toISOString();
    const isFile =
      config.activityType === 'uploadFile' || config.activityType === 'downloadFile';

    const entryBase = {
      identifier: chunk.identifier,
      name: chunk.name,
      correlationId: chunk.correlationId,
      sequenceNumber: chunk.sequenceNumber,
      isTruncated: chunk.isTruncated,
      createdDateTime: now,
      modifiedDateTime: now,
    };

    const contentField = includeContent
      ? {
          content: {
            '@odata.type': ODATA_TYPES.TEXT_CONTENT as 'microsoft.graph.textContent',
            data: chunk.data,
          },
        }
      : {};

    const entry = isFile
      ? {
          '@odata.type': ODATA_TYPES.FILE_METADATA as 'microsoft.graph.processFileMetadata',
          ...entryBase,
          ...contentField,
          length: new TextEncoder().encode(chunk.data).length,
        }
      : {
          '@odata.type': ODATA_TYPES.CONVERSATION_METADATA as 'microsoft.graph.processConversationMetadata',
          ...entryBase,
          ...contentField,
        };

    return {
      contentEntries: [entry],
      activityMetadata: {
        activity: config.activityType,
      },
      deviceMetadata: {
        deviceType: 'Unmanaged',
        operatingSystemSpecifications: {
          operatingSystemPlatform: 'Linux',
          operatingSystemVersion: 'GitHub Actions Runner',
        },
        ipAddress: '0.0.0.0',
      },
      protectedAppMetadata: {
        name: config.appName,
        version: config.appVersion,
        applicationLocation: this.buildPolicyLocation(config),
      },
      integratedAppMetadata: {
        name: config.appName,
        version: config.appVersion,
      },
    };
  }
}
