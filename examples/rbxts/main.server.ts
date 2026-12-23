// roblox-ts: `npm install @rbxts/archievery`, then use it from a server script.
import * as Archievery from "@rbxts/archievery";

const Players = game.GetService("Players");

Archievery.configure({ verbose: true });

// Module functions are dot calls; Client methods compile to colon calls.
const api = Archievery.createKey("ArchieveryMain");

Players.PlayerAdded.Connect((player) => {
	const standing = api.getMember(player);
	if (!standing.success) {
		warn(standing.error.code, standing.error.message);
		return;
	}
	print(`${player.Name}: ${standing.data.xp} XP, rank ${standing.data.rank?.name ?? "none"}`);
});

export function rewardWin(player: Player, medalNumber: number) {
	const xp = api.addXp(player, 25);
	if (!xp.success && xp.error.ambiguous) {
		if (xp.error.safeToResend) {
			// Right away, with the same key: the server still holds the first attempt and
			// replays it rather than applying it twice.
			api.addXp(player, 25, { idempotencyKey: xp.idempotencyKey });
		} else {
			warn(`XP for ${player.Name} may have applied (key ${xp.idempotencyKey}); not resending`);
		}
	}
	const medal = api.awardMedal(player, `#${medalNumber}`, { note: "Round win" });
	if (!medal.success) {
		warn(`medal failed: ${medal.error.code}`);
	}
}
