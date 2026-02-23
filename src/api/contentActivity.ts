/**
 * Content Activity (Audit) API client.
 * Calls POST /users/{userId}/dataSecurityAndGovernance/activities/contentActivities
 *
 * Content Activity is best-effort: errors are logged but do not fail the action.
 */
import { IContentActivityClient, IGraphClient } from './interfaces';
import { Logger } from '../logging/logger';
import {
  ContentActivityRequest,
  ContentActivityResponse,
} from '../models/contentActivity';
import { buildContentActivityUrl } from '../utils/constants';

export class ContentActivityClient implements IContentActivityClient {
  constructor(
    private readonly graphClient: IGraphClient,
    private readonly logger: Logger,
  ) {}

  async create(
    userId: string,
    request: ContentActivityRequest,
  ): Promise<ContentActivityResponse> {
    const url = buildContentActivityUrl(userId);

    this.logger.info(`Creating content activity for user ${userId}`);

    try {
      const response = await this.graphClient.post<ContentActivityResponse>(
        url,
        request,
      );

      this.logger.info(`Content activity created (status: ${response.statusCode})`);

      return response.body;
    } catch (err: unknown) {
      // Best-effort: log and return a default response
      const message = err instanceof Error ? err.message : String(err);
      this.logger.warning(`Content activity creation failed (best-effort): ${message}`);
      return {
        id: '',
        userId,
        scopeIdentifier: null,
        contentMetadata: {},
      };
    }
  }
}
