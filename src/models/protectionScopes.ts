/**
 * Protection Scopes Compute API request and response models.
 */
import { PolicyLocation, IntegratedAppMetadata, DeviceMetadata } from './common';

// --- Request ---

export interface ProtectionScopesComputeRequest {
  activities: string;
  locations: PolicyLocation[];
  integratedAppMetadata: IntegratedAppMetadata;
  deviceMetadata?: DeviceMetadata;
  pivotOn?: string;
}

// --- Response ---

export interface PolicyUserScope {
  activities: string;
  executionMode: string;
  locations: PolicyLocation[];
  policyActions: ScopePolicyAction[];
}

export interface PolicyTenantScope {
  activities: string;
  executionMode: string;
  locations: PolicyLocation[];
  policyActions: ScopePolicyAction[];
}

export interface ScopePolicyAction {
  '@odata.type': string;
  action?: string;
}

export interface ProtectionScopesComputeResponse {
  value: PolicyUserScope[];
  etag: string;
}
