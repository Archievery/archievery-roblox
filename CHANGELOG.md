# Changelog

## 1.0.0

First release, for the Archievery v3 API. Replaces the Bones v2 module; see "Migrating from Bones (v2)" in the README.

- Named keys from the Secrets Store or raw `arc_` keys: `createKey`, `getKey`, `waitForKey`, `removeKey`, `listKeys`, `quickClean`.
- Every call returns a Result; API calls never throw.
- Retries for reads, and for writes where they are safe. Writes that may have applied are flagged `ambiguous`, with `safeToResend` saying whether a resend with the same key is safe.
- Idempotency keys on every write, generated or your own, returned on every Result. Batches over 100 are chunked with derived keys.
- Client-side rate limiting per key, per clan and for Roblox's HTTP budget, with `rateLimit = false` to skip waiting.
- Server-lifetime caching of ranks, medals and key info, with `cache = false` to turn it off.
- Drains requests in flight on `BindToClose`; `flush()`.
- `verbose` logging.
- Ships to Wally (`minecraft2fun/archievery`), npm (`@rbxts/archievery`, with typings) and the Creator Store.
