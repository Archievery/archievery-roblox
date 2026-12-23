--!strict

--results
export type ErrorCode =
	--server
	"VALIDATION_ERROR"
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
	--package
	| "INVALID_ARGUMENT"
	| "HTTP_ERROR"
	| "HTTP_DISABLED"
	| "DECODE_ERROR"
	| "SECRET_NOT_FOUND"
	| "KEY_REMOVED"
	| "LOCAL_RATE_LIMITED"
	| "IDEMPOTENCY_KEY_EXHAUSTED"
	| "DEADLINE_EXCEEDED"
	| string

export type ApiError = {
	code: ErrorCode,
	message: string,
	-- HTTP status, or 0 for local.
	status: number,
	issues: { [string]: { string } }?,
	grant: string?,
	feature: string?,
	reason: string?,
	banReference: string?,
	appeal: string?,
	retryAfter: number?,
	ambiguous: boolean?,
	safeToResend: boolean?,
	body: any?,
}

export type Result<T> = {
	success: boolean,
	data: T?,
	error: ApiError?,
	status: number,
	attempts: number,
	replayed: boolean,
	idempotencyKey: string?,
}

--settings
export type PerKind = { read: number?, write: number? }

export type RetrySettings = {
	maxAttempts: number?,
	baseDelay: number?,
	maxDelay: number?,
	maxRetryAfter: number?,
	inProgressWindow: number?,
}

export type RateLimitSettings = {
	requestsPerKey: number?,
	memberWritesPerKey: number?,
	maxWait: number?,
}

export type ShutdownSettings = {
	bindToClose: boolean?,
	drainTimeout: number?,
}

export type Settings = {
	verbose: boolean?,
	cache: boolean?,
	idempotency: boolean?,
	baseUrl: string?,
	timeout: (number | PerKind)?,
	deadline: (number | PerKind)?,
	retries: (boolean | RetrySettings)?,
	rateLimit: (boolean | RateLimitSettings)?,
	--global only
	robloxPerMinute: number?,
	requestsPerClan: number?,
	memberWritesPerClan: number?,
	maxConcurrent: number?,
	shutdown: ShutdownSettings?,
}

export type ResolvedRetries = {
	enabled: boolean,
	maxAttempts: number,
	baseDelay: number,
	maxDelay: number,
	maxRetryAfter: number,
	inProgressWindow: number,
}

export type ResolvedRateLimit = {
	enabled: boolean,
	requestsPerKey: number,
	memberWritesPerKey: number,
	maxWait: number,
}

export type Resolved = {
	verbose: boolean,
	cache: boolean,
	idempotency: boolean,
	baseUrl: string,
	timeout: { read: number, write: number },
	deadline: { read: number, write: number },
	retries: ResolvedRetries,
	rateLimit: ResolvedRateLimit,
	robloxPerMinute: number,
	requestsPerClan: number,
	memberWritesPerClan: number,
	maxConcurrent: number,
	shutdown: { bindToClose: boolean, drainTimeout: number },
}

--options
export type KeyOptions = {
	secret: string?,
	key: any?, -- string | Secret
	name: string?,
	clanId: string?,
	verbose: boolean?,
	cache: boolean?,
	idempotency: boolean?,
	baseUrl: string?,
	timeout: (number | PerKind)?,
	deadline: (number | PerKind)?,
	retries: (boolean | RetrySettings)?,
	rateLimit: (boolean | RateLimitSettings)?,
}

export type CallOptions = {
	idempotencyKey: (string | boolean)?,
	timeout: number?,
	deadline: number?,
	retries: (boolean | RetrySettings)?,
}

export type MedalAwardOptions = CallOptions & { count: number?, note: (string | boolean)? }
export type MedalUnawardOptions = CallOptions & { all: boolean? }
export type BlacklistAddOptions = CallOptions & {
	robloxId: any,
	reason: (string | boolean)?,
	expiresAt: any?,
}
export type BlacklistUpdateOptions = CallOptions & {
	reason: (string | boolean)?,
	expiresAt: any?,
}

export type MembersQuery = {
	skip: number?,
	take: number?,
	sortBy: ("xp" | "rank" | "medalCount")?,
	sortDir: ("asc" | "desc")?,
	rankId: string?,
	search: string?,
}

export type PageQuery = { skip: number?, take: number? }

export type JoinRequestsQuery = {
	verdict: ("READY" | "WAITING" | "BLOCKED")?,
	search: string?,
	sort: ("oldest" | "newest")?,
	skip: number?,
	take: number?,
}

export type CacheReadOptions = { refresh: boolean? }

--responses
export type KeyInfo = {
	id: string,
	name: string,
	clanId: string,
	grants: { string },
	maxXpChange: string?,
	maxRankId: string?,
}

export type ClanInfo = {
	id: string,
	name: string,
	description: string?,
	clanType: string,
	memberCount: number,
	robloxGroupId: string?,
	createdAt: string,
}

export type Rank = {
	id: string,
	name: string,
	role: string,
	position: number,
	xpRequirement: string,
	locked: boolean,
	skippedInPromotion: boolean,
	color: string?,
	robloxRoleId: string?,
}

export type Medal = {
	id: string,
	number: number,
	name: string,
	description: string?,
	emoji: string?,
}

export type MemberListItem = {
	robloxId: string,
	username: string?,
	xp: string,
	rankId: string,
	rankName: string,
	rankPosition: number,
	medalCount: number,
	distinctMedalCount: number,
	joinedAt: string?,
	lastActive: string?,
	blacklisted: boolean,
	blacklistExpiresAt: string?,
	trueXp: string?,
	trueMedalCount: number?,
}

export type MemberMedal = {
	medalId: string,
	number: number,
	count: number,
	firstAwardedAt: string,
	lastAwardedAt: string,
}

export type MemberStanding = {
	robloxId: string,
	username: string?,
	xp: string,
	rank: Rank?,
	isMember: boolean,
	joinedAt: string?,
	lastActive: string?,
	medals: { MemberMedal },
	blacklisted: boolean,
	blacklistExpiresAt: string?,
	trueXp: string?,
	trueMedalCount: number?,
}

export type MedalHolder = {
	robloxId: string,
	username: string?,
	count: number,
	lastAwardedAt: string,
}

export type JoinCheck = {
	key: string,
	label: string,
	required: boolean,
	status: string,
	text: string?,
	detail: string?,
}

export type JoinRequest = {
	robloxId: string,
	username: string?,
	source: string,
	verdict: string,
	requestedAt: string,
	expiresAt: string?,
	checks: { JoinCheck },
}

export type BlacklistEntry = {
	id: string,
	robloxId: string,
	username: string?,
	reason: string?,
	expiresAt: string?,
	createdBy: string?,
	createdAt: string,
	updatedAt: string,
	retainedXp: string?,
	retainedMedalCount: number?,
}

export type XpChange = { old: string?, new: string? }

export type XpResult = {
	robloxId: string,
	xp: XpChange,
	rankChangedTo: Rank?,
}

export type BatchEntry = {
	robloxId: string,
	applied: boolean,
	ambiguous: boolean?,
	xp: XpChange?,
	rankChangedTo: Rank?,
	code: string?,
	message: string?,
}

export type BatchResult = { results: { BatchEntry }, chunkErrors: { ApiError } }

export type RankResult = { robloxId: string, rank: Rank? }
export type MemberRemoved = { robloxId: string }
export type JoinDecisionResult = { robloxId: string, outcome: string, decided: boolean, message: string? }
export type MedalAwardResult = { robloxId: string, medalId: string, awarded: number, total: number }
export type MedalUnawardResult = { robloxId: string, medalId: string, removed: number, remaining: number }
export type BlacklistRemoved = { entryId: string }

export type MembersPage = { members: { MemberListItem }, total: number, skip: number, take: number }
export type MemberMedals = { medals: { MemberMedal }, totalAwards: number, blacklisted: boolean }
export type HoldersPage = { holders: { MedalHolder }, total: number, skip: number, take: number }
export type JoinRequestsPage = { requests: { JoinRequest }, total: number, skip: number, take: number }

--roblox
export type HttpRequest = {
	Url: string,
	Method: string,
	Headers: { [string]: any },
	Body: string?,
	Timeout: number?,
}

export type HttpResponse = {
	Success: boolean,
	StatusCode: number,
	StatusMessage: string?,
	Headers: { [string]: string },
	Body: string,
}

export type Platform = {
	request: (req: HttpRequest) -> HttpResponse,
	jsonEncode: (value: any) -> string,
	jsonDecode: (text: string) -> any,
	getSecret: (name: string) -> any,
	isSecret: (value: any) -> boolean,
	withBearer: (credential: any) -> any,
	guid: () -> string,
	urlEncode: (text: string) -> string,
	isoDate: (unixSeconds: number) -> string,
	dateTimeToIso: (value: any) -> string?,
	userIdOf: (value: any) -> number?,
	isServer: () -> boolean,
	bindToClose: (callback: () -> ()) -> (),
	clock: () -> number,
	now: () -> number,
	random: () -> number,
	wait: (seconds: number) -> (),
	spawn: (fn: (...any) -> ...any, ...any) -> thread,
	defer: (fn: (...any) -> ...any, ...any) -> thread,
	delay: (seconds: number, fn: (...any) -> ...any, ...any) -> thread,
	cancel: (thread: thread) -> (),
	running: () -> thread,
	yield: () -> ...any,
	resume: (thread: thread, ...any) -> (),
	deferResume: (thread: thread, ...any) -> (),
	print: (message: string) -> (),
	warn: (message: string) -> (),
}

return nil
