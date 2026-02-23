import { ContentActivityClient } from '../../src/api/contentActivity';
import { TestLogger } from '../../src/logging/logger';
import { IGraphClient, GraphResponse } from '../../src/api/interfaces';

describe('ContentActivityClient', () => {
  function createMockGraphClient(response: Partial<GraphResponse<unknown>>): IGraphClient {
    return {
      post: jest.fn().mockResolvedValue({
        body: { id: 'activity-1', userId: 'user-1', scopeIdentifier: null, contentMetadata: {} },
        headers: {},
        statusCode: 201,
        ...response,
      }),
    };
  }

  const request = {
    contentToProcess: {
      contentEntries: [],
      activityMetadata: { activity: 'uploadText' },
      deviceMetadata: {
        operatingSystemSpecifications: {
          operatingSystemPlatform: 'Linux',
          operatingSystemVersion: 'Runner',
        },
        ipAddress: '0.0.0.0',
      },
      protectedAppMetadata: {
        name: 'test',
        version: '1.0',
        applicationLocation: {
          '@odata.type': 'microsoft.graph.policyLocationApplication' as const,
          value: 'app-id',
        },
      },
      integratedAppMetadata: { name: 'test', version: '1.0' },
    },
  };

  it('creates activity successfully', async () => {
    const graphClient = createMockGraphClient({
      body: {
        id: 'activity-123',
        userId: 'user-1',
        scopeIdentifier: null,
        contentMetadata: {},
      },
      statusCode: 201,
    });
    const logger = new TestLogger();
    const client = new ContentActivityClient(graphClient, logger);

    const result = await client.create('user-1', request);

    expect(result.id).toBe('activity-123');
  });

  it('handles failure gracefully (best-effort)', async () => {
    const graphClient: IGraphClient = {
      post: jest.fn().mockRejectedValue(new Error('Server error')),
    };
    const logger = new TestLogger();
    const client = new ContentActivityClient(graphClient, logger);

    const result = await client.create('user-1', request);

    // Should not throw, returns default
    expect(result.id).toBe('');
    expect(result.userId).toBe('user-1');
    expect(logger.calls.some((c) => c.level === 'warning' && c.message.includes('best-effort'))).toBe(true);
  });

  it('handles non-Error thrown objects gracefully', async () => {
    const graphClient: IGraphClient = {
      post: jest.fn().mockRejectedValue('plain string error'),
    };
    const logger = new TestLogger();
    const client = new ContentActivityClient(graphClient, logger);

    const result = await client.create('user-2', request);

    expect(result.id).toBe('');
    expect(result.userId).toBe('user-2');
    expect(logger.calls.some((c) => c.level === 'warning' && c.message.includes('plain string error'))).toBe(true);
  });
});
