/**
 * Process Content API request and response models.
 */
import { ContentToProcess, PolicyAction } from './common';

// --- Request ---

export interface ProcessContentRequestBody {
  contentToProcess: ContentToProcess;
}

// --- Response ---

export type ProtectionScopeState = 'notModified' | 'modified';

export interface ProcessContentResponse {
  protectionScopeState: ProtectionScopeState;
  policyActions: PolicyAction[];
  processingErrors: ProcessingError[];
  statusCode: number;
}

export interface ProcessingError {
  code: string;
  message: string;
}
