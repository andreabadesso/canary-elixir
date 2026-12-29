/**
 * Makes the searchable copy of TibiaWiki out of what fetch-wiki.ts brought.
 * Usage: bun scripts/bake-wiki.ts <wiki.sqlite> <pages.ndjson>...
 */
import { Database } from "bun:sqlite";
import { readFileSync, rmSync, statSync } from "node:fs";
import { clean, pieces, worthKeeping } from "../src/wiki/text.ts";

const [to, ...from] = process.argv.slice(2);
if (!to || !from.length) throw new Error("usage: bun scripts/bake-wiki.ts <wiki.sqlite> <pages.ndjson>...");
const pages = new Map<string, string>();
const other = new Map<string, string[]>();
for (const line of from.flatMap((file) => readFileSync(file, "utf8").split("\n"))) {
	if (!line) continue;
	const { title, text } = JSON.parse(line) as { title: string; text: string };
	const target = text.match(/^\s*#redirect:?\s*\[\[:?([^\]|#]+)/i)?.[1]?.trim().replace(/_/g, " ");
	if (target) other.set(target, [...(other.get(target) ?? []), title]);
	else if (worthKeeping(title, text)) pages.set(title, text);
}
rmSync(to, { force: true });
const db = new Database(to);
db.exec("PRAGMA page_size=4096; PRAGMA journal_mode=OFF; CREATE VIRTUAL TABLE wiki USING fts5(title, names, section, body, tokenize='porter unicode61 remove_diacritics 2', detail=column); CREATE TABLE about(note TEXT); CREATE TABLE hunts(title TEXT, city TEXT, place TEXT, knight INT, paladin INT, mage INT, exp TEXT, loot TEXT); CREATE TABLE spots(title TEXT COLLATE NOCASE PRIMARY KEY, x INT, y INT, z INT, monster TEXT, city TEXT) WITHOUT ROWID; CREATE TABLE titles(name TEXT COLLATE NOCASE PRIMARY KEY, title TEXT, first INT) WITHOUT ROWID");
db.query("INSERT INTO about VALUES (?)").run(`TibiaWiki, https://tibia.fandom.com, CC BY-SA 3.0, copied ${statSync(from[0]).mtime.toISOString().slice(0, 10)}`);
const insert = db.query("INSERT INTO wiki(title, names, section, body) VALUES (?, ?, ?, ?)");
const alias = db.query("INSERT OR IGNORE INTO titles VALUES (?, ?, ?)");
const spot = db.query("INSERT OR IGNORE INTO spots VALUES (?, ?, ?, ?, ?, ?)");
const hunt = db.query("INSERT INTO hunts VALUES (?, ?, ?, ?, ?, ?, ?, ?)");
let count = 0;
db.transaction(() => {
	for (const [title, text] of pages) {
		const parts = pieces(clean(text));
		for (const { section, body } of parts) insert.run(title, (other.get(title) ?? []).join(", "), section, body);
		for (const name of [title, ...(other.get(title) ?? [])]) if (parts.length) alias.run(name, title, count + 1);
		count += parts.length;
		// "129.74" is 129 * 256 + 74. The entrance, when the card of the place gives it, otherwise the first spot of the article.
		const isHunt = /\{\{Infobox[ _]Hunt\s*[|\n]/i.test(text);
		const map = /\{\{Mapper Coords\|(\d+)\.(\d+)\|(\d+)\.(\d+)\|(\d+)/i;
		const found = text.match(/^\|\s*location\s*=.*$/m)?.[0].match(map) ?? text.match(map);
		const [x, y, z] = found ? [+found[1] * 256 + +found[2], +found[3] * 256 + +found[4], +found[5]] : [];
		const card = (key: string) => (isHunt && text.match(new RegExp(`^\\|\\s*${key}\\s*=\\s*(.+?)\\s*$`, "m"))?.[1].replace(/[[\]]/g, "")) || null;
		if (parts.length && (found || isHunt)) spot.run(title, x ?? null, y ?? null, z ?? null, card("image"), card("city"));
		if (!isHunt) continue;
		const whole = parts.map(({ body }) => body).join("\n");
		const fact = (key: string) => whole.match(new RegExp(`^${key}: (.+)$`, "m"))?.[1] ?? null;
		const level = (key: string) => Number(fact(key)?.match(/\d+/)?.[0] ?? 0) || null;
		const row = [level("lvlknights"), level("lvlpaladins"), level("lvlmages")];
		if (row.some(Boolean)) hunt.run(title, fact("city"), fact("location"), ...row, fact("exp"), fact("loot"));
	}
})();
db.exec("INSERT INTO wiki(wiki) VALUES('optimize'); VACUUM");
db.close();
console.log(`${pages.size} articles, ${count} pieces, ${Math.round(statSync(to).size / 1e6)} MB`);
