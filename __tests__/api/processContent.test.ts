import { ProcessContentClient, shouldBlock, hasRestrictions } from '../../src/api/processContent';
import { TestLogger } from '../../src/logging/logger';
import { IGraphClient, GraphResponse } from '../../src/api/interfaces';

describe('ProcessContentClient', () => {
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

  it('returns policy actions on 200', async () => {
    const graphClient = createMockGraphClient({
      body: {
        protectionScopeState: 'notModified',
        policyActions: [{ '@odata.type': '#microsoft.graph.dlpAction', action: 'blockAccess' }],
        processingErrors: [],
      },
      statusCode: 200,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request, '"etag-1"');

    expect(result.protectionScopeState).toBe('notModified');
    expect(result.policyActions).toHaveLength(1);
    expect(result.statusCode).toBe(200);

    // Verify etag was sent
    const postCall = (graphClient.post as jest.Mock).mock.calls[0];
    expect(postCall[2]).toEqual({ 'If-None-Match': '"etag-1"' });
  });

  it('handles 202 Accepted', async () => {
    const graphClient = createMockGraphClient({
      body: {},
      statusCode: 202,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request);

    expect(result.statusCode).toBe(202);
    expect(result.policyActions).toHaveLength(0);
    expect(logger.calls.some((c) => c.level === 'warning' && c.message.includes('202'))).toBe(true);
  });

  it('handles 204 No Content', async () => {
    const graphClient = createMockGraphClient({
      body: {},
      statusCode: 204,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request);

    expect(result.statusCode).toBe(204);
    expect(result.policyActions).toHaveLength(0);
  });

  it('detects modified scope state', async () => {
    const graphClient = createMockGraphClient({
      body: {
        protectionScopeState: 'modified',
        policyActions: [],
        processingErrors: [],
      },
      statusCode: 200,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request);

    expect(result.protectionScopeState).toBe('modified');
  });

  it('returns processing errors', async () => {
    const graphClient = createMockGraphClient({
      body: {
        protectionScopeState: 'notModified',
        policyActions: [],
        processingErrors: [{ code: 'E001', message: 'Something went wrong' }],
      },
      statusCode: 200,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request);

    expect(result.processingErrors).toHaveLength(1);
    expect(result.processingErrors[0].code).toBe('E001');
  });

  it('defaults undefined policyActions and processingErrors to empty arrays', async () => {
    const graphClient = createMockGraphClient({
      body: {
        // protectionScopeState, policyActions, processingErrors all intentionally undefined
      },
      statusCode: 200,
    });
    const logger = new TestLogger();
    const client = new ProcessContentClient(graphClient, logger);

    const result = await client.process('user-1', request);

    expect(result.protectionScopeState).toBe('notModified');
    expect(result.policyActions).toEqual([]);
    expect(result.processingErrors).toEqual([]);
  });
});

describe('shouldBlock', () => {
  it('returns true for blockAccess action', () => {
    expect(shouldBlock([{ '@odata.type': 'test', action: 'blockAccess' }])).toBe(true);
  });

  it('returns true for restrictAccess with block', () => {
    expect(
      shouldBlock([{ '@odata.type': 'test', action: 'restrictAccess', restrictionAction: 'block' }]),
    ).toBe(true);
  });

  it('returns false for empty actions', () => {
    expect(shouldBlock([])).toBe(false);
  });

  it('returns false for non-block actions', () => {
    expect(
      shouldBlock([{ '@odata.type': 'test', action: 'restrictWebGrounding' }]),
    ).toBe(false);
  });
});

describe('hasRestrictions', () => {
  it('returns true for restrictAccess without block', () => {
    expect(
      hasRestrictions([{ '@odata.type': 'test', action: 'restrictAccess' }]),
    ).toBe(true);
  });

  it('returns true for restrictWebGrounding', () => {
    expect(
      hasRestrictions([{ '@odata.type': 'test', action: 'restrictWebGrounding' }]),
    ).toBe(true);
  });

  it('returns false for empty actions', () => {
    expect(hasRestrictions([])).toBe(false);
  });

  it('returns false when block is present', () => {
    expect(
      hasRestrictions([{ '@odata.type': 'test', action: 'blockAccess' }]),
    ).toBe(false);
  });

  it('returns true for browserRestriction action', () => {
    expect(
      hasRestrictions([{ '@odata.type': 'test', action: 'browserRestriction' }]),
    ).toBe(true);
  });
});
