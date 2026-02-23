import { Reporter } from '../../src/reporting/reporter';
import { TestLogger } from '../../src/logging/logger';
import { IOutputSetter, ISummaryWriter } from '../../src/api/interfaces';
import { ActionResult } from '../../src/models/common';

describe('Reporter', () => {
  function createMockOutputSetter(): IOutputSetter & { outputs: Record<string, string> } {
    const outputs: Record<string, string> = {};
    return {
      outputs,
      setOutput: jest.fn((name: string, value: string) => {
        outputs[name] = value;
      }),
    };
  }

  function createMockSummaryWriter(): ISummaryWriter & { written: boolean } {
    const writer: ISummaryWriter & { written: boolean } = {
      written: false,
      addHeading() { return writer; },
      addTable() { return writer; },
      addRaw() { return writer; },
      async write() { writer.written = true; },
    };
    return writer;
  }

  it('sets all outputs correctly for allowed result', async () => {
    const logger = new TestLogger();
    const outputSetter = createMockOutputSetter();
    const summaryWriter = createMockSummaryWriter();
    const reporter = new Reporter(logger, outputSetter, summaryWriter);

    const result: ActionResult = {
      actionTaken: 'allowed',
      scopesApplicable: true,
      chunksProcessed: 5,
      chunksBlocked: 0,
      correlationId: 'test-corr-id',
      policyResult: [],
    };

    await reporter.report(result);

    expect(outputSetter.outputs['action-taken']).toBe('allowed');
    expect(outputSetter.outputs['scopes-applicable']).toBe('true');
    expect(outputSetter.outputs['chunks-processed']).toBe('5');
    expect(outputSetter.outputs['correlation-id']).toBe('test-corr-id');
    expect(outputSetter.outputs['policy-result']).toBe('[]');
  });

  it('sets all outputs correctly for blocked result', async () => {
    const logger = new TestLogger();
    const outputSetter = createMockOutputSetter();
    const summaryWriter = createMockSummaryWriter();
    const reporter = new Reporter(logger, outputSetter, summaryWriter);

    const result: ActionResult = {
      actionTaken: 'blocked',
      scopesApplicable: true,
      chunksProcessed: 3,
      chunksBlocked: 2,
      correlationId: 'blocked-corr',
      policyResult: [],
    };

    await reporter.report(result);

    expect(outputSetter.outputs['action-taken']).toBe('blocked');
    expect(outputSetter.outputs['chunks-processed']).toBe('3');
  });

  it('writes job summary', async () => {
    const logger = new TestLogger();
    const outputSetter = createMockOutputSetter();
    const summaryWriter = createMockSummaryWriter();
    const reporter = new Reporter(logger, outputSetter, summaryWriter);

    const result: ActionResult = {
      actionTaken: 'allowed',
      scopesApplicable: true,
      chunksProcessed: 1,
      chunksBlocked: 0,
      correlationId: 'summary-corr',
      policyResult: [],
    };

    await reporter.report(result);

    expect(summaryWriter.written).toBe(true);
  });

  it('logs notice for blocked result', async () => {
    const logger = new TestLogger();
    const outputSetter = createMockOutputSetter();
    const summaryWriter = createMockSummaryWriter();
    const reporter = new Reporter(logger, outputSetter, summaryWriter);

    const result: ActionResult = {
      actionTaken: 'blocked',
      scopesApplicable: true,
      chunksProcessed: 5,
      chunksBlocked: 2,
      correlationId: 'notice-corr',
      policyResult: [],
    };

    await reporter.report(result);

    expect(logger.calls.some((c) => c.level === 'notice' && c.message.includes('BLOCKED'))).toBe(
      true,
    );
  });

  it('logs notice for audit-only result', async () => {
    const logger = new TestLogger();
    const outputSetter = createMockOutputSetter();
    const summaryWriter = createMockSummaryWriter();
    const reporter = new Reporter(logger, outputSetter, summaryWriter);

    const result: ActionResult = {
      actionTaken: 'audit-only',
      scopesApplicable: false,
      chunksProcessed: 3,
      chunksBlocked: 0,
      correlationId: 'audit-corr',
      policyResult: [],
    };

    await reporter.report(result);

    expect(
      logger.calls.some((c) => c.level === 'notice' && c.message.includes('Audit-only')),
    ).toBe(true);
  });
});
