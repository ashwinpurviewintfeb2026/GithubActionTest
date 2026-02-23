import { Orchestrator, OrchestratorConfig } from '../src/orchestrator';
import { TestLogger } from '../src/logging/logger';
import {
  IProtectionScopesClient,
  IProcessContentClient,
  IContentActivityClient,
  IContentCollector,
  CollectedContent,
} from '../src/api/interfaces';
import { ProtectionScopesComputeResponse } from '../src/models/protectionScopes';
import { ProcessContentResponse } from '../src/models/processContent';
import { ContentActivityResponse } from '../src/models/contentActivity';
import { GUEST_USER_ID } from '../src/utils/constants';

// Mock uuid
jest.mock('uuid', () => ({
  v4: jest.fn().mockReturnValue('mock-uuid'),
}));

describe('Orchestrator', () => {
  function createConfig(overrides: Partial<OrchestratorConfig> = {}): OrchestratorConfig {
    return {
      userId: 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
      contentSource: 'custom',
      filePatterns: '',
      customContent: 'test content',
      chunkSizeKB: 100,
      appName: 'Test App',
      appVersion: '1.0.0',
      appLocation: 'app-location-id',
      appLocationType: 'application',
      activityType: 'uploadText',
      failOnBlock: true,
      ...overrides,
    };
  }

  function createMockProtectionScopes(
    response: Partial<ProtectionScopesComputeResponse> = {},
  ): IProtectionScopesClient {
    return {
      compute: jest.fn().mockResolvedValue({
        value: [{ activities: 'uploadText', executionMode: 'evaluateInline', locations: [], policyActions: [] }],
        etag: '"test-etag"',
        ...response,
      }),
    };
  }

  function createMockProcessContent(
    response: Partial<ProcessContentResponse> = {},
  ): IProcessContentClient {
    return {
      process: jest.fn().mockResolvedValue({
        protectionScopeState: 'notModified',
        policyActions: [],
        processingErrors: [],
        statusCode: 200,
        ...response,
      }),
    };
  }

  function createMockContentActivity(): IContentActivityClient {
    return {
      create: jest.fn().mockResolvedValue({
        id: 'activity-1',
        userId: '',
        scopeIdentifier: null,
        contentMetadata: {},
      } as ContentActivityResponse),
    };
  }

  function createMockCollector(content: CollectedContent[] = [{ source: 'custom', name: 'test', data: 'test content' }]): IContentCollector {
    return {
      collect: jest.fn().mockResolvedValue(content),
    };
  }

  describe('user + scopes applicable + allow', () => {
    it('processes content and returns allowed', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('allowed');
      expect(result.scopesApplicable).toBe(true);
      expect(result.chunksProcessed).toBe(1);
      expect(result.chunksBlocked).toBe(0);
      expect(scopes.compute).toHaveBeenCalledTimes(1);
      expect(process.process).toHaveBeenCalledTimes(1);
      expect(activity.create).not.toHaveBeenCalled();
    });
  });

  describe('user + scopes applicable + block', () => {
    it('returns blocked when policy returns block action', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent({
        policyActions: [{ '@odata.type': 'test', action: 'blockAccess' }],
      });
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('blocked');
      expect(result.chunksBlocked).toBe(1);
    });
  });

  describe('user + no scopes -> audit', () => {
    it('falls through to content activity when no scopes', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes({ value: [] });
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('audit-only');
      expect(result.scopesApplicable).toBe(false);
      expect(process.process).not.toHaveBeenCalled();
      expect(activity.create).toHaveBeenCalledTimes(1);
    });
  });

  describe('no user -> guest audit', () => {
    it('audits as guest user', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig({ userId: null }));

      expect(result.actionTaken).toBe('audit-only');
      expect(scopes.compute).not.toHaveBeenCalled();
      expect(process.process).not.toHaveBeenCalled();
      expect(activity.create).toHaveBeenCalledTimes(1);

      const createCall = (activity.create as jest.Mock).mock.calls[0];
      expect(createCall[0]).toBe(GUEST_USER_ID);
    });
  });

  describe('multi-chunk processing', () => {
    it('processes all chunks and tracks worst action', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process: IProcessContentClient = {
        process: jest.fn()
          .mockResolvedValueOnce({
            protectionScopeState: 'notModified',
            policyActions: [],
            processingErrors: [],
            statusCode: 200,
          })
          .mockResolvedValueOnce({
            protectionScopeState: 'notModified',
            policyActions: [{ '@odata.type': 'test', action: 'blockAccess' }],
            processingErrors: [],
            statusCode: 200,
          })
          .mockResolvedValueOnce({
            protectionScopeState: 'notModified',
            policyActions: [],
            processingErrors: [],
            statusCode: 200,
          }),
      };
      const activity = createMockContentActivity();
      // Create three items
      const collector = createMockCollector([
        { source: 'custom', name: 'file1', data: 'content1' },
        { source: 'custom', name: 'file2', data: 'content2' },
        { source: 'custom', name: 'file3', data: 'content3' },
      ]);

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.chunksProcessed).toBe(3);
      expect(result.chunksBlocked).toBe(1);
      expect(result.actionTaken).toBe('blocked');
      // All chunks processed (no short-circuit)
      expect(process.process).toHaveBeenCalledTimes(3);
    });
  });

  describe('scope refresh mid-run', () => {
    it('refreshes scopes when modified state is returned', async () => {
      const logger = new TestLogger();
      const scopes: IProtectionScopesClient = {
        compute: jest.fn()
          .mockResolvedValueOnce({
            value: [{ activities: 'uploadText', executionMode: 'evaluateInline', locations: [], policyActions: [] }],
            etag: '"etag-1"',
          })
          .mockResolvedValueOnce({
            value: [{ activities: 'uploadText', executionMode: 'evaluateInline', locations: [], policyActions: [] }],
            etag: '"etag-2"',
          }),
      };
      const process: IProcessContentClient = {
        process: jest.fn()
          .mockResolvedValueOnce({
            protectionScopeState: 'modified',
            policyActions: [],
            processingErrors: [],
            statusCode: 200,
          })
          .mockResolvedValueOnce({
            protectionScopeState: 'notModified',
            policyActions: [],
            processingErrors: [],
            statusCode: 200,
          }),
      };
      const activity = createMockContentActivity();
      const collector = createMockCollector([
        { source: 'custom', name: 'file1', data: 'content1' },
        { source: 'custom', name: 'file2', data: 'content2' },
      ]);

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(scopes.compute).toHaveBeenCalledTimes(2);
      expect(result.actionTaken).toBe('allowed');
    });
  });

  describe('error accumulation', () => {
    it('continues processing after chunk error', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process: IProcessContentClient = {
        process: jest.fn()
          .mockRejectedValueOnce(new Error('Network failure'))
          .mockResolvedValueOnce({
            protectionScopeState: 'notModified',
            policyActions: [],
            processingErrors: [],
            statusCode: 200,
          }),
      };
      const activity = createMockContentActivity();
      const collector = createMockCollector([
        { source: 'custom', name: 'file1', data: 'content1' },
        { source: 'custom', name: 'file2', data: 'content2' },
      ]);

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(process.process).toHaveBeenCalledTimes(2);
      expect(result.policyResult).toHaveLength(2);
      expect(result.policyResult[0].errors).toContain('Network failure');
    });
  });

  describe('empty content', () => {
    it('returns allowed with no chunks when no content collected', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector([]);

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('allowed');
      expect(result.chunksProcessed).toBe(0);
    });
  });

  describe('content activity does not receive content data', () => {
    it('content activity request has no content.data field', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes({ value: [] });
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      await orchestrator.run(createConfig());

      const createCall = (activity.create as jest.Mock).mock.calls[0];
      const request = createCall[1];
      const entry = request.contentToProcess.contentEntries[0];

      // Content Activity must NOT include content.data
      expect(entry.content).toBeUndefined();
    });
  });

  describe('log groups', () => {
    it('creates proper log groups', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      await orchestrator.run(createConfig());

      expect(logger.groups).toContain('Content Collection');
      expect(logger.groups).toContain('Protection Scopes');
      expect(logger.groups.some((g: string) => g.startsWith('Process Content'))).toBe(true);
    });
  });

  describe('restricted action', () => {
    it('returns restricted when policy returns restrict action', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent({
        policyActions: [{ '@odata.type': 'test', action: 'restrictWebGrounding' }],
      });
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('restricted');
    });
  });

  describe('file activity type', () => {
    it('uses processFileMetadata for uploadFile', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(
        createConfig({ activityType: 'uploadFile' }),
      );

      expect(result.actionTaken).toBe('allowed');
      const processCall = (process.process as jest.Mock).mock.calls[0];
      const entry = processCall[1].contentToProcess.contentEntries[0];
      expect(entry['@odata.type']).toBe('microsoft.graph.processFileMetadata');
    });
  });

  describe('scope refresh to no scopes', () => {
    it('switches to audit when scopes become empty after refresh', async () => {
      const logger = new TestLogger();
      const scopes: IProtectionScopesClient = {
        compute: jest.fn()
          .mockResolvedValueOnce({
            value: [{ activities: 'uploadText', executionMode: 'evaluateInline', locations: [], policyActions: [] }],
            etag: '"etag-1"',
          })
          .mockResolvedValueOnce({
            value: [],
            etag: '',
          }),
      };
      const process: IProcessContentClient = {
        process: jest.fn().mockResolvedValue({
          protectionScopeState: 'modified',
          policyActions: [],
          processingErrors: [],
          statusCode: 200,
        }),
      };
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(scopes.compute).toHaveBeenCalledTimes(2);
      expect(activity.create).toHaveBeenCalledTimes(1); // switches to audit
    });
  });

  describe('domain/url location types', () => {
    it('handles domain location type', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(
        createConfig({ appLocationType: 'domain' }),
      );

      expect(result.actionTaken).toBe('allowed');
      const processCall = (process.process as jest.Mock).mock.calls[0];
      const location = processCall[1].contentToProcess.protectedAppMetadata.applicationLocation;
      expect(location['@odata.type']).toBe('microsoft.graph.policyLocationDomain');
    });

    it('handles url location type', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(
        createConfig({ appLocationType: 'url' }),
      );

      expect(result.actionTaken).toBe('allowed');
    });
  });

  describe('processing errors in response', () => {
    it('logs processing errors from API response', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent({
        processingErrors: [{ code: 'E001', message: 'Test error' }],
      });
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.policyResult[0].errors).toContain('E001: Test error');
    });
  });

  describe('undefined policyActions and processingErrors in process content response', () => {
    it('handles undefined policyActions and processingErrors gracefully', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process: IProcessContentClient = {
        process: jest.fn().mockResolvedValue({
          protectionScopeState: 'notModified',
          policyActions: undefined as unknown as [],
          processingErrors: undefined as unknown as [],
          statusCode: 200,
        }),
      };
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(createConfig());

      expect(result.actionTaken).toBe('allowed');
      expect(result.policyResult[0].actions).toEqual([]);
      expect(result.policyResult[0].errors).toEqual([]);
    });
  });

  describe('unknown appLocationType fallback', () => {
    it('uses application location type as fallback for unknown types', async () => {
      const logger = new TestLogger();
      const scopes = createMockProtectionScopes();
      const process = createMockProcessContent();
      const activity = createMockContentActivity();
      const collector = createMockCollector();

      const orchestrator = new Orchestrator(scopes, process, activity, collector, logger);
      const result = await orchestrator.run(
        createConfig({ appLocationType: 'unknown-type' }),
      );

      expect(result.actionTaken).toBe('allowed');
      // Verify the fallback location type was used in the processContent call
      const processCall = (process.process as jest.Mock).mock.calls[0];
      const location = processCall[1].contentToProcess.protectedAppMetadata.applicationLocation;
      expect(location['@odata.type']).toBe('microsoft.graph.policyLocationApplication');
    });
  });
});
