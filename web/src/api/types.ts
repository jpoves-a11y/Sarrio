import type { RouteStats } from "../kit/trails/labels";
/** Tipos de la API: los mismos que los modelos de la app (`ios/Sarrio/Core/Models`). Fechas en ms. */

export type Visibility = "private" | "friends" | "public";

export interface Me {
  id: string;
  username: string;
  displayName: string;
  bio: string | null;
  avatarKey: string | null;
  city: string | null;
  usernameLocked?: boolean;
  defaultVisibility: Visibility;
  createdAt: number;
}

export interface PublicUser {
  id: string;
  username: string;
  displayName: string;
  bio?: string | null;
  avatarKey?: string | null;
  city?: string | null;
}

export interface PeakRef {
  id: number;
  name: string;
  nameEs: string | null;
  ele: number | null;
  lat: number;
  lon: number;
  range?: string | null;
}

export interface Ascent {
  id: string;
  userId: string;
  activityId: string | null;
  summitedAt: number;
  note: string | null;
  visibility: Visibility;
  peak: PeakRef;
}

export interface Activity {
  id: string;
  userId: string;
  source: string;
  sportType: string;
  title: string | null;
  startAt: number;
  durationS: number | null;
  distanceM: number | null;
  elevGainM: number | null;
  bbox: { minLat: number; minLon: number; maxLat: number; maxLon: number } | null;
  visibility: Visibility;
  createdAt: number;
  ascents?: Ascent[];
}

export interface Library {
  ascents: Ascent[];
  summary: { ascents: number; uniquePeaks: number; highestPeak: PeakRef | null };
}

export interface ActivityPage {
  activities: Activity[];
  nextBefore: number | null;
}

/** `[[lat, lon, ele?, t?]]` por segmento; `t` en segundos desde `startAt`. */
export type TrackJSON = (number | null)[][][];

export interface ActivityDetail {
  activity: Activity;
  ascents: Ascent[];
  track: TrackJSON;
}

export type BadgeTier = "bronze" | "silver" | "gold" | "special" | "legend";

export interface NewBadge {
  id: string;
  name: string;
  description: string;
  tier: BadgeTier;
  category: string;
  icon: string;
}

export interface ActivityWithAscents {
  activity: Activity;
  ascents: Ascent[];
  created?: boolean;
  rejectedPeakIds?: number[];
  newBadges?: NewBadge[];
}

export interface Badge extends NewBadge {
  earnedAt: number | null;
  activityId: string | null;
  ascentId: string | null;
  progress: { value: number; target: number } | null;
}

export interface BadgeCatalog {
  badges: Badge[];
  earned: number;
  total: number;
}

export type ChallengeMetric =
  | "elevation_gain"
  | "distance"
  | "summits"
  | "unique_peaks"
  | "activities"
  | "active_weeks"
  | "high_summits"
  | "sunrise_summits"
  | "max_activity_gain";

export interface ChallengeProgress {
  value: number;
  target: number;
  fraction: number;
  done: boolean;
  status: "active" | "upcoming" | "ended";
  periodStart: number | null;
  periodEnd: number | null;
}

export interface Challenge {
  id: string;
  slug: string | null;
  official: boolean;
  creatorId: string | null;
  title: string;
  description: string | null;
  visibility: Visibility;
  kind: "metric" | "peaks";
  metric: ChallengeMetric | null;
  target: number | null;
  sport: string | null;
  minEle: number | null;
  recurrence: string;
  window: string | null;
  badgeId: string | null;
  startsAt: number | null;
  endsAt: number | null;
  peakCount?: number | null;
  participants?: number | null;
  joined?: boolean | null;
  joinedAt?: number | null;
  completedAt?: number | null;
  progress?: ChallengeProgress | null;
  creator?: { id: string; username: string; displayName: string } | null;
}

export interface ChallengePeak extends PeakRef {
  done: boolean;
}

export interface ChallengeDetail {
  challenge: Challenge;
  peaks: ChallengePeak[];
}

export interface NewChallenge {
  kind: "metric" | "peaks";
  title: string;
  description?: string;
  visibility: Visibility;
  metric?: ChallengeMetric;
  target?: number;
  startsAt?: number;
  endsAt?: number;
  peakIds?: number[];
}

export type FriendStatus = "none" | "friends" | "outgoing" | "incoming" | "blocked" | "self";

export interface Person extends PublicUser {
  friendStatus?: FriendStatus;
  since?: number | null;
}

export interface FriendsList {
  friends: Person[];
  incoming: Person[];
  outgoing: Person[];
}

export interface UserProfile extends PublicUser {
  friendStatus: FriendStatus;
  summary: { ascents: number; uniquePeaks: number; highestPeak: PeakRef | null };
  ascents: Ascent[];
  badges: (NewBadge & { earnedAt: number })[];
}

export interface FeedItem {
  id: string;
  kind: "activity" | "ascent" | "badge" | "challenge_completed";
  at: number;
  visibility: Visibility;
  actor: PublicUser;
  likeCount: number;
  commentCount: number;
  likedByMe: boolean;
  activity?: Activity | null;
  route?: number[][][] | null;
  ascents?: Ascent[] | null;
  badge?: NewBadge | null;
  challenge?: { id: string; slug: string | null; title: string; kind: string; badgeId: string | null; official: boolean } | null;
  achievements?: FeedItem[] | null;
}

export interface FeedPage {
  items: FeedItem[];
  nextBefore: number | null;
}

export interface FeedComment {
  id: string;
  body: string;
  createdAt: number;
  author: PublicUser;
}

export interface AppNotification {
  id: string;
  kind: "friend_request" | "friend_accepted" | "like" | "comment" | "challenge_invite" | "badge" | string;
  actor: PublicUser | null;
  targetType: string | null;
  targetId: string | null;
  label: string | null;
  read: boolean;
  createdAt: number;
}

export interface BadgeCounts {
  notifications: number;
  feed: number;
  total: number;
}

export interface Totals {
  gain: number;
  distance: number;
  durationS: number;
  activities: number;
  summits: number;
  uniquePeaks: number;
}

export interface StatRecord {
  value: number;
  activityId: string;
  date: number;
  title: string | null;
}

export interface UserStats {
  year: number | null;
  years: number[];
  totals: Totals;
  previousTotals: Totals | null;
  cumulative: { current: number[][]; previous: number[][] } | null;
  monthly: { month: number; gain: number; distance: number; activities: number }[];
  yearly: { year: number; gain: number; activities: number }[];
  calendar: { start: string; days: { date: string; gain: number; activityIds: string[] }[] };
  streak: { current: number; best: number };
  records: {
    gain: StatRecord | null;
    distance: StatRecord | null;
    duration: StatRecord | null;
    climbRate: StatRecord | null;
    highestPeak: { name: string; ele: number | null; date: number; activityId: string | null; peakId: number } | null;
  };
  climbRates: { date: number; value: number; activityId: string }[];
  peaks: { id: number; name: string; ele: number | null; count: number }[];
}

export interface Leaderboard {
  metric: string;
  rows: { user: PublicUser; value: number; isMe: boolean }[];
}

export interface PrivacyZone {
  id: string;
  lat: number;
  lon: number;
  radiusM: number;
}

export interface PeakPack {
  cell: string;
  peaks: PeakRef[];
}

/** Una ruta por hacer (`/v1/routes`): un GPX importado o una ruta diseñada en Sarrio. */
export interface PlannedRoute {
  id: string;
  title: string | null;
  sportType: string;
  origin: "file" | "designed";
  distanceM: number | null;
  elevGainM: number | null;
  elevLossM: number | null;
  bbox: { minLat: number; minLon: number; maxLat: number; maxLon: number } | null;
  peaks: PeakRef[];
  createdAt: number;
  updatedAt: number | null;
  waypoints?: unknown[] | null;
  stats?: RouteStats | null;
}

export interface PlannedRouteDetail {
  route: PlannedRoute;
  /** `[[lat, lon, ele?]]` por segmento. */
  track: TrackJSON;
}
