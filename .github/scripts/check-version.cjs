const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..", "..");
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");

const found = {
	"package.json": JSON.parse(read("package.json")).version,
	"wally.toml": (read("wally.toml").match(/^version\s*=\s*"([^"]+)"/m) || [])[1],
	"src/init.luau": (read("src/init.luau").match(/^Archievery\.VERSION\s*=\s*"([^"]+)"/m) || [])[1],
	"CHANGELOG.md": (read("CHANGELOG.md").match(/^##\s+v?(\d+\.\d+\.\d+\S*)/m) || [])[1],
};
const tag = process.argv[2];
if (tag) {
	found[`tag ${tag}`] = tag.replace(/^refs\/tags\//, "").replace(/^v/, "");
}

const versions = new Set(Object.values(found));
if (versions.size !== 1 || versions.has(undefined)) {
	console.error("Version mismatch:");
	for (const [where, version] of Object.entries(found)) {
		console.error(`  ${where}: ${version ?? "(not found)"}`);
	}
	process.exit(1);
}
console.log([...versions][0]);
