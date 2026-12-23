/* Archievery v3 for Roblox game servers: roblox-ts typings.

 Module functions are dot calls (`Archievery.createKey(...)`); Client methods are colon calls
 (`api.addXp(...)` in TypeScript compiles to `api:addXp(...)`). Every Client method yields.
*/

/** A code from the server, or one raised by this package (status 0). */
export type ErrorCode =
	| "VALIDATION_ERROR"
	| "XP_CHANGE_TOO_LARGE"
	| "INVALID_API_KEY"
	| "API_KEY_DISABLED"
	| "API_KEY_CLAN_MISMATCH"
	| "MISSING_GRANT"
	| "BANNED"
	| "RENAME_REQUIRED"
	| "OWNER_REVIEW_REQUIRED"
	| "FORBIDDEN"
	| "PREMIUM_REQUIRED"
	| "NOT_FOUND"
	| "CONFLICT"
	| "IDEMPOTENCY_IN_PROGRESS"
	| "PAYLOAD_TOO_LARGE"
	| "MODERATION_REJECTED"
	| "RATE_LIMITED"
	| "INTERNAL_ERROR"
	| "INVALID_ARGUMENT"
	| "HTTP_ERROR"
	| "HTTP_DISABLED"
	| "DECODE_ERROR"
	| "SECRET_NOT_FOUND"
	| "KEY_REMOVED"
	| "LOCAL_RATE_LIMITED"
	| "IDEMPOTENCY_KEY_EXHAUSTED"
	| "DEADLINE_EXCEEDED"
	| (string & {});

export interface ApiError {
	readonly code: ErrorCode;
	readonly message: string;
	/** HTTP status, or 0 when the error was raised locally. */
	readonly status: number;
	/** VALIDATION_ERROR: field -> messages. */
	readonly issues?: { readonly [field: string]: ReadonlyArray<string> };
	/** MISSING_GRANT: the grant the key lacks. */
	readonly grant?: string;
	/** PREMIUM_REQUIRED: the feature that needs Clan Premium. */
	readonly feature?: string;
	/** MODERATION_REJECTED: why. */
	readonly reason?: string;
	/** BANNED */
	readonly banReference?: string;
	/** BANNED */
	readonly appeal?: string;
	/** Seconds the server asked to wait (Retry-After). */
	readonly retryAfter?: number;
	/** True when a write may have applied, without a definitive answer. */
	readonly ambiguous?: boolean;
	/**
	 * Set with `ambiguous`. True when calling again right away with the same `idempotencyKey` is
	 * safe: the server still holds the unfinished attempt (for 120 s from its claim) or its stored
	 * answer, and replays that instead of applying it twice. For a batch, resend the whole batch
	 * unchanged. False after a server error (the server dropped the key), while the write is still
	 * running past that window or on another server, or for a write sent without a key: check the
	 * outcome first (for example with getMember) before sending it again. This relies on the
	 * server keeping its idempotency promise: it cannot if its own idempotency store is down.
	 */
	readonly safeToResend?: boolean;
	/** The decoded error body, when there was one. */
	readonly body?: unknown;
}

interface ResultFields {
	/** The last HTTP status (0 when nothing was sent). */
	readonly status: number;
	/** Requests sent for this call (0 for a cache hit). */
	readonly attempts: number;
	/** True when the server replayed a stored answer for this idempotency key. */
	readonly replayed: boolean;
	/**
	 * Writes: the idempotency key used (generated unless you gave one). Resend with it only when
	 * `error.ambiguous` and `error.safeToResend` are true. After a definite failure the server
	 * replays that same failure for this key for 24 h: use a new key to try again.
	 */
	readonly idempotencyKey?: string;
}

export interface Success<T> extends ResultFields {
	readonly success: true;
	readonly data: T;
	readonly error?: undefined;
}

export interface Failure extends ResultFields {
	readonly success: false;
	readonly data?: undefined;
	readonly error: ApiError;
}

export type Result<T> = Success<T> | Failure;


export interface PerKind {
	read?: number;
	write?: number;
}

export interface RetrySettings {
	/** Counted sends per call, polls and key hops excluded. Default 4. */
	maxAttempts?: number;
	/** Seconds. Default 0.5. */
	baseDelay?: number;
	/** Seconds. Default 15. */
	maxDelay?: number;
	/** The longest Retry-After to wait for, in seconds. Default 60. */
	maxRetryAfter?: number;
	/** Seconds after a write's first send during which it may be resent under its key. Default 105, below 115. */
	inProgressWindow?: number;
}

export interface RateLimitSettings {
	/** Default 600 per minute. */
	requestsPerKey?: number;
	/** Default 3000 per minute. */
	memberWritesPerKey?: number;
	/** Seconds a call may wait for budget before LOCAL_RATE_LIMITED. Default 60. */
	maxWait?: number;
}

/** Settings a key may override. */
export interface KeySettings {
	/** Print every request, retry and cache hit. Default false. */
	verbose?: boolean;
	/** Cache ranks and medals for the server's lifetime. Default true. */
	cache?: boolean;
	/** Generate an Idempotency-Key for every write. Default true. */
	idempotency?: boolean;
	/** Default "https://v3.archievery.net/v3". */
	baseUrl?: string;
	/** Whole seconds per request: a number for both, or { read, write }. Default { read: 30, write: 95 }. */
	timeout?: number | PerKind;
	/**
	 * Seconds for a whole call, retries included (batchXp: for each chunk of 100). Default
	 * { read: 60, write: 150 }.
	 */
	deadline?: number | PerKind;
	/** false: one attempt. Default on. */
	retries?: boolean | RetrySettings;
	/** false: never wait for budget (requests are still counted). Default on. */
	rateLimit?: boolean | RateLimitSettings;
}

export interface Settings extends KeySettings {
	/** This package's share of Roblox's 500 requests/min per server. Default 400. */
	robloxPerMinute?: number;
	/** Default 1200. */
	requestsPerClan?: number;
	/** Default 6000. */
	memberWritesPerClan?: number;
	/** Requests on the wire at once. Default 8. */
	maxConcurrent?: number;
	shutdown?: {
		/** Drain on game:BindToClose. Default true. */
		bindToClose?: boolean;
		/** Seconds, at most 29. Default 25. */
		drainTimeout?: number;
	};
}

interface KeyOptionsBase extends KeySettings {
	/** Defaults to the secret's name, or "default" for a raw key. 1–50 characters. */
	name?: string;
	/** Skips the GET /key lookup. */
	clanId?: string;
}

export interface SecretKeyOptions extends KeyOptionsBase {
	/** The name of a secret in the Secrets Store (domain *.archievery.net). */
	secret: string;
	key?: undefined;
}

export interface RawKeyOptions extends KeyOptionsBase {
	/** An `arc_…` key, or a Secret from HttpService.GetSecret. Prefer `secret`. */
	key: string | Secret;
	secret?: undefined;
}

export type KeyOptions = SecretKeyOptions | RawKeyOptions;

/** Options every write takes. */
export interface CallOptions {
	/** Your own key, or false for none. Generated when omitted. */
	idempotencyKey?: string | false;
	/** Whole seconds for each request of this call. */
	timeout?: number;
	/** Seconds for this whole call (batchXp: for each chunk of 100). */
	deadline?: number;
	retries?: boolean | RetrySettings;
}

/** A Player, a UserId, or a UserId as a string of digits. */
export type MemberRef = Player | number | string;
/** A medal id, its number in the clan, or "#N". */
export type MedalRef = string | number;
/** A whole number, or a string of digits for values past 2^53. */
export type XpAmount = number | string;
/** A DateTime, unix seconds, an ISO 8601 UTC string, or false for permanent. */
export type Expiry = DateTime | number | string | false;

// ── response shapes ──────────────────────────────────────────────────────────

export interface KeyInfo {
	readonly id: string;
	readonly name: string;
	readonly clanId: string;
	readonly grants: ReadonlyArray<string>;
	readonly maxXpChange?: string;
	readonly maxRankId?: string;
}

export interface ClanInfo {
	readonly id: string;
	readonly name: string;
	readonly description?: string;
	readonly clanType: string;
	readonly memberCount: number;
	readonly robloxGroupId?: string;
	readonly createdAt: string;
}

export interface Rank {
	readonly id: string;
	readonly name: string;
	readonly role: "GUEST" | "NORMAL" | "CLAN_OWNER" | (string & {});
	readonly position: number;
	/** XP values are strings: tonumber() them. */
	readonly xpRequirement: string;
	readonly locked: boolean;
	readonly skippedInPromotion: boolean;
	readonly color?: string;
	readonly robloxRoleId?: string;
}

export interface Medal {
	readonly id: string;
	readonly number: number;
	readonly name: string;
	readonly description?: string;
	readonly emoji?: string;
}

export interface MemberListItem {
	readonly robloxId: string;
	readonly username?: string;
	readonly xp: string;
	readonly rankId: string;
	readonly rankName: string;
	readonly rankPosition: number;
	readonly medalCount: number;
	readonly distinctMedalCount: number;
	readonly joinedAt?: string;
	readonly lastActive?: string;
	readonly blacklisted: boolean;
	readonly blacklistExpiresAt?: string;
	readonly trueXp?: string;
	readonly trueMedalCount?: number;
}

export interface MemberMedal {
	readonly medalId: string;
	readonly number: number;
	readonly count: number;
	readonly firstAwardedAt: string;
	readonly lastAwardedAt: string;
}

export interface MemberStanding {
	readonly robloxId: string;
	readonly username?: string;
	readonly xp: string;
	readonly rank?: Rank;
	readonly isMember: boolean;
	readonly joinedAt?: string;
	readonly lastActive?: string;
	readonly medals: ReadonlyArray<MemberMedal>;
	readonly blacklisted: boolean;
	readonly blacklistExpiresAt?: string;
	readonly trueXp?: string;
	readonly trueMedalCount?: number;
}

export interface MedalHolder {
	readonly robloxId: string;
	readonly username?: string;
	readonly count: number;
	readonly lastAwardedAt: string;
}

export interface JoinCheck {
	readonly key: string;
	readonly label: string;
	readonly required: boolean;
	readonly status: "PASS" | "FAIL" | "UNKNOWN" | "NOT_APPLICABLE" | (string & {});
	readonly text?: string;
	readonly detail?: string;
}

export interface JoinRequest {
	readonly robloxId: string;
	readonly username?: string;
	readonly source: "DASHBOARD" | "ROBLOX" | (string & {});
	readonly verdict: "READY" | "BLOCKED" | "WAITING" | "NO_CHECKS" | (string & {});
	readonly requestedAt: string;
	readonly expiresAt?: string;
	readonly checks: ReadonlyArray<JoinCheck>;
}

export interface BlacklistEntry {
	readonly id: string;
	readonly robloxId: string;
	readonly username?: string;
	readonly reason?: string;
	readonly expiresAt?: string;
	readonly createdBy?: string;
	readonly createdAt: string;
	readonly updatedAt: string;
	readonly retainedXp?: string;
	readonly retainedMedalCount?: number;
}

export interface XpChange {
	/** XP values are strings: tonumber() them. */
	readonly old?: string;
	readonly new?: string;
}

export interface XpResult {
	readonly robloxId: string;
	readonly xp: XpChange;
	readonly rankChangedTo?: Rank;
}

export interface BatchEntry {
	readonly robloxId: string;
	readonly applied: boolean;
	/**
	 * Its chunk failed without a definitive answer: it may have applied after all. To find out,
	 * resend the whole batch, unchanged and in the same order, with the same idempotency key
	 * (only if its chunk error has safeToResend). Resending just these members is a new request
	 * and can apply them twice.
	 */
	readonly ambiguous?: boolean;
	readonly xp?: XpChange;
	readonly rankChangedTo?: Rank;
	/** Why it was not applied. */
	readonly code?: string;
	readonly message?: string;
}

export interface BatchResult {
	readonly results: ReadonlyArray<BatchEntry>;
	/**
	 * One per chunk of 100 that failed (its members are in `results` with applied = false, and
	 * ambiguous = true when the chunk may have applied).
	 */
	readonly chunkErrors: ReadonlyArray<ApiError>;
}

export interface Page {
	readonly total: number;
	readonly skip: number;
	readonly take: number;
}

export interface MembersPage extends Page {
	readonly members: ReadonlyArray<MemberListItem>;
}

export interface HoldersPage extends Page {
	readonly holders: ReadonlyArray<MedalHolder>;
}

export interface JoinRequestsPage extends Page {
	readonly requests: ReadonlyArray<JoinRequest>;
}

export interface MemberMedals {
	readonly medals: ReadonlyArray<MemberMedal>;
	readonly totalAwards: number;
	readonly blacklisted: boolean;
}

export interface RankResult {
	readonly robloxId: string;
	/** The member's rank after the change; absent only if it could not be read back. */
	readonly rank?: Rank;
}

export interface JoinDecision {
	readonly robloxId: string;
	readonly outcome: "ACCEPTED" | "DECLINED" | "NOT_FOUND" | "ALREADY_DECIDED" | "BLACKLISTED" | "FAILED" | (string & {});
	/** True when this call accepted or declined the request. */
	readonly decided: boolean;
	readonly message?: string;
}

// ── queries ──────────────────────────────────────────────────────────────────

export interface MembersQuery {
	skip?: number;
	/** 1–100, default 25. */
	take?: number;
	sortBy?: "xp" | "rank" | "medalCount";
	sortDir?: "asc" | "desc";
	rankId?: string;
	/** At most 50 characters. */
	search?: string;
}

export interface PageQuery {
	skip?: number;
	take?: number;
}

export interface JoinRequestsQuery extends PageQuery {
	verdict?: "READY" | "WAITING" | "BLOCKED";
	search?: string;
	sort?: "oldest" | "newest";
}

export interface CacheReadOptions {
	/** Fetch again even if cached. */
	refresh?: boolean;
}

/** One named key. Every method yields and returns a Result; none throws. */
export interface Client {
	readonly name: string;

	/** Removes this key; calls on it then answer KEY_REMOVED. False if already removed. */
	remove(): boolean;
	/** Forgets this key's cached key info and its clan's ranks and medals. */
	clearCache(): void;

	/** @yields */
	getKeyInfo(options?: CacheReadOptions): Result<KeyInfo>;
	/** @yields */
	getClan(): Result<ClanInfo>;
	/** Cached for the server's lifetime unless `cache` is off. @yields */
	getRanks(options?: CacheReadOptions): Result<Array<Rank>>;
	/** Cached for the server's lifetime unless `cache` is off. @yields */
	getMedals(options?: CacheReadOptions): Result<Array<Medal>>;
	/** @yields */
	getMembers(query?: MembersQuery): Result<MembersPage>;
	/** @yields */
	getMember(member: MemberRef): Result<MemberStanding>;
	/** @yields */
	getMemberMedals(member: MemberRef): Result<MemberMedals>;
	/** @yields */
	getMedalHolders(medal: MedalRef, options?: PageQuery): Result<HoldersPage>;
	/** Needs Clan Premium. @yields */
	getJoinRequests(query?: JoinRequestsQuery): Result<JoinRequestsPage>;
	/** @yields */
	getBlacklist(): Result<Array<BlacklistEntry>>;

	/** @yields */
	addXp(member: MemberRef, amount: XpAmount, options?: CallOptions): Result<XpResult>;
	/** `amount` is how much to take away (0 or more). @yields */
	removeXp(member: MemberRef, amount: XpAmount, options?: CallOptions): Result<XpResult>;
	/** @yields */
	setXp(member: MemberRef, value: XpAmount, options?: CallOptions): Result<XpResult>;
	/**
	 * Many members at once: a list of { robloxId, amount } or a { [userId]: amount } map. Over 100
	 * changes are sent in chunks of 100 (keys `<key>.c1`, `<key>.c2`, …), each with its own
	 * deadline. The chunk keys follow the order of the changes (a map is sorted by user id), so a
	 * resend must send the same changes in the same order. @yields
	 */
	batchXp(
		changes: ReadonlyArray<{ robloxId: MemberRef; amount: XpAmount }> | { readonly [userId: number]: XpAmount },
		options?: CallOptions,
	): Result<BatchResult>;

	/** @yields */
	promote(member: MemberRef, options?: CallOptions): Result<RankResult>;
	/** @yields */
	demote(member: MemberRef, options?: CallOptions): Result<RankResult>;
	/** A rank id or a Rank from getRanks(), never a Roblox role number. @yields */
	setRank(member: MemberRef, rank: string | Rank, options?: CallOptions): Result<RankResult>;
	/** Back to Guest; XP, medals and any block are kept. @yields */
	removeMember(member: MemberRef, options?: CallOptions): Result<{ readonly robloxId: string }>;

	/** Needs Clan Premium. @yields */
	acceptJoinRequest(member: MemberRef, options?: CallOptions): Result<JoinDecision>;
	/** Needs Clan Premium. @yields */
	declineJoinRequest(member: MemberRef, options?: CallOptions): Result<JoinDecision>;

	/** @yields */
	awardMedal(
		member: MemberRef,
		medal: MedalRef,
		options?: CallOptions & { count?: number; note?: string | false },
	): Result<{ readonly robloxId: string; readonly medalId: string; readonly awarded: number; readonly total: number }>;
	/** @yields */
	unawardMedal(
		member: MemberRef,
		medal: MedalRef,
		options?: CallOptions & { all?: boolean },
	): Result<{ readonly robloxId: string; readonly medalId: string; readonly removed: number; readonly remaining: number }>;

	/** @yields */
	addToBlacklist(
		options: CallOptions & { robloxId: MemberRef; reason?: string | false; expiresAt?: Expiry },
	): Result<BlacklistEntry>;
	/** At least one of reason or expiresAt. @yields */
	updateBlacklistEntry(
		entryId: string,
		options: CallOptions & { reason?: string | false; expiresAt?: Expiry },
	): Result<BlacklistEntry>;
	/** @yields */
	removeBlacklistEntry(entryId: string, options?: CallOptions): Result<{ readonly entryId: string }>;
	/** Finds the member's entry with getBlacklist(), then removes it. NOT_FOUND if there is none. @yields */
	removeFromBlacklist(member: MemberRef, options?: CallOptions): Result<{ readonly entryId: string }>;
}

export declare const VERSION: string;
export declare const API_VERSION: "v3";

/** Global settings. Merges into earlier calls; unknown settings throw. */
export declare function configure(settings: Settings): void;

/**
 * Creates (or returns) a named key. A string is a Secrets Store name and names the key. Calling
 * it again with the same name, source and options returns the same key. Throws on setup
 * mistakes: unknown options, a malformed key, a name already used by another source or with
 * different options (clanId or settings), or a call on the client.
 */
export declare function createKey(options: string | KeyOptions): Client;

export declare function getKey(name: string): Client | undefined;

/** Yields until a key with this name is created, or `timeout` seconds pass (default 30). @yields */
export declare function waitForKey(name: string, timeout?: number): Client | undefined;

export declare function removeKey(name: string): boolean;

export declare function listKeys(): Array<string>;

/** A fresh idempotency key, to reuse across retries of one write. */
export declare function newIdempotencyKey(): string;

/** Forgets every cached rank, medal and key info. */
export declare function clearCache(): void;

/** Yields until running and queued calls finish, or `timeout` seconds pass. True when drained. @yields */
export declare function flush(timeout?: number): boolean;

/** Removes every key, clears caches and secrets. Settings and shared budgets are kept. */
export declare function quickClean(): boolean;
