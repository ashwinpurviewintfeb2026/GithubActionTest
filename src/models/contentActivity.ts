/**
 * Content Activity (Audit) API request and response models.
 */
import { ContentToProcess } from './common';

// --- Request ---

export interface ContentActivityRequest {
  contentToProcess: ContentToProcess;
}

// --- Response ---

export interface ContentActivityResponse {
  id: string;
  userId: string;
  scopeIdentifier: string | null;
  contentMetadata: Record<string, unknown>;
}
