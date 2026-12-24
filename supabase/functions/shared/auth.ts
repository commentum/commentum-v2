// Authentication utilities for admin/moderator verification
import { verifyClientToken, VerifiedUser } from './clientAuth.ts'
import { getConfigs } from './configCache.ts'

// Check if user has admin/moderator role based on user_id only
export async function verifyAdminAccess(supabase: any, userId: string) {
  // Get user role from config
  const userRole = await getUserRole(supabase, userId)
  if (!['moderator', 'admin', 'super_admin', 'owner'].includes(userRole)) {
    return { valid: false, reason: 'Insufficient permissions' }
  }

  return { valid: true, role: userRole }
}

/**
 * Verify client token AND check admin access in one call
 * This combines token verification with role checking
 * @param supabase - Supabase client
 * @param clientType - The client type: 'mal', 'anilist', or 'simkl'
 * @param accessToken - The OAuth access token from the client
 * @returns Object with verified user info and role if successful, or error info if failed
 */
export async function verifyTokenAndAdminAccess(
  supabase: any, 
  clientType: string, 
  accessToken: string
): Promise<{
  valid: boolean;
  reason?: string;
  verifiedUser?: VerifiedUser;
  role?: string;
}> {
  // First verify the token with the provider
  const verifiedUser = await verifyClientToken(clientType, accessToken)
  if (!verifiedUser) {
    return { valid: false, reason: 'Invalid or expired access token' }
  }

  // Then check admin access
  const adminAccess = await verifyAdminAccess(supabase, verifiedUser.provider_user_id)
  if (!adminAccess.valid) {
    return { valid: false, reason: adminAccess.reason }
  }

  return {
    valid: true,
    verifiedUser,
    role: adminAccess.role
  }
}

// Get user role: commentum_users table first (source of truth,
// backfilled from config in migration 032), config lists as fallback
// so any row missed by the backfill still resolves correctly.
const ROLE_ORDER = ['user', 'moderator', 'admin', 'super_admin', 'app_owner', 'owner']

function highestRole(a: string, b: string): string {
  return ROLE_ORDER.indexOf(a) >= ROLE_ORDER.indexOf(b) ? a : b
}

export async function getUserRole(supabase: any, userId: string) {
  try {
    const userIdStr = String(userId)

    // 1. Unified id set: the user id plus the linked ids of the master
    //    rows (rows whose commentum_user_id = userId). Linked accounts
    //    have their own user ids, so the set is found via the
    //    linked_*_id columns of the master rows.
    const masterRows = await supabase
      .from('commentum_users')
      .select('linked_anilist_id, linked_mal_id, linked_simkl_id, linked_trakt_id, linked_mangabaka_id, linked_mangaupdates_id, linked_kitsu_id')
      .eq('commentum_user_id', userIdStr)

    const ids = new Set<string>([userIdStr])
    for (const r of (masterRows || [])) {
      for (const k of ['linked_anilist_id', 'linked_mal_id', 'linked_simkl_id', 'linked_trakt_id', 'linked_mangabaka_id', 'linked_mangaupdates_id', 'linked_kitsu_id']) {
        const v = r?.[k]
        if (v) ids.add(String(v))
      }
    }

    // 2. Table first: highest role across all rows with those ids.
    if (ids.size > 0) {
      const { data: rows } = await supabase
        .from('commentum_users')
        .select('commentum_user_role')
        .in('commentum_user_id', Array.from(ids))

      let tableRole = 'user'
      for (const r of (rows || [])) {
        const v = (r?.commentum_user_role || 'user').toString().toLowerCase()
        if (ROLE_ORDER.includes(v) && highestRole(tableRole, v) === v) {
          tableRole = v
        }
      }
      if (tableRole !== 'user') {
        return tableRole
      }
    }

    // 3. Config fallback: check every id in the set.
    const roles = await getConfigs(supabase, ['owner_users', 'app_owner_users', 'super_admin_users', 'admin_users', 'moderator_users'])

    for (const id of ids) {
      if (roles.owner_users?.includes(id) || roles.owner_users?.includes(parseInt(id))) {
        return 'owner'
      }
    }
    for (const id of ids) {
      if (roles.app_owner_users?.includes(id) || roles.app_owner_users?.includes(parseInt(id))) {
        return 'app_owner'
      }
    }
    for (const id of ids) {
      if (roles.super_admin_users?.includes(id) || roles.super_admin_users?.includes(parseInt(id))) {
        return 'super_admin'
      }
    }
    for (const id of ids) {
      if (roles.admin_users?.includes(id) || roles.admin_users?.includes(parseInt(id))) {
        return 'admin'
      }
    }
    for (const id of ids) {
      if (roles.moderator_users?.includes(id) || roles.moderator_users?.includes(parseInt(id))) {
        return 'moderator'
      }
    }

    return 'user'
  } catch (error) {
    console.error('Get user role error:', error)
    return 'user'
  }
}

// Check if user can moderate target user
export function canModerate(moderatorRole: string, targetRole: string) {
  if (moderatorRole === 'owner') return true
  if (moderatorRole === 'app_owner' && targetRole !== 'owner') return true
  if (moderatorRole === 'super_admin' && !['owner', 'app_owner'].includes(targetRole)) return true
  const roleHierarchy: { [key: string]: number } = {
    'user': 0,
    'moderator': 1,
    'admin': 2,
    'super_admin': 3,
    'app_owner': 4,
    'owner': 5
  }
  
  return (roleHierarchy[moderatorRole] || 0) > (roleHierarchy[targetRole] || 0)
}

// Unmasked roles: return actual role in API responses
export function getDisplayRole(role: string): string {
  return role || 'user'
}
