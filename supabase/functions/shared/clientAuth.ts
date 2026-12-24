// Client token verification utilities for MAL, AniList, Simkl and the newer
// services (Trakt, MangaBaka, MangaUpdates, Kitsu).
// Verifies user access tokens with provider APIs and returns verified user info

export interface VerifiedUser {
  provider_user_id: string;
  username: string;
  avatar_url?: string;
  provider: string;
}

/**
 * Verify MyAnimeList access token
 */
async function verifyMalToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch("https://api.myanimelist.net/v2/users/@me?fields=picture", {
      headers: { 
        Authorization: `Bearer ${accessToken}`,
      },
    });
    
    if (!res.ok) {
      const errorText = await res.text();
      console.error('MAL token verification failed:', res.status, errorText);
      return null;
    }
    
    const data = await res.json();
    return { 
      provider_user_id: String(data.id), 
      username: data.name, 
      avatar_url: data.picture || undefined,
      provider: 'mal'
    };
  } catch (error) {
    console.error('MAL verification error:', error);
    return null;
  }
}

/**
 * Verify AniList access token
 */
async function verifyAnilistToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch("https://graphql.anilist.co", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${accessToken}`,
      },
      body: JSON.stringify({
        query: "query { Viewer { id name avatar { large } } }",
      }),
    });
    
    if (!res.ok) {
      const errorText = await res.text();
      console.error('AniList token verification failed:', res.status, errorText);
      return null;
    }
    
    const data = await res.json();
    const viewer = data?.data?.Viewer;
    
    if (!viewer) {
      console.error('AniList: No viewer data in response');
      return null;
    }
    
    return { 
      provider_user_id: String(viewer.id), 
      username: viewer.name, 
      avatar_url: viewer.avatar?.large || undefined,
      provider: 'anilist'
    };
  } catch (error) {
    console.error('AniList verification error:', error);
    return null;
  }
}

/**
 * Verify Simkl access token
 */
async function verifySimklToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch("https://api.simkl.com/users/settings", {
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "simkl-api-key": Deno.env.get('SIMKL_CLIENT_ID')!,
      },
    });
    
    if (!res.ok) {
      const errorText = await res.text();
      console.error('Simkl token verification failed:', res.status, errorText);
      return null;
    }
    
    const data = await res.json();
    const account = data?.account;
    
    if (!account) {
      console.error('Simkl: No account data in response');
      return null;
    }
    
    return { 
      provider_user_id: String(account.id), 
      username: data.user?.name || `simkl_${account.id}`, 
      avatar_url: account.avatar || undefined,
      provider: 'simkl'
    };
  } catch (error) {
    console.error('Simkl verification error:', error);
    return null;
  }
}

// Provider verification functions mapping
// Public OAuth client ids. Trakt/MangaBaka client ids are public by design (they
// ship inside the AnymeX APK), so the env var only overrides them.
const ANYMEX_TRAKT_CLIENT_ID = '5SD1KGak4s6KhwUGEoRUDeyD04xgC7xPAnlMOevxK-s';
const ANYMEX_MANGABAKA_CLIENT_ID = 'BGWEzEcjyTHJlHLpPOxcTnsFpIPvfehi';

/**
 * Verify Trakt access token (OAuth2 PKCE, `trakt-api-key` + bearer)
 */
async function verifyTraktToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const clientId = Deno.env.get('TRAKT_CLIENT_ID') || ANYMEX_TRAKT_CLIENT_ID;
    const res = await fetch('https://api.trakt.tv/users/settings', {
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'trakt-api-key': clientId,
        'trakt-api-version': '2',
      },
    });

    if (!res.ok) {
      const errorText = await res.text();
      console.error('Trakt token verification failed:', res.status, errorText);
      return null;
    }

    const data = await res.json();
    const user = data?.user;
    if (!user) {
      console.error('Trakt: No user data in response');
      return null;
    }

    const username = String(user.username || user.ids?.slug || '');
    return {
      provider_user_id: String(user.ids?.trakt ?? user.ids?.slug ?? username),
      username,
      avatar_url: user.images?.avatar?.full || undefined,
      provider: 'trakt',
    };
  } catch (error) {
    console.error('Trakt verification error:', error);
    return null;
  }
}

/**
 * Verify MangaBaka access token (OAuth2 PKCE, bearer)
 */
async function verifyMangaBakaToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch('https://api.mangabaka.org/v1/my/profile', {
      headers: { Authorization: `Bearer ${accessToken}` },
    });

    if (!res.ok) {
      const errorText = await res.text();
      console.error('MangaBaka token verification failed:', res.status, errorText);
      return null;
    }

    const data = await res.json();
    const profile = data?.data ?? data;
    if (!profile?.id) {
      console.error('MangaBaka: No profile data in response');
      return null;
    }

    const username = String(profile.preferred_username || profile.nickname || '');
    return {
      provider_user_id: String(profile.id),
      username: username || `mangabaka_${profile.id}`,
      avatar_url: profile.picture || undefined,
      provider: 'mangabaka',
    };
  } catch (error) {
    console.error('MangaBaka verification error:', error);
    return null;
  }
}

/**
 * Verify MangaUpdates session token (username/password login, bearer)
 */
async function verifyMangaUpdatesToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch('https://api.mangaupdates.com/v1/account/profile', {
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'User-Agent': 'Commentum/1.0 (+https://github.com/commentum/commentum-v2)',
      },
    });

    if (!res.ok) {
      const errorText = await res.text();
      console.error('MangaUpdates token verification failed:', res.status, errorText);
      return null;
    }

    const data = await res.json();
    if (!data?.user_id && !data?.username) {
      console.error('MangaUpdates: No profile data in response');
      return null;
    }

    const username = String(data.username || '');
    return {
      provider_user_id: String(data.user_id ?? username),
      username: username || `mangaupdates_${data.user_id}`,
      avatar_url: data.avatar?.url || undefined,
      provider: 'mangaupdates',
    };
  } catch (error) {
    console.error('MangaUpdates verification error:', error);
    return null;
  }
}

/**
 * Verify Kitsu access token (OAuth password grant, bearer, JSON:API)
 */
async function verifyKitsuToken(accessToken: string): Promise<VerifiedUser | null> {
  try {
    const res = await fetch('https://kitsu.io/api/edge/users?filter[self]=true', {
      headers: {
        Authorization: `Bearer ${accessToken}`,
        Accept: 'application/vnd.api+json',
      },
    });

    if (!res.ok) {
      const errorText = await res.text();
      console.error('Kitsu token verification failed:', res.status, errorText);
      return null;
    }

    const data = await res.json();
    const user = data?.data?.[0];
    const attrs = user?.attributes;
    if (!user?.id || !attrs) {
      console.error('Kitsu: No user data in response');
      return null;
    }

    return {
      provider_user_id: String(user.id),
      username: String(attrs.name || attrs.slug || `kitsu_${user.id}`),
      avatar_url: attrs.avatar?.medium || attrs.avatar?.large || undefined,
      provider: 'kitsu',
    };
  } catch (error) {
    console.error('Kitsu verification error:', error);
    return null;
  }
}

/**
 * Verify Discord user token (full session token from AnymeX's WebView login).
 * Discord accepts both `Bearer <token>` and the raw token in Authorization.
 */
export async function verifyDiscordToken(accessToken: string): Promise<VerifiedUser | null> {
  // Discord user session tokens are normally sent raw in Authorization
  // (not "Bearer"), and Discord can reject calls from unfamiliar server IPs
  // or non-browser user agents. Try the most compatible variants first.
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    'X-Super-Properties': btoa(JSON.stringify({
      os: 'linux', browser: 'Chrome', client_build_number: 0, client_version: '0.0.0',
    })),
  }
  const fetchProfile = async (auth: string) => {
    const res = await fetch('https://discord.com/api/v10/users/@me', {
      headers: { ...headers, Authorization: auth },
    });
    if (!res.ok) {
      const errorText = await res.text();
      console.error('Discord token verification failed:', res.status, errorText);
      return null;
    }
    return await res.json();
  };

  try {
    let data: any = await fetchProfile(accessToken);
    if (!data) data = await fetchProfile(`Bearer ${accessToken}`);
    if (!data?.id) {
      console.error('Discord: No user data in response');
      return null;
    }

    const username = String(data.global_name || data.username || '');
    return {
      provider_user_id: String(data.id),
      username: username || `discord_${data.id}`,
      avatar_url: data.avatar
        ? `https://cdn.discordapp.com/avatars/${data.id}/${data.avatar}.png?size=256`
        : undefined,
      provider: 'discord',
    };
  } catch (error) {
    console.error('Discord verification error:', error);
    return null;
  }
}

// Provider verification functions mapping
const providerVerifiers: Record<string, (token: string) => Promise<VerifiedUser | null>> = {
  mal: verifyMalToken,
  anilist: verifyAnilistToken,
  simkl: verifySimklToken,
  trakt: verifyTraktToken,
  mangabaka: verifyMangaBakaToken,
  mangaupdates: verifyMangaUpdatesToken,
  kitsu: verifyKitsuToken,
};

// Linked account providers: the 7 comment client types plus Discord
// (linked identity only — Discord has no commentum media id space).
const linkedProviderVerifiers: Record<string, (token: string) => Promise<VerifiedUser | null>> = {
  ...providerVerifiers,
  discord: verifyDiscordToken,
};

export async function verifyLinkedProviderToken(
  clientType: string,
  accessToken: string
): Promise<VerifiedUser | null> {
  const normalizedType = normalizeClientType(clientType);
  const verifier = linkedProviderVerifiers[normalizedType];
  if (!verifier) {
    console.error(`Unknown linked provider: ${clientType}`);
    return null;
  }
  return await verifier(accessToken);
}

// linked_*_id / linked_*_username column names per provider. Every lookup that
// walks a user's linked accounts should iterate this instead of hardcoding
// anilist/mal/simkl.
export const linkedClientColumns: Record<string, { id: string; username: string }> = {
  anilist: { id: 'linked_anilist_id', username: 'linked_anilist_username' },
  mal: { id: 'linked_mal_id', username: 'linked_mal_username' },
  simkl: { id: 'linked_simkl_id', username: 'linked_simkl_username' },
  trakt: { id: 'linked_trakt_id', username: 'linked_trakt_username' },
  mangabaka: { id: 'linked_mangabaka_id', username: 'linked_mangabaka_username' },
  mangaupdates: { id: 'linked_mangaupdates_id', username: 'linked_mangaupdates_username' },
  kitsu: { id: 'linked_kitsu_id', username: 'linked_kitsu_username' },
  discord: { id: 'linked_discord_id', username: 'linked_discord_username' },
};

// Alternate spellings clients may send for the same provider.
const clientTypeAliases: Record<string, string> = {
  myanimelist: 'mal',
};

/**
 * Canonical spelling of a client type ('myanimelist' -> 'mal').
 * Every lookup path in this codebase should go through this instead of
 * re-implementing the alias inline.
 */
export function normalizeClientType(clientType: string): string {
  const lower = (clientType || '').toLowerCase().trim();
  return clientTypeAliases[lower] ?? lower;
}

/**
 * Verify client access token with the appropriate provider
 * @param clientType - The client type: 'mal', 'anilist', 'simkl', 'trakt',
 *   'mangabaka', 'mangaupdates' or 'kitsu'
 * @param accessToken - The OAuth access token from the client
 * @returns VerifiedUser object with provider_user_id, username, avatar_url, provider
 */
export async function verifyClientToken(
  clientType: string, 
  accessToken: string
): Promise<VerifiedUser | null> {
  // Normalize client type
  const normalizedType = normalizeClientType(clientType);
  
  const verifier = providerVerifiers[normalizedType];
  if (!verifier) {
    console.error(`Unknown client type: ${clientType}`);
    return null;
  }
  
  return await verifier(accessToken);
}

/**
 * Get list of supported client types
 */
export function getSupportedClientTypes(): string[] {
  return Object.keys(providerVerifiers);
}

/**
 * Check if a client type is supported
 */
export function isClientTypeSupported(clientType: string): boolean {
  return normalizeClientType(clientType) in providerVerifiers;
}
