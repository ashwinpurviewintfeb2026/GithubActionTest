/**
 * Shared types used across all three Purview APIs.
 */

// --- Policy Locations ---

export interface PolicyLocationApplication {
  '@odata.type': 'microsoft.graph.policyLocationApplication';
  value: string;
}

export interface PolicyLocationDomain {
  '@odata.type': 'microsoft.graph.policyLocationDomain';
  value: string;
}

export interface PolicyLocationUrl {
  '@odata.type': 'microsoft.graph.policyLocationUrl';
  value: string;
}

export type PolicyLocation =
  | PolicyLocationApplication
  | PolicyLocationDomain
  | PolicyLocationUrl;

// --- Content ---

export interface TextContent {
  '@odata.type': 'microsoft.graph.textContent';
  data: string;
}

export interface BinaryContent {
  '@odata.type': 'microsoft.graph.binaryContent';
  data: string;
}

export type ContentBase = TextContent | BinaryContent;

// --- Metadata ---

export interface ActivityMetadata {
  activity: string;
}

export interface OperatingSystemSpecifications {
  operatingSystemPlatform: string;
  operatingSystemVersion: string;
}

export interface DeviceMetadata {
  deviceType?: string;
  operatingSystemSpecifications: OperatingSystemSpecifications;
  ipAddress: string;
}

export interface IntegratedAppMetadata {
  name: string;
  version: string;
}

export interface ProtectedAppMetadata {
  name: string;
  version: string;
  applicationLocation: PolicyLocation;
}

// --- Content Entry Base ---

export interface ContentEntryBase {
  '@odata.type': string;
  identifier: string;
  name: string;
  correlationId: string;
  sequenceNumber: number;
  isTruncated: boolean;
  createdDateTime: string;
  modifiedDateTime: string;
}

export interface ProcessConversationMetadata extends ContentEntryBase {
  '@odata.type': 'microsoft.graph.processConversationMetadata';
  content?: ContentBase;
}

export interface ProcessFileMetadata extends ContentEntryBase {
  '@odata.type': 'microsoft.graph.processFileMetadata';
  content?: ContentBase;
  length?: number;
  ownerId?: string;
}

export type ContentEntry = ProcessConversationMetadata | ProcessFileMetadata;

// --- Content To Process ---

export interface ContentToProcess {
  contentEntries: ContentEntry[];
  activityMetadata: ActivityMetadata;
  deviceMetadata: DeviceMetadata;
  protectedAppMetadata: ProtectedAppMetadata;
  integratedAppMetadata: IntegratedAppMetadata;
}

// --- Content Chunk (internal) ---

export interface ContentChunk {
  data: string;
  sequenceNumber: number;
  isTruncated: boolean;
  identifier: string;
  correlationId: string;
  name: string;
}

// --- Action Result ---

export type ActionTaken = 'allowed' | 'blocked' | 'restricted' | 'audit-only';

export interface ActionResult {
  actionTaken: ActionTaken;
  scopesApplicable: boolean;
  chunksProcessed: number;
  chunksBlocked: number;
  correlationId: string;
  policyResult: PolicyResultDetail[];
}

export interface PolicyResultDetail {
  chunkIndex: number;
  actions: PolicyAction[];
  errors: string[];
}

export interface PolicyAction {
  '@odata.type': string;
  action?: string;
  restrictionAction?: string;
}
