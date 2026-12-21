import { enc, http, requestWithStatus } from "./client";
import type {
  Ascent,
  NewBadge,
  ActivityDetail,
  ActivityPage,
  ActivityWithAscents,
  AppNotification,
  BadgeCatalog,
  BadgeCounts,
  Challenge,
  ChallengeDetail,
  FeedComment,
  FeedPage,
  FriendsList,
  FriendStatus,
  Leaderboard,
  Library,
  Me,
  NewChallenge,
  PeakPack,
  PlannedRoute,
  PlannedRouteDetail,
  PeakRef,
  Person,
  PrivacyZone,
  PublicUser,
  UserProfile,
  UserStats,
  Visibility,
} from "./types";

/** Endpoints de la API, los mismos que usa la app (`APIClient.swift`). */
export const api = {
  config: () => http.get<{ mapboxToken: string | null }>("/v1/config"),

  // Acceso desde el ordenador
  webLoginStart: () =>
    http.post<{ code: string; pollToken: string; expiresAt: number; deviceLabel: string; qrUrl: string }>("/v1/auth/web/start"),
  webLoginPoll: (pollToken: string) => requestWithStatus<{ token: string; user: Me }>("POST", "/v1/auth/web/poll", { pollToken }),

  me: () => http.get<Me>("/v1/me"),
  updateMe: (update: Partial<Pick<Me, "displayName" | "bio" | "city" | "defaultVisibility">>) => http.patch<Me>("/v1/me", update),
  chooseUsername: (username: string) => http.post<Me>("/v1/me/username", { username }),
  usernameAvailable: (username: string) =>
    http.get<{ username: string; available: boolean; reason: string | null }>(`/v1/users/available?username=${enc(username)}`),
  uploadAvatar: (jpeg: Blob) => http.putRaw<{ avatarKey: string }>("/v1/me/avatar", jpeg, "image/jpeg"),
  deleteAvatar: () => http.delete("/v1/me/avatar"),
  deleteAccount: () => http.delete("/v1/me"),

  // Picos
  peaksVersion: () => http.get<{ version: number | null }>("/v1/peaks/version"),
  peakPack: (cell: string) => http.get<PeakPack>(`/v1/peaks/pack/${cell}`),
  peak: (id: number) => http.get<{ peak: PeakRef }>(`/v1/peaks/${id}`).then((r) => r.peak),
  addAscent: (peakId: number, summitedAt: number, note?: string) =>
    http.post<Ascent & { newBadges?: NewBadge[] }>("/v1/ascents", { peakId, summitedAt, note: note || undefined }),
  searchPeaks: (q: string, limit = 20) => http.get<{ peaks: PeakRef[] }>(`/v1/peaks/search?q=${enc(q)}&limit=${limit}`).then((r) => r.peaks),

  // Actividades y ascensiones
  uploadActivity: (body: unknown) => http.post<ActivityWithAscents>("/v1/activities", body),
  activities: (before?: number, limit = 50) =>
    http.get<ActivityPage>(`/v1/activities?limit=${limit}${before ? `&before=${before}` : ""}`),
  activity: (id: string) => http.get<ActivityDetail>(`/v1/activities/${enc(id)}`),
  updateActivity: (id: string, update: { title?: string; visibility?: Visibility }) =>
    http.patch<ActivityWithAscents>(`/v1/activities/${enc(id)}`, update),
  deleteActivity: (id: string) => http.delete(`/v1/activities/${enc(id)}`),
  library: () => http.get<Library>("/v1/ascents"),
  deleteAscent: (id: string) => http.delete(`/v1/ascents/${enc(id)}`),

  // Rutas por hacer
  plannedRoutes: () => http.get<{ routes: PlannedRoute[] }>("/v1/routes").then((r) => r.routes),
  plannedRoute: (id: string) => http.get<PlannedRouteDetail>(`/v1/routes/${enc(id)}`),
  savePlannedRoute: (body: unknown) => http.post<{ route: PlannedRoute; created: boolean }>("/v1/routes", body),
  updatePlannedRoute: (id: string, body: unknown) => http.put<{ route: PlannedRoute }>(`/v1/routes/${enc(id)}`, body),
  renamePlannedRoute: (id: string, title: string) => http.patch<{ route: PlannedRoute }>(`/v1/routes/${enc(id)}`, { title }),
  deletePlannedRoute: (id: string) => http.delete(`/v1/routes/${enc(id)}`),

  // Estadísticas
  stats: (year: number | null) => http.get<UserStats>(`/v1/me/stats?year=${year ?? "all"}`),
  myRoutes: () => http.get<{ routes: { activityId: string; points: number[][] }[] }>("/v1/me/routes").then((r) => r.routes),
  leaderboard: (metric: string) => http.get<Leaderboard>(`/v1/friends/leaderboard?metric=${enc(metric)}`),

  // Emblemas y retos
  badges: () => http.get<BadgeCatalog>("/v1/badges"),
  challenges: (scope: "featured" | "joined" | "mine") =>
    http.get<{ challenges: Challenge[] }>(`/v1/challenges?scope=${scope}`).then((r) => r.challenges),
  challenge: (id: string) => http.get<ChallengeDetail>(`/v1/challenges/${enc(id)}`),
  createChallenge: (body: NewChallenge) => http.post<{ challenge: Challenge }>("/v1/challenges", body).then((r) => r.challenge),
  joinChallenge: (id: string) => http.post<unknown>(`/v1/challenges/${enc(id)}/join`),
  leaveChallenge: (id: string) => http.delete(`/v1/challenges/${enc(id)}/join`),
  deleteChallenge: (id: string) => http.delete(`/v1/challenges/${enc(id)}`),

  // Social
  user: (username: string) => http.get<UserProfile>(`/v1/users/${enc(username)}`),
  searchUsers: (q: string) => http.get<{ users: Person[] }>(`/v1/users/search?q=${enc(q)}`).then((r) => r.users),
  friends: () => http.get<FriendsList>("/v1/friends"),
  sendFriendRequest: (userId: string) => http.post<{ status: FriendStatus }>(`/v1/friends/${enc(userId)}`).then((r) => r.status),
  acceptFriend: (userId: string) => http.post<{ status: FriendStatus }>(`/v1/friends/${enc(userId)}/accept`).then((r) => r.status),
  removeFriend: (userId: string) => http.delete(`/v1/friends/${enc(userId)}`),
  block: (userId: string) => http.post<unknown>(`/v1/blocks/${enc(userId)}`),
  unblock: (userId: string) => http.delete(`/v1/blocks/${enc(userId)}`),
  blocked: () => http.get<{ blocked: PublicUser[] }>("/v1/blocks").then((r) => r.blocked),
  report: (targetType: string, targetId: string, reason: string) => http.post<unknown>("/v1/reports", { targetType, targetId, reason }),
  feed: (before?: number) => http.get<FeedPage>(`/v1/feed${before ? `?before=${before}` : ""}`),
  markFeedSeen: () => http.post<BadgeCounts>("/v1/feed/seen"),
  like: (itemId: string) => http.post<unknown>(`/v1/likes/feed_item/${enc(itemId)}`),
  unlike: (itemId: string) => http.delete(`/v1/likes/feed_item/${enc(itemId)}`),
  comments: (itemId: string) => http.get<{ comments: FeedComment[] }>(`/v1/comments/feed_item/${enc(itemId)}`).then((r) => r.comments),
  addComment: (itemId: string, body: string) => http.post<FeedComment>(`/v1/comments/feed_item/${enc(itemId)}`, { body }),
  deleteComment: (id: string) => http.delete(`/v1/comments/${enc(id)}`),
  notifications: () => http.get<{ unread: number; notifications: AppNotification[] }>("/v1/notifications"),
  markNotificationsRead: () => http.post<unknown>("/v1/notifications/read"),
  badgeCounts: () => http.get<BadgeCounts>("/v1/me/badge"),

  // Zonas de privacidad
  privacyZones: () => http.get<{ zones: PrivacyZone[] }>("/v1/me/privacy-zones").then((r) => r.zones),
  addPrivacyZone: (lat: number, lon: number, radiusM: number) => http.post<PrivacyZone>("/v1/me/privacy-zones", { lat, lon, radiusM }),
  deletePrivacyZone: (id: string) => http.delete(`/v1/me/privacy-zones/${enc(id)}`),
};

/** URL pública de una foto de perfil (la clave cambia con cada foto). */
export const avatarURL = (userId: string, key: string) => `/avatars/${userId}/${key}.jpg`;
