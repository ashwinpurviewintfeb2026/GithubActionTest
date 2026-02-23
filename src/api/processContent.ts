/**
 * Process Content API client.
 * Calls POST /users/{userId}/dataSecurityAndGovernance/processContent
 */
import { IProcessContentClient, IGraphClient } from './interfaces';
import { Logger } from '../logging/logger';
import {
  ProcessContentRequestBody,
  ProcessContentResponse,
} from '../models/processContent';
import { PolicyAction } from '../models/common';
import { buildProcessContentUrl } from '../utils/constants';

interface RawProcessContentResponse {
  protectionScopeState?: string;
  policyActions?: PolicyAction[];
  processingErrors?: { code: string; message: string }[];
}

export class ProcessContentClient implements IProcessContentClient {
  constructor(
    private readonly graphClient: IGraphClient,
    private readonly logger: Logger,
  ) {}

  async process(
    userId: string,
    request: ProcessContentRequestBody,
    etag?: string,
  ): Promise<ProcessContentResponse> {
    const url = buildProcessContentUrl(userId);

    const extraHeaders: Record<string, string> = {};
    if (etag) {
      extraHeaders['If-None-Match'] = etag;
    }

    const response = await this.graphClient.post<RawProcessContentResponse>(
      url,
      request,
      extraHeaders,
    );

    // Handle 202 Accepted: content queued for async processing
    if (response.statusCode === 202) {
      this.logger.warning(
        'Process Content returned 202 (Accepted). Content queued for async processing. Treating as allowed.',
      );
      return {
        protectionScopeState: 'notModified',
        policyActions: [],
        processingErrors: [],
        statusCode: 202,
      };
    }

    // Handle 204 No Content
    if (response.statusCode === 204) {
      this.logger.info('Process Content returned 204 (No Content). No policy evaluation needed.');
      return {
        protectionScopeState: 'notModified',
        policyActions: [],
        processingErrors: [],
        statusCode: 204,
      };
    }

    const body = response.body;

    return {
      protectionScopeState: (body.protectionScopeState as 'notModified' | 'modified') ?? 'notModified',
      policyActions: body.policyActions ?? [],
      processingErrors: body.processingErrors ?? [],
      statusCode: response.statusCode,
    };
  }
}

/**
 * Determines whether the policy actions indicate a block.
 */
export function shouldBlock(actions: PolicyAction[]): boolean {
  return actions.some((a) => {
    if (a.action === 'blockAccess') return true;
    if (a.action === 'restrictAccess' && a.restrictionAction === 'block') return true;
    return false;
  });
}

/**
 * Determines whether the policy actions indicate restrictions (non-block).
 */
export function hasRestrictions(actions: PolicyAction[]): boolean {
  if (actions.length === 0) return false;
  if (shouldBlock(actions)) return false;
  return actions.some(
    (a) =>
      a.action === 'restrictAccess' ||
      a.action === 'restrictWebGrounding' ||
      a.action === 'browserRestriction',
  );
}
