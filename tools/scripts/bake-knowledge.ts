/** Extracts shops, NPC roles, foods and spells from the server's Lua files. */
import { readFileSync, readdirSync, writeFileSync, mkdirSync } from "node:fs";
import { join, resolve } from "node:path";

const server = resolve(process.argv[2] ?? join(import.meta.dir, "../../server"));
const out = resolve(process.argv[3] ?? join(import.meta.dir, "../data"));
mkdirSync(out, { recursive: true });
const text = (path: string) => readFileSync(path, "utf8");

export type ShopRow = { id: number; name: string; buy?: number; sell?: number; subType?: number };
export type NpcRecord = { role: string; shop: ShopRow[]; keywords: string[] };

const npcs: Record<string, NpcRecord> = {};
const npcDir = join(server, "data-otservbr-global/npc");
for (const file of readdirSync(npcDir)) {
	if (!file.endsWith(".lua")) continue;
	const source = text(join(npcDir, file));
	const name = source.match(/internalNpcName = "([^"]*)"/)?.[1];
	if (!name) continue;
	const shop = new Map<string, ShopRow>();
	for (const row of source.matchAll(/\{\s*itemName\s*=\s*"([^"]*)"([^{}]*)\}/g)) {
		const number = (key: string) => {
			const value = row[2].match(new RegExp(`\\b${key}\\s*=\\s*(\\d+)`))?.[1];
			return value === undefined ? undefined : Number(value);
		};
		const id = number("clientId");
		if (!id) continue;
		const subType = number("count") ?? number("subType");
		shop.set(`${id}:${subType ?? 0}:${number("buy") ? "b" : "s"}`, { id, name: row[1], buy: number("buy"), sell: number("sell"), subType });
	}
	const bubble = source.match(/speechBubble = SPEECHBUBBLE_(\w+)/)?.[1]?.toLowerCase();
	const keywords = [...source.matchAll(/addKeyword\(\{\s*"([^"]+)"/g)].map((match) => match[1]);
	for (const travel of source.matchAll(/^addTravelKeyword\("([^"]+)"/gm)) keywords.push(travel[1]);
	const banks = /:parseBank\(/.test(source);
	npcs[name] = { role: banks ? "banker" : shop.size ? "trader" : (bubble === "banker" ? "normal" : (bubble ?? "normal")), shop: [...shop.values()], keywords: [...new Set(keywords)].slice(0, 40) };
}

const foods = [...text(join(server, "data/scripts/actions/items/foods.lua")).matchAll(/^\s*\[(\d+)\] = \{/gm)].map((match) => Number(match[1]));

const spells: { name: string; words: string; group: string; level: number; mana: number; vocations: string[]; range?: number; aggressive: boolean; needTarget: boolean }[] = [];
const spellDir = join(server, "data/scripts/spells");
for (const file of readdirSync(spellDir, { recursive: true }) as string[]) {
	if (!file.endsWith(".lua") || file.includes("#")) continue;
	const source = text(join(spellDir, file));
	const get = (key: string) => source.match(new RegExp(`:${key}\\(([^)]*)\\)`))?.[1];
	const words = get("words")?.match(/"([^"]*)"/)?.[1];
	const name = get("name")?.match(/"([^"]*)"/)?.[1];
	const vocations = [...(get("vocation") ?? "").matchAll(/"([^";]+)/g)].map((match) => match[1]);
	if (!words || !name || !vocations.length || file.includes("monster")) continue;
	spells.push({
		name,
		words,
		group: get("group")?.match(/"([^"]*)"/)?.[1] ?? "support",
		level: Number(get("level") ?? 0),
		mana: Number(get("mana") ?? 0),
		vocations,
		range: get("range") ? Number(get("range")) : undefined,
		aggressive: get("isAggressive") !== "false",
		needTarget: get("needTarget") === "true",
	});
}
spells.sort((a, b) => a.level - b.level);

/** How monsters hit, for the hunting brain and its simulator: one row per attack. */
const attacks: Record<string, { every: number; chance: number; low: number; high: number; reach: number; radius: number; length: number; element: string }[]> = {};
const monsterDir = join(server, "data-otservbr-global/monster");
for (const file of readdirSync(monsterDir, { recursive: true }) as string[]) {
	if (!file.endsWith(".lua")) continue;
	const source = text(join(monsterDir, file));
	const name = source.match(/createMonsterType\("([^"]+)"\)/)?.[1];
	const block = source.match(/monster\.attacks = \{([\s\S]*?)\n\}/)?.[1];
	if (!name || !block) continue;
	attacks[name.toLowerCase()] = block.split("\n").flatMap((line) => {
		const number = (key: string, otherwise = 0) => Number(line.match(new RegExp(`\\b${key} = (-?\\d+)`))?.[1] ?? otherwise);
		const high = Math.abs(number("maxDamage"));
		if (!high) return [];
		const [radius, length] = [number("radius"), number("length")];
		return [{ every: number("interval", 2000), chance: number("chance", 100), low: Math.abs(number("minDamage")), high, reach: Math.max(1, number("range"), length, line.includes("target = false") ? radius : 0), radius, length, element: line.match(/COMBAT_(\w+)DAMAGE/)?.[1]?.toLowerCase() ?? "physical" }];
	});
}
writeFileSync(join(out, "attacks.json"), JSON.stringify(attacks));
writeFileSync(join(out, "knowledge.json"), JSON.stringify({ npcs, foods, spells }));
const all = Object.values(npcs);
console.log(`${all.length} npcs (${all.filter((n) => n.shop.length).length} shops, ${all.filter((n) => n.role === "banker").length} bankers), ${foods.length} foods, ${spells.length} spells`);
