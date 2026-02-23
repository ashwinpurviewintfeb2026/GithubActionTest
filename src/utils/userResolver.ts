/**
 * Resolves the Azure AD user ID from available user context sources.
 * Priority: explicit user-id > github-to-azure-user-map lookup > null (guest)
 *
 * This is a pure function with no side effects.
 */
import { validateGuid, validateJsonMap } from './inputValidator';

export interface UserResolverInput {
  userId: string;
  githubActor: string;
  userMap: string;
}

export interface ResolvedUser {
  userId: string | null;
  source: 'explicit' | 'map' | 'guest';
}

export function resolveUser(input: UserResolverInput): ResolvedUser {
  // Priority 1: Explicit user-id
  if (input.userId && input.userId.trim()) {
    const validated = validateGuid(input.userId, 'user-id');
    return { userId: validated, source: 'explicit' };
  }

  // Priority 2: GitHub-to-Azure user map
  if (input.userMap && input.userMap.trim()) {
    const map = validateJsonMap(input.userMap, 'github-to-azure-user-map');
    const azureUserId = map[input.githubActor];
    if (azureUserId) {
      const validated = validateGuid(azureUserId, `github-to-azure-user-map[${input.githubActor}]`);
      return { userId: validated, source: 'map' };
    }
  }

  // Priority 3: No user context (guest mode)
  return { userId: null, source: 'guest' };
}
