import { ProtectionScopesClient } from '../../src/api/protectionScopes';
import { GraphApiError } from '../../src/api/graphClient';
import { TestLogger } from '../../src/logging/logger';
import { IGraphClient, GraphResponse } from '../../src/api/interfaces';

describe('ProtectionScopesClient', () => {
  function createMockGraphClient(response: Partial<GraphResponse<unknown>>): IGraphClient {
    return {
      post: jest.fn().mockResolvedValue({
        body: {},
        headers: {},
        statusCode: 200,
        ...response,
      }),
    };
  }

  const request = {
    activities: 'uploadText',
    locations: [
      { '@odata.type': 'microsoft.graph.policyLocationApplication' as const, value: 'app-id' },
    ],
    integratedAppMetadata: { name: 'test', version: '1.0' },
  };

  it('returns scopes and etag when applicable', async () => {
    const graphClient = createMockGraphClient({
      body: {
        value: [
          { activities: 'uploadText', executionMode: 'evaluateInline', locations: [], policyActions: [] },
        ],
      },
      headers: { etag: '"etag-1"' },
    });
    const logger = new TestLogger();
    const client = new ProtectionScopesClient(graphClient, logger);

    const result = await client.compute('user-1', request);

    expect(result.value).toHaveLength(1);
    expect(result.etag).toBe('"etag-1"');
  });

  it('returns empty array when no scopes', async () => {
    const graphClient = createMockGraphClient({
      body: { value: [] },
      headers: { etag: '"etag-empty"' },
    });
    const logger = new TestLogger();
    const client = new ProtectionScopesClient(graphClient, logger);

    const result = await client.compute('user-1', request);

    expect(result.value).toHaveLength(0);
  });

  it('handles 402 gracefully by returning empty scopes', async () => {
    const graphClient: IGraphClient = {
      post: jest.fn().mockRejectedValue(
        new GraphApiError('Payment Required', 402, '', 'url'),
      ),
    };
    const logger = new TestLogger();
    const client = new ProtectionScopesClient(graphClient, logger);

    const result = await client.compute('user-1', request);

    expect(result.value).toHaveLength(0);
    expect(result.etag).toBe('');
    expect(logger.calls.some((c) => c.level === 'warning' && c.message.includes('402'))).toBe(true);
  });

  it('propagates non-402 errors', async () => {
    const graphClient: IGraphClient = {
      post: jest.fn().mockRejectedValue(
        new GraphApiError('Server Error', 500, '', 'url'),
      ),
    };
    const logger = new TestLogger();
    const client = new ProtectionScopesClient(graphClient, logger);

    await expect(client.compute('user-1', request)).rejects.toThrow('Server Error');
  });

  it('handles empty response body with 200', async () => {
    const graphClient = createMockGraphClient({
      body: {},
      headers: {},
    });
    const logger = new TestLogger();
    const client = new ProtectionScopesClient(graphClient, logger);

    const result = await client.compute('user-1', request);

    expect(result.value).toHaveLength(0);
  });
});
