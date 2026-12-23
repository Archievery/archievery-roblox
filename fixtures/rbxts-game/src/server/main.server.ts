import * as Archievery from "@rbxts/archievery";
import { createKey } from "@rbxts/archievery";

const Players = game.GetService("Players");

Archievery.configure({ verbose: true });
const api = createKey("ArchieveryMain");

Players.PlayerAdded.Connect((player) => {
	const result = api.addXp(player, 10);
	if (result.success) {
		print(`${player.Name} now has ${result.data.xp.new} XP`);
	} else {
		warn(result.error.code, result.error.message, result.idempotencyKey);
	}
});

const ranks = api.getRanks();
if (ranks.success) {
	for (const rank of ranks.data) {
		print(rank.name, tonumber(rank.xpRequirement));
	}
}
