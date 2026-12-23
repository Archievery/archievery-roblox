// Checks what roblox-ts emitted for src/server/main.server.ts: module functions are dot calls,
// Client methods are colon calls, and the import resolves to the package's src folder.
const fs = require("fs");
const path = require("path");

const dir = path.join(__dirname, "out", "server");
const file = ["main.server.luau", "main.server.lua"].map((f) => path.join(dir, f)).find(fs.existsSync);
if (!file) {
	console.error(`no compiled main.server.luau in ${dir}`);
	process.exit(1);
}
const out = fs.readFileSync(file, "utf8");

const checks = [
	["imports the package's src folder", /TS\.import\(script, .*"node_modules", "@rbxts", "archievery", "src"\)/],
	["configure is a dot call", /Archievery\.configure\(/],
	["createKey is a plain call", /(^|[^:\w])createKey\("ArchieveryMain"\)/m],
	["no colon call to a module function", /^(?![\s\S]*:(configure|createKey)\()/],
	["addXp is a colon call", /api:addXp\(player, 10\)/],
	["getRanks is a colon call", /api:getRanks\(\)/],
];
let failed = 0;
for (const [name, pattern] of checks) {
	const ok = pattern.test(out);
	console.log(`${ok ? "ok  " : "FAIL"} ${name}`);
	if (!ok) failed++;
}

const installed = path.join(__dirname, "node_modules", "@rbxts", "archievery");
for (const unwanted of ["default.project.json", "wally.toml", "tests", "tsconfig.json"]) {
	if (fs.existsSync(path.join(installed, unwanted))) {
		console.log(`FAIL the npm package must not contain ${unwanted}`);
		failed++;
	}
}
for (const wanted of ["src/init.luau", "src/index.d.ts", "src/Client.luau"]) {
	if (!fs.existsSync(path.join(installed, wanted))) {
		console.log(`FAIL the npm package is missing ${wanted}`);
		failed++;
	}
}

if (failed > 0) {
	console.error(`\n${failed} check(s) failed. Output:\n\n${out}`);
	process.exit(1);
}
console.log("\nrbxts fixture OK");
