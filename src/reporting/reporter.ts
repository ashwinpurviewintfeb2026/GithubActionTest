/**
 * Reporter: formats results for GitHub Action outputs and Job Summary panel.
 */
import { Logger } from '../logging/logger';
import { IOutputSetter, ISummaryWriter } from '../api/interfaces';
import { ActionResult } from '../models/common';

export class Reporter {
  constructor(
    private readonly logger: Logger,
    private readonly outputSetter: IOutputSetter,
    private readonly summaryWriter: ISummaryWriter,
  ) {}

  async report(result: ActionResult): Promise<void> {
    // Set outputs
    this.outputSetter.setOutput('action-taken', result.actionTaken);
    this.outputSetter.setOutput(
      'scopes-applicable',
      String(result.scopesApplicable),
    );
    this.outputSetter.setOutput(
      'chunks-processed',
      String(result.chunksProcessed),
    );
    this.outputSetter.setOutput('correlation-id', result.correlationId);
    this.outputSetter.setOutput(
      'policy-result',
      JSON.stringify(result.policyResult),
    );

    // Write Job Summary
    this.summaryWriter
      .addHeading('Purview Data Security Scan')
      .addTable([
        [
          { data: 'Metric', header: true },
          { data: 'Value', header: true },
        ],
        ['Action Taken', result.actionTaken],
        ['Scopes Applicable', String(result.scopesApplicable)],
        ['Chunks Processed', String(result.chunksProcessed)],
        ['Chunks Blocked', String(result.chunksBlocked)],
        ['Correlation ID', result.correlationId],
      ]);

    if (result.actionTaken === 'blocked') {
      this.summaryWriter.addRaw(
        `\n> **Warning:** Purview returned a BLOCK action for ${result.chunksBlocked} of ${result.chunksProcessed} chunk(s).\n`,
      );
    }

    await this.summaryWriter.write();

    // Log summary notice
    const summaryMessage =
      result.actionTaken === 'blocked'
        ? `Policy evaluation complete: BLOCKED (${result.chunksBlocked} of ${result.chunksProcessed} chunks flagged)`
        : result.actionTaken === 'audit-only'
          ? `Audit-only mode: ${result.chunksProcessed} chunk(s) audited`
          : `Policy evaluation complete: ${result.actionTaken.toUpperCase()} (${result.chunksProcessed} chunks processed)`;

    this.logger.notice(summaryMessage);
  }
}
