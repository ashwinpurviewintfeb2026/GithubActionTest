/**
 * Protection Scopes Compute API client.
 * Calls POST /users/{userId}/dataSecurityAndGovernance/protectionScopes/compute
 */
import { IProtectionScopesClient, IGraphClient } from './interfaces';
import { Logger } from '../logging/logger';
import {
  ProtectionScopesComputeRequest,
  ProtectionScopesComputeResponse,
  PolicyUserScope,
} from '../models/protectionScopes';
import { buildProtectionScopesUrl } from '../utils/constants';
import { GraphApiError } from './graphClient';

export class ProtectionScopesClient implements IProtectionScopesClient {
  constructor(
    private readonly graphClient: IGraphClient,
    private readonly logger: Logger,
  ) {}

  async compute(
    userId: string,
    request: ProtectionScopesComputeRequest,
  ): Promise<ProtectionScopesComputeResponse> {
    const url = buildProtectionScopesUrl(userId);

    this.logger.info(`Computing protection scopes for user ${userId}`);

    try {
      const response = await this.graphClient.post<{ value: PolicyUserScope[] }>(
        url,
        request,
      );

      const etag = response.headers['etag'] ?? '';
      const value = response.body?.value ?? [];

      this.logger.info(
        `${value.length} scope(s) applicable${value.length > 0 ? ` (executionMode: ${value[0]?.executionMode ?? 'unknown'})` : ''}`,
      );

      if (etag) {
        this.logger.debug(`ETag: ${etag}`);
      }

      return { value, etag };
    } catch (err: unknown) {
      // 402 Payment Required: tenant lacks license, fall through to audit
      if (err instanceof GraphApiError && err.statusCode === 402) {
        this.logger.warning(
          'Protection Scopes returned 402 (Payment Required). Tenant may lack Purview license. Falling through to audit.',
        );
        return { value: [], etag: '' };
      }
      throw err;
    }
  }
}
