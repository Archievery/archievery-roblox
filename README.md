# Archievery for Roblox

The Archievery v3 API client for Roblox game servers. It works from Luau (Wally or the Creator Store) and from roblox-ts, and handles:

- **Multiple named keys.** Keys are read from the Secrets Store, or passed in directly.
- **Results, never exceptions.** Every call returns `{ success, data | error, … }`.
- **Retries.** Writes are retried only when that is safe.
- **Idempotency keys.** One is generated for every write, or you supply your own. The key used is returned, and the Result says when resending with it is safe.
- **Rate limits.** The package stays under your key's, your clan's and Roblox's limits, and can be told not to wait.
- **Caching.** Ranks and medals are cached for the server's lifetime, and caching can be turned off.
- **Shutdown.** Requests in flight finish before the server closes.
- **Verbose logging.** One switch prints every request.

```lua
local Archievery = require(ServerScriptService.Archievery)
local api = Archievery.createKey("ArchieveryMain")   -- a secret in the Secrets Store

local res = api:addXp(player, 50)
if res.success then
	print("XP is now", res.data.xp.new)
else
	warn(res.error.code, res.error.message)
end
```

## Install

**Wally** (`wally.toml`). It is a server package:

```toml
[server-dependencies]
Archievery = "minecraft2fun/archievery@1.0.0"
```

Run `wally install`, then map `ServerPackages` into `ServerScriptService` in your Rojo project. Require it with `require(ServerScriptService.ServerPackages.Archievery)`.

**roblox-ts**:

```sh
npm install @rbxts/archievery
```

```ts
import * as Archievery from "@rbxts/archievery";
const api = Archievery.createKey("ArchieveryMain");
```

**Creator Store / model file.** Get the **Archievery** model from the Creator Store, or `Archievery.rbxm` from the GitHub release. Put it in `ServerScriptService`.

The package only runs on the server. Calling `createKey` on a client throws.

## Set up your key

1. Create a v3 API key in the Archievery dashboard. It starts with `arc_`. Keys from Archievery v2 (Bones) don't work on v3.
2. Turn on **Game Settings › Security › Allow HTTP Requests**.
3. Store the key as a secret. Its domain must be **`*.archievery.net`**.
   - **Studio (Play / Run):** Game Settings › Security › **Local Secrets**. Studio never reads the Creator Hub secrets.
   - **Live servers and Team Test:** Creator Hub › your experience › **Secrets**.
   - Servers read secrets when they start. Restart servers after you add or change one.
4. `Archievery.createKey("ArchieveryMain")` with the secret's name.

If the secret can't be read, calls return `SECRET_NOT_FOUND` with these steps in the message. The package retries reading it, at most once every 10 seconds, so a secret that is late at startup still works.

## Keys

```lua
-- From the Secrets Store. The key is named after the secret.
local api = Archievery.createKey("ArchieveryMain")

-- Any name, and per-key settings.
local xp = Archievery.createKey({ secret = "ArchieveryXp", name = "xp", cache = false })

-- A raw key (fine for a private place; prefer a secret). Named "default" unless named.
local dev = Archievery.createKey({ key = "arc_…", name = "studio" })

-- Skip the GET /key lookup when you know the clan id.
local fast = Archievery.createKey({ secret = "ArchieveryMain", name = "fast", clanId = "clan_…" })
```

- Calling `createKey` again with the **same name, source and options** returns the same client. Several scripts can each call it.
- The same name with a different source or different options throws.
- Clients with the same secret name, or the same raw key value, share rate budgets and idempotency keys, as the server does for one API key. The package can't see that two secrets hold the same key, so keep each API key in one secret.
- Other scripts can use `Archievery.getKey(name)`, or `Archievery.waitForKey(name, timeout?)`, which yields until the key exists.
- `Archievery.listKeys()` returns the names. `Archievery.removeKey(name)` and `client:remove()` remove one key. Clients that were removed answer `KEY_REMOVED`.

`createKey` throws on setup mistakes:

- unknown options
- both `secret` and `key`, or neither
- a malformed key
- a raw `arc_…` key passed where a secret name goes (the message never repeats the key)

### Quick clean

```lua
Archievery.quickClean()
```

Removes every key and clears all caches and secrets. Calls waiting on a removed key return `KEY_REMOVED`. Settings are kept. So are all rate budgets, the per-key ones included, because those requests were really sent: a key created again with the same secret continues where it left off.

## Results

Every client method yields and returns a Result. API calls never throw.

| Field | |
|---|---|
| `success` | `true` or `false` |
| `data` | the answer, when `success` |
| `error` | `{ code, message, status, … }`, when not |
| `status` | the last HTTP status (0 if nothing was sent) |
| `attempts` | requests sent (0 for a cache hit) |
| `replayed` | the server replayed a stored answer for this idempotency key |
| `idempotencyKey` | writes: the key used. See [Idempotency](#idempotency) for when resending with it is safe. |

XP values in answers are **strings**, because they can pass 2^53. Use `tonumber()` for display and math on normal values. You can send XP as a number or a string of digits.

`error` may also have:

| Field | When |
|---|---|
| `issues` | `VALIDATION_ERROR`: field name -> messages |
| `grant` | `MISSING_GRANT`: the grant the key lacks |
| `feature` | `PREMIUM_REQUIRED` |
| `reason` | `MODERATION_REJECTED` |
| `banReference`, `appeal` | `BANNED` |
| `retryAfter` | `RATE_LIMITED` |
| `ambiguous` | a write may have applied, without a clear answer |
| `safeToResend` | set with `ambiguous`. `true`: resending right away with the same `idempotencyKey` replays the first attempt's answer instead of applying twice. `false`: the server did not keep the key (it answered with an error), the write is still running past the window the key protects or on another server, or the write had no key; check the outcome before sending it again. |
| `body` | the raw error body |

### Error codes

| Code | Status | Meaning |
|---|---|---|
| `VALIDATION_ERROR` | 400 | The server refused a field. See `issues`. |
| `XP_CHANGE_TOO_LARGE` | 400 | Over the key's maximum XP change |
| `INVALID_API_KEY` | 401 | Unknown key. v2 keys must be recreated. |
| `API_KEY_DISABLED`, `API_KEY_CLAN_MISMATCH` | 403 | |
| `MISSING_GRANT` | 403 | The key lacks `grant` |
| `BANNED` | 403 | See `banReference` / `appeal` |
| `RENAME_REQUIRED`, `OWNER_REVIEW_REQUIRED`, `FORBIDDEN` | 403 | |
| `PREMIUM_REQUIRED` | 403 | Needs Clan Premium (`feature`) |
| `NOT_FOUND` | 404 | |
| `CONFLICT` | 409 | Can't be done right now, e.g. Roblox unreachable |
| `IDEMPOTENCY_IN_PROGRESS` | 409 | The same key is still running. The package waits for it, within 105 s of this server's first send of the key. |
| `PAYLOAD_TOO_LARGE` | 413 | |
| `MODERATION_REJECTED` | 422 | Text refused (`reason`) |
| `RATE_LIMITED` | 429 | Over a server budget. The package waits and retries. |
| `INTERNAL_ERROR` | 500 | |
| `INVALID_ARGUMENT` | 0 | A bad argument. Nothing was sent. |
| `HTTP_ERROR` | 0, or the HTTP status | Network failure (timeout, DNS, connection: status 0), or an answer that isn't JSON, such as a gateway 502 page |
| `HTTP_DISABLED` | 0 | Allow HTTP Requests is off |
| `DECODE_ERROR` | the HTTP status | The answer wasn't the expected JSON |
| `SECRET_NOT_FOUND` | 0 | See [Set up your key](#set-up-your-key) |
| `KEY_REMOVED` | 0 | The key was removed (`removeKey`, `quickClean`) |
| `LOCAL_RATE_LIMITED` | 0 | Waited `rateLimit.maxWait` for budget and gave up |
| `IDEMPOTENCY_KEY_EXHAUSTED` | 0 | See [Idempotency](#idempotency) |
| `DEADLINE_EXCEEDED` | 0 | The call ran out of its `deadline` |

Some problems are printed with `warn` even when verbose is off, at most once a minute each:

- a refused or disabled key
- a missing grant
- a ban
- HTTP turned off
- a secret that can't be read
- writes with an unclear outcome

## Idempotency

Every write sends an `Idempotency-Key`. The server stores the answer for 24 hours, and a repeat with the same key gets the stored answer (`replayed = true`) instead of running again. This is what makes retries safe.

That protection depends on the server. It holds an unfinished attempt for 120 seconds; it drops the key when it answers with a server error (`500`), since the write may or may not have gone through; and when its own idempotency store is unreachable, writes run unguarded. A lost answer that was really one of those can't be told apart from a plain timeout, so the package's automatic resend can, rarely, apply such a write twice.

- **Generated:** the default is a new GUID for each call, returned as `res.idempotencyKey`. It is set even when the call fails locally.
- **Your own:** pass `{ idempotencyKey = "round-42:123456" }`. Use 1–56 characters from `A-Z a-z 0-9 _ . : -`. Keys ending in `.r<digits>` or `.c<digits>` are reserved.
- **None:** `{ idempotencyKey = false }`, or `idempotency = false` in settings.

When a write fails with `ambiguous`, it may have applied. Resend it with the same key only when `safeToResend` is true, and right away. The server then replays the first attempt's answer, or runs it once if it never arrived:

```lua
local res = api:awardMedal(player, "#3")
if not res.success and res.error.ambiguous then
	if res.error.safeToResend then
		res = api:awardMedal(player, "#3", { idempotencyKey = res.idempotencyKey })
	else
		-- It may have applied, and the key no longer protects a resend. Look before sending it
		-- again, e.g. api:getMemberMedals(player).
	end
end
```

Resend once, without waiting: the server holds an unfinished first attempt for 120 seconds, and a write still running after that could run again. The package already resends lost answers itself within 105 seconds of this server's first send of the key, and reports `safeToResend = false` once that window has closed.

A write that failed without `ambiguous` did not apply.

A key is scoped to your API key, the method and the path, **not the body**. Reusing one key for a different amount on the same member replays the first answer. Use a new key for each logical write. `Archievery.newIdempotencyKey()` makes one.

A replayed answer is final for that key, failures included. To try again after a definite failure such as `CONFLICT`, use a new key, for example `key .. ":retry1"`.

`batchXp` sends more than 100 changes in chunks of 100, keyed `<key>.c1`, `<key>.c2`, …, each with its own `deadline`. Members of a chunk that may have applied are marked `ambiguous = true` in `results`, and that chunk's error in `chunkErrors` says whether a resend is safe. To find out, resend the **whole batch, unchanged and in the same order**, with the same key: it replays the chunks that already applied. (A map is sent sorted by user id, so the same map gives the same chunks.) Resending only the ambiguous members with that key is a new request and can apply them twice.

## Retries

On by default: up to 4 attempts per call, with exponential backoff and jitter, within the call's `deadline`.

| What happened | Reads | Writes with a key | Writes without a key |
|---|---|---|---|
| Not sent (DNS, connect) | retry | retry | retry |
| Timeout, connection lost, gateway 502–504 | retry | retry with the same key, only while within 105 s of the first send | stop, `ambiguous` |
| `500 INTERNAL_ERROR` | retry | stop, `ambiguous`, `safeToResend = false` (it may have applied, and the server dropped the key) | stop, `ambiguous` |
| `429 RATE_LIMITED` | wait `Retry-After`, retry | same | same |
| `409 IDEMPOTENCY_IN_PROGRESS` | | wait for it (1, 2, 4, 8, 15 s…), within 105 s of this server's first send of the key, if an earlier send from this server may hold it; otherwise (another server's attempt) stop at once, `safeToResend = false` | |
| Any other 4xx | stop | stop (after an unclear attempt, still `ambiguous`: a live answer such as "already at the highest rank" can follow an attempt that applied) | stop |

The server stores some 429 answers (member-write limits) under the key. When the package gets one of those back as a replay, it moves to a fresh key, `<key>.r1`, and so on up to `.r5`. Only replayed 429s do this; a live 429 is always retried with the same key. Past `.r5` the call returns `IDEMPOTENCY_KEY_EXHAUSTED`.

`retries = false` makes one attempt. Pass it as a setting, or per call: `api:addXp(p, 5, { retries = false })`.

## Rate limits

The package keeps you under these limits, so you should rarely see a server 429:

| Budget | Default |
|---|---|
| Requests per key | 600/min |
| Member writes per key | 3000/min. Each XP/rank/medal write counts 1; a batch counts one per member. |
| Requests per clan, shared by your keys on this server | 1200/min |
| Member writes per clan | 6000/min |
| Roblox HTTP, shared by every script on the server | 400/min of Roblox's 500 |
| Requests on the wire at once | 8 |

Each key waits in its own queue, so one busy key never holds up another. A call that would wait longer than `rateLimit.maxWait` (60 s) returns `LOCAL_RATE_LIMITED`. The server's `RateLimit-*` headers keep the counts in step.

`rateLimit = false` (globally or per key) stops waiting for budget. Requests are still counted, so other keys stay accurate. Server 429s are still retried unless `retries = false`.

## Caching

`getRanks()` and `getMedals()` are cached per clan for the server's lifetime, and so is `getKeyInfo()` per key. Concurrent first calls share one request. Each call returns its own copy, so sorting or editing the table is safe.

```lua
api:getRanks({ refresh = true })         -- fetch again
api:clearCache()                         -- this key and its clan
Archievery.clearCache()                  -- everything
Archievery.createKey({ secret = "X", cache = false })   -- never cache for this key
Archievery.configure({ cache = false })                 -- never cache
```

## Settings

```lua
Archievery.configure({
	verbose = true,
	timeout = { read = 30, write = 95 },
	retries = { maxAttempts = 3 },
	rateLimit = { maxWait = 30 },
})
```

| Setting | Default | |
|---|---|---|
| `verbose` | `false` | Print every request, retry, wait and cache hit |
| `cache` | `true` | Cache ranks, medals and key info |
| `idempotency` | `true` | Generate an idempotency key for every write |
| `baseUrl` | `https://v3.archievery.net/v3` | |
| `timeout` | `{ read = 30, write = 95 }` | Whole seconds per request, 1–110. A number sets both. |
| `deadline` | `{ read = 60, write = 150 }` | Seconds for a whole call, retries and the clan lookup included (each chunk of a big `batchXp` gets its own) |
| `retries` | `{ maxAttempts = 4, baseDelay = 0.5, maxDelay = 15, maxRetryAfter = 60, inProgressWindow = 105 }` | `false` for one attempt |
| `rateLimit` | `{ requestsPerKey = 600, memberWritesPerKey = 3000, maxWait = 60 }` | `false` to never wait |
| `robloxPerMinute` | `400` | Global only |
| `requestsPerClan` | `1200` | Global only |
| `memberWritesPerClan` | `6000` | Global only |
| `maxConcurrent` | `8` | Global only |
| `shutdown` | `{ bindToClose = true, drainTimeout = 25 }` | Global only |

Precedence: per call, then per key (`createKey` options), then `configure`, then defaults. Per call you can set `idempotencyKey`, `timeout`, `deadline` and `retries`. Unknown settings throw.

## Shutdown

On the first `createKey` the package binds to `game:BindToClose`. When the server closes:

1. Calls sleeping before a retry wake up.
2. Waits are cut to fit the time left.
3. The close waits up to `drainTimeout` seconds (25) for requests in flight.

Writes you start from your own `BindToClose` still go out. `Archievery.flush(timeout?)` waits for everything running to finish at any time.

## API

Module functions use a dot, client methods use a colon (`api:addXp`). Every client method yields.

**Module:** `configure`, `createKey`, `getKey`, `waitForKey`, `removeKey`, `listKeys`, `newIdempotencyKey`, `clearCache`, `flush`, `quickClean`, `VERSION`, `API_VERSION`.

`member` is a `Player`, a UserId, or a UserId string. `medal` is a medal id, its number, or `"#3"`.

| Method | `data` |
|---|---|
| `getKeyInfo({ refresh? })` | `{ id, name, clanId, grants, maxXpChange?, maxRankId? }` |
| `getClan()` | `{ id, name, description?, clanType, memberCount, robloxGroupId?, createdAt }` |
| `getRanks({ refresh? })` | `{ Rank }` |
| `getMedals({ refresh? })` | `{ Medal }` |
| `getMembers({ skip?, take?, sortBy?, sortDir?, rankId?, search? })` | `{ members, total, skip, take }` |
| `getMember(member)` | `{ robloxId, xp, rank?, isMember, medals, blacklisted, … }` |
| `getMemberMedals(member)` | `{ medals, totalAwards, blacklisted }` |
| `getMedalHolders(medal, { skip?, take? })` | `{ holders, total, skip, take }` |
| `getJoinRequests({ verdict?, search?, sort?, skip?, take? })` | `{ requests, total, skip, take }`. Clan Premium. |
| `getBlacklist()` | `{ BlacklistEntry }` |
| `addXp(member, amount, opts?)` | `{ robloxId, xp = { old, new }, rankChangedTo? }` |
| `removeXp(member, amount, opts?)` | same; `amount` is how much to take away |
| `setXp(member, value, opts?)` | same |
| `batchXp(changes, opts?)` | `{ results, chunkErrors }`. `changes` is `{ { robloxId, amount } }` or `{ [userId] = amount }`. |
| `promote(member, opts?)` / `demote(member, opts?)` | `{ robloxId, rank? }` |
| `setRank(member, rank, opts?)` | `{ robloxId, rank? }`. `rank` is a rank id or a Rank, not a Roblox role number. |
| `removeMember(member, opts?)` | `{ robloxId }`. Back to Guest; XP and medals are kept. |
| `acceptJoinRequest(member, opts?)` / `declineJoinRequest(member, opts?)` | `{ robloxId, outcome, decided, message? }`. Clan Premium. |
| `awardMedal(member, medal, { count?, note? })` | `{ robloxId, medalId, awarded, total }` |
| `unawardMedal(member, medal, { all? })` | `{ robloxId, medalId, removed, remaining }` |
| `addToBlacklist({ robloxId, reason?, expiresAt? })` | `BlacklistEntry` |
| `updateBlacklistEntry(entryId, { reason?, expiresAt? })` | `BlacklistEntry` |
| `removeBlacklistEntry(entryId, opts?)` | `{ entryId }` |
| `removeFromBlacklist(member, opts?)` | `{ entryId }`; finds the member's entry first |
| `clearCache()`, `remove()`, `name` | |

`expiresAt` is a `DateTime`, unix seconds, or an ISO 8601 UTC string. `false` means permanent. `reason = false` clears the reason.

`batchXp` succeeds when at least one chunk applied. Members of failed chunks come back with `applied = false` and the chunk's `code`. A write can succeed and still not apply: `applied = false` in a batch, or `decided = false` on a join request. Verbose mode prints these.

## Migrating from Bones (v2)

| Bones | Archievery v3 |
|---|---|
| `ArchieveryId` + `ApiKey` at the top of the module | `Archievery.createKey("SecretName")`. The clan comes from the key. |
| v2 API key | Create a new `arc_` key. v2 keys are refused (`INVALID_API_KEY`). |
| returns data or `false` | returns a Result: check `res.success`, read `res.data` / `res.error` |
| `getUserData(id)` | `getMember(id)` |
| `setXp` / `addXp` / `removeXp` | same names; the answer is `data.xp.old` / `data.xp.new` as **strings** |
| `getRanks()` / `getMedals()` | same, cached |
| `awardMedal(id, medalId)` | `awardMedal(id, medal, { count?, note? })` |
| `unawardMedal(id, medalId)` | `unawardMedal(id, medal, { all? })` |
| `getBlacklists()` | `getBlacklist()` |
| `promoteUser(id)` / `demoteUser(id)` | `promote(id)` / `demote(id)` |
| `setUserRank(id, rankId)` | `setRank(id, rank)`, which takes a v3 rank id (from `getRanks()`), not a number |
| `nextRank` / `previousRank` | gone; use `getRanks()` and `position` |
| XP over the key's limit was clamped | `XP_CHANGE_TOO_LARGE` |
| `Verbose = true` by default | `verbose = false` by default; `Archievery.configure({ verbose = true })` |
| module functions: `API.addXp(...)` | client methods: `api:addXp(...)` |

## Development

Tools are pinned in `rokit.toml` (`rokit install`, with [Rokit](https://github.com/rojo-rbx/rokit)). Node is needed for the roblox-ts build.

```sh
stylua --check src examples
selene generate-roblox-std && selene src examples
mkdir -p build && rojo build -o build/Archievery.rbxm
```

Maintainers: see [RELEASING.md](https://github.com/Archievery/archievery-roblox/blob/main/.github/RELEASING.md). To report a vulnerability, see [SECURITY.md](https://github.com/Archievery/archievery-roblox/blob/main/.github/SECURITY.md).

## License

MIT
