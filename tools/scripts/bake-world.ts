/**
 * Turns the server's map and data files into what the gateway needs to reason
 * about the whole world: a walkability grid, a minimap colour grid, the links
 * between floors (stairs, ladders, ropes, holes, teleports, boats) and the
 * position of every town, NPC and monster spawn. The browser client gets the
 * same map as minimap.otmm, so that it can find a way through places the player
 * has never seen.
 *
 *   bun scripts/bake-world.ts [serverDir] [outDir]
 */
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { deflateSync } from "node:zlib";
import { gzipSync } from "bun";
import { Cell, PROTECTION_ZONE, type Link, type Pos, type WorldMeta } from "../src/world-format.ts";

const server = resolve(process.argv[2] ?? join(import.meta.dir, "../../server"));
const out = resolve(process.argv[3] ?? join(import.meta.dir, "../data"));
const pack = join(server, "data-otservbr-global");
mkdirSync(out, { recursive: true });
const text = (path: string) => readFileSync(path, "utf8");
const started = performance.now();
const log = (message: string) => console.log(`[${((performance.now() - started) / 1000).toFixed(1)}s] ${message}`);

// --- item properties -------------------------------------------------------

const FLOOR: Record<string, number> = { down: 1, north: 2, south: 4, east: 8, west: 16, southalt: 32, eastalt: 64 };
const MAX_ITEM = 65536;
const unpass = new Uint8Array(MAX_ITEM);
const avoid = new Uint8Array(MAX_ITEM);
const color = new Uint8Array(MAX_ITEM);
const speed = new Uint16Array(MAX_ITEM); // of the ground
const floorChange = new Uint8Array(MAX_ITEM);
const ladders = new Set<number>();
const itemNames = new Map<number, string>();

/** Minimal protobuf walk: yields [field, wireType, value]. */
function* fields(buffer: Uint8Array): Generator<[number, number, number | Uint8Array]> {
	let at = 0;
	const varint = () => {
		let result = 0;
		let scale = 1;
		for (;;) {
			const byte = buffer[at++];
			result += (byte & 0x7f) * scale;
			if (byte < 0x80) return result;
			scale *= 128;
		}
	};
	while (at < buffer.length) {
		const tag = varint();
		const field = Math.floor(tag / 8);
		const wire = tag & 7;
		if (wire === 0) yield [field, wire, varint()];
		else if (wire === 2) {
			const length = varint();
			yield [field, wire, buffer.subarray(at, at + length)];
			at += length;
		} else if (wire === 5) at += 4;
		else if (wire === 1) at += 8;
		else throw new Error(`unexpected wire type ${wire}`);
	}
}

for (const [group, , object] of fields(readFileSync(join(server, "data/items/appearances.dat")))) {
	if (group !== 1) continue; // objects only
	let id = 0;
	let flags: Uint8Array | undefined;
	for (const [field, , value] of fields(object as Uint8Array)) {
		if (field === 1) id = value as number;
		else if (field === 3) flags = value as Uint8Array;
	}
	if (!flags || id >= MAX_ITEM) continue;
	for (const [field, , value] of fields(flags)) {
		if (field === 13 && value) unpass[id] = 1;
		else if (field === 16 && value) avoid[id] = 1;
		else if (field === 1) {
			for (const [f, , v] of fields(value as Uint8Array)) if (f === 1) speed[id] = v as number;
		} else if (field === 30) {
			for (const [f, , v] of fields(value as Uint8Array)) if (f === 1) color[id] = v as number;
		}
	}
}

for (const match of text(join(server, "data/items/items.xml")).matchAll(/<item\s([^>]*?)(\/>|>([\s\S]*?)<\/item>)/g)) {
	const attribute = (name: string) => match[1].match(new RegExp(`\\b${name}="([^"]*)"`))?.[1];
	const from = Number(attribute("id") ?? attribute("fromid"));
	const to = Number(attribute("id") ?? attribute("toid"));
	const name = attribute("name");
	let change = 0;
	for (const c of (match[3] ?? "").matchAll(/key="floorchange"\s+value="([^"]*)"/gi)) change |= FLOOR[c[1].toLowerCase()] ?? 0;
	const isLadder = /key="type"\s+value="ladder"/i.test(match[3] ?? "");
	for (let id = from; id <= to; id++) {
		if (name) itemNames.set(id, name);
		floorChange[id] = change;
		if (isLadder) ladders.add(id);
	}
}

// --- doors and tools, from the server's own Lua tables ----------------------

const doorSource = text(join(server, "data/libs/tables/doors.lua"));
const table = (name: string) => doorSource.match(new RegExp(`${name}\\s*=\\s*\\{([\\s\\S]*?)\\n\\}`))?.[1] ?? "";
const doors = new Map<number, number>(); // closed -> open
const shut = new Set<number>(); // locked, level and quest doors
const opened = new Set<number>();
for (const name of ["KeyDoorTable", "CustomDoorTable"]) {
	for (const row of table(name).matchAll(/\{([^}]*)\}/g)) {
		const id = (key: string) => Number(row[1].match(new RegExp(`${key}\\s*=\\s*(\\d+)`))?.[1] ?? 0);
		if (id("closedDoor")) doors.set(id("closedDoor"), id("openDoor"));
		if (id("lockedDoor")) shut.add(id("lockedDoor"));
		opened.add(id("openDoor"));
	}
}
for (const name of ["QuestDoorTable", "LevelDoorTable"]) {
	for (const row of table(name).matchAll(/closedDoor\s*=\s*(\d+)/g)) {
		shut.add(Number(row[1]));
		doors.delete(Number(row[1]));
	}
}
const globals = text(join(server, "data/global.lua"));
const idList = (source: string, name: string) => new Set((source.match(new RegExp(`${name}\\s*=\\s*\\{([^}]*)\\}`))?.[1] ?? "").match(/\d+/g)?.map(Number) ?? []);
const ropeSpots = new Set([...idList(globals, "ropeSpots"), ...idList(globals, "specialRopeSpots")]);
const shovelHoles = idList(text(join(pack, "scripts/lib/register_actions.lua")), "local holes");
const GRATE = 435;
log(`items ready: ${ladders.size} ladders, ${doors.size} doors, ${ropeSpots.size} rope spots, ${shovelHoles.size} diggable holes`);

// --- map ------------------------------------------------------------------

const NODE = { START: 0xfe, END: 0xff, ESCAPE: 0xfd, TILE_AREA: 4, TILE: 5, ITEM: 6, TOWN: 13, HOUSE_TILE: 14 };
const ATTRIBUTE_SIZE: Record<number, number> = { 4: 2, 5: 2, 8: 5, 10: 2, 12: 1, 14: 1, 15: 1, 16: 4, 17: 1, 18: 4, 20: 4, 21: 4, 22: 2 };
const FLOORS = 16;

type RawTile = { x: number; y: number; z: number; house: boolean; flags: number; items: number[]; teleport?: Pos; tags?: string[] };

function readMap(path: string, onTile: (tile: RawTile) => void, onTown: (id: number, name: string, temple: Pos) => void) {
	const bytes = readFileSync(path);
	let at = 4;
	const props = new Uint8Array(1 << 20);
	const view = new DataView(props.buffer);
	const readProps = () => {
		let length = 0;
		while (bytes[at] !== NODE.START && bytes[at] !== NODE.END) {
			if (bytes[at] === NODE.ESCAPE) at++;
			props[length++] = bytes[at++];
		}
		return length;
	};
	const readItem = (length: number, tile: RawTile, offset = 0) => {
		tile.items.push(view.getUint16(offset, true));
		offset += 2;
		while (offset < length) {
			const attribute = props[offset++];
			if (attribute === 4 || attribute === 5) (tile.tags ??= []).push(`${attribute === 4 ? "aid" : "uid"}:${view.getUint16(offset, true)}`);
			if (attribute === 6 || attribute === 7 || attribute === 19) offset += 2 + view.getUint16(offset, true);
			else if (attribute === 8) {
				tile.teleport = { x: view.getUint16(offset, true), y: view.getUint16(offset + 2, true), z: props[offset + 4] };
				offset += 5;
			} else if (ATTRIBUTE_SIZE[attribute]) offset += ATTRIBUTE_SIZE[attribute];
			else break; // unknown attribute: the id is what matters
		}
	};
	let area: Pos = { x: 0, y: 0, z: 0 };
	let tile: RawTile | undefined;
	const node = (depth: number) => {
		const type = bytes[++at]; // skip START
		at++;
		const length = readProps();
		let own: RawTile | undefined;
		if (type === NODE.TILE_AREA) area = { x: view.getUint16(0, true), y: view.getUint16(2, true), z: props[4] };
		else if (type === NODE.TILE || type === NODE.HOUSE_TILE) {
			own = tile = { x: area.x + props[0], y: area.y + props[1], z: area.z, house: type === NODE.HOUSE_TILE, flags: 0, items: [] };
			let offset = own.house ? 6 : 2;
			while (offset < length) {
				const attribute = props[offset++];
				if (attribute === 3) {
					own.flags = view.getUint32(offset, true);
					offset += 4;
				} else if (attribute === 9) {
					own.items.push(view.getUint16(offset, true));
					offset += 2;
				} else break;
			}
		} else if (type === NODE.ITEM && tile && itemDepth === 0) readItem(length, tile);
		else if (type === NODE.TOWN) {
			const size = view.getUint16(4, true);
			const name = new TextDecoder("latin1").decode(props.subarray(6, 6 + size));
			onTown(view.getUint32(0, true), name, { x: view.getUint16(6 + size, true), y: view.getUint16(8 + size, true), z: props[10 + size] });
		}
		if (type === NODE.ITEM) itemDepth++;
		while (bytes[at] === NODE.START) node(depth + 1);
		if (type === NODE.ITEM) itemDepth--;
		at++; // END
		if (own) {
			onTile(own);
			tile = undefined;
		}
	};
	let itemDepth = 0;
	node(0);
}

const mapFile = join(pack, "world/otservbr.otbm");
// The main continent; quest instances far away are kept too, so size to fit.
let x0 = 65535, y0 = 65535, x1 = 0, y1 = 0;
const tiles: RawTile[] = [];
const towns: WorldMeta["towns"] = [];
readMap(mapFile, (tile) => {
	if (tile.x < 31500 || tile.y < 30500) return; // unreachable test areas near the origin
	x0 = Math.min(x0, tile.x); x1 = Math.max(x1, tile.x);
	y0 = Math.min(y0, tile.y); y1 = Math.max(y1, tile.y);
	tiles.push(tile);
}, (id, name, temple) => towns.push({ id, name, temple }));
const width = x1 - x0 + 1;
const height = y1 - y0 + 1;
log(`${tiles.length} tiles, ${width}x${height} from (${x0},${y0}), ${towns.length} towns`);

const cells = new Uint8Array(width * height * FLOORS);
const colors = new Uint8Array(width * height * FLOORS);
const changes = new Uint8Array(width * height * FLOORS);
const speeds = new Uint8Array(width * height * FLOORS); // in tens, as the client keeps them
const index = (x: number, y: number, z: number) => (x < x0 || y < y0 || x > x1 || y > y1 || z < 0 || z >= FLOORS ? -1 : (z * height + (y - y0)) * width + (x - x0));
/** Tiles that a script turns into a teleport for everybody, such as the slime slides of Oramond. */
const slides = new Map<string, Pos>();
for (const file of new Bun.Glob("**/*.lua").scanSync({ cwd: join(pack, "scripts/movements") })) {
	const source = text(join(pack, "scripts/movements", file));
	if (!/type\("stepin"\)/.test(source) || !source.includes("teleportTo(") || /Storage|getLevel|require/.test(source)) continue; // not for everybody
	const tag = /\[item\.actionid\]/.test(source) ? "aid" : /\[item\.uid\]/.test(source) ? "uid" : undefined;
	if (tag) for (const [, id, x, y, z] of source.matchAll(/^\s*\[(\d+)\] = (?:\{[^\n]*?)?Position\((\d+), (\d+), (\d+)\)/gm)) slides.set(`${tag}:${id}`, { x: +x, y: +y, z: +z });
}
const links: Link[] = [];
const doorTiles: Record<string, number> = {};
const pending: { kind: "ladder" | "grate" | "rope" | "shovel"; at: Pos; itemId: number }[] = [];
let houses = 0;

for (const tile of tiles) {
	const here = index(tile.x, tile.y, tile.z);
	const at = { x: tile.x, y: tile.y, z: tile.z };
	let cell: number = tile.items.length ? Cell.Walkable : Cell.Blocked;
	let change = 0;
	let hurts = false;
	for (const id of tile.items) {
		if (color[id]) colors[here] = color[id];
		if (speed[id]) speeds[here] = Math.min(255, Math.ceil(speed[id] / 10));
		change |= floorChange[id];
		if (avoid[id]) hurts = true;
		if (doors.has(id)) {
			if (cell !== Cell.Blocked) cell = Cell.Door;
			doorTiles[`${tile.x},${tile.y},${tile.z}`] = id;
		} else if (shut.has(id) || (unpass[id] && !opened.has(id))) cell = Cell.Blocked;
		if (ladders.has(id)) pending.push({ kind: "ladder", at, itemId: id });
		else if (id === GRATE) pending.push({ kind: "grate", at, itemId: id });
		else if (ropeSpots.has(id)) pending.push({ kind: "rope", at, itemId: id });
		else if (shovelHoles.has(id)) pending.push({ kind: "shovel", at, itemId: id });
	}
	if (tile.house) {
		houses++;
		cell = Cell.Blocked; // private property
	} else if (hurts && cell === Cell.Walkable) cell = Cell.Avoid;
	if (tile.flags & 1) cell |= PROTECTION_ZONE;
	cells[here] = cell;
	changes[here] = change;
	const slide = tile.tags?.map((tag) => slides.get(tag)).find(Boolean);
	if (slide && !tile.teleport) tile.teleport = slide;
	if (tile.teleport && (cell & 3) !== Cell.Blocked && index(tile.teleport.x, tile.teleport.y, tile.teleport.z) >= 0) links.push({ kind: "teleport", at, to: tile.teleport });
}
const walkable = (x: number, y: number, z: number) => {
	const i = index(x, y, z);
	return i >= 0 && (cells[i] & 3) !== Cell.Blocked;
};
const change = (x: number, y: number, z: number) => {
	const i = index(x, y, z);
	return i < 0 ? 0 : changes[i];
};

// Same arithmetic as Tile::queryDestination.
for (const { x, y, z } of tiles) {
	const flags = change(x, y, z);
	if (!flags) continue;
	let dx = x, dy = y, dz = z;
	if (flags & FLOOR.down) {
		dz = z + 1;
		if (change(x, y - 1, dz) & FLOOR.southalt) dy -= 2;
		else if (change(x - 1, y, dz) & FLOOR.eastalt) dx -= 2;
		else {
			const below = change(x, y, dz);
			if (below & FLOOR.north) dy++;
			if (below & FLOOR.south) dy--;
			if (below & FLOOR.southalt) dy -= 2;
			if (below & FLOOR.east) dx--;
			if (below & FLOOR.eastalt) dx -= 2;
			if (below & FLOOR.west) dx++;
		}
	} else {
		dz = z - 1;
		if (flags & FLOOR.north) dy--;
		if (flags & FLOOR.south) dy++;
		if (flags & FLOOR.east) dx++;
		if (flags & FLOOR.west) dx--;
		if (flags & FLOOR.southalt) dy += 2;
		if (flags & FLOOR.eastalt) dx += 2;
	}
	const i = index(x, y, z);
	if (index(dx, dy, dz) >= 0 && colorsOrCells(dx, dy, dz)) {
		if ((cells[i] & 3) === Cell.Blocked) cells[i] |= Cell.Walkable;
		links.push({ kind: "step", at: { x, y, z }, to: { x: dx, y: dy, z: dz } });
	}
}
function colorsOrCells(x: number, y: number, z: number) {
	const i = index(x, y, z);
	return cells[i] !== 0 || colors[i] !== 0;
}

// Same search order as Position:moveUpstairs.
const AROUND = [[0, 1], [0, -1], [1, 0], [-1, 0], [-1, 0], [-1, 1], [1, 1], [-1, -1], [1, -1]];
for (const { kind, at, itemId } of pending) {
	if (kind === "ladder" || kind === "rope") {
		const spot = AROUND.find(([dx, dy]) => walkable(at.x + dx, at.y + dy, at.z - 1));
		if (spot) links.push({ kind, at, to: { x: at.x + spot[0], y: at.y + spot[1], z: at.z - 1 }, itemId });
	} else if (walkable(at.x, at.y, at.z + 1)) links.push({ kind, at, to: { x: at.x, y: at.y, z: at.z + 1 }, itemId });
}

// --- creatures --------------------------------------------------------------

function spawns(file: string) {
	const found: { name: string; at: Pos }[] = [];
	for (const group of text(file).matchAll(/centerx="(\d+)" centery="(\d+)" centerz="(\d+)"[^>]*>([\s\S]*?)<\/(?:monster|npc)>/g)) {
		for (const one of group[4].matchAll(/name="([^"]*)" x="(-?\d+)" y="(-?\d+)"/g)) {
			const at = { x: Number(group[1]) + Number(one[2]), y: Number(group[2]) + Number(one[3]), z: Number(group[3]) };
			if (index(at.x, at.y, at.z) >= 0) found.push({ name: one[1].replace(/&apos;/g, "'").replace(/&amp;/g, "&"), at });
		}
	}
	return found;
}
const monsters = spawns(join(pack, "world/otservbr-monster.xml"));
const npcs = spawns(join(pack, "world/otservbr-npc.xml"));

// --- boats, carpets and other paid travel -------------------------------------

const standing = new Map<string, Pos[]>();
for (const npc of npcs) standing.set(npc.name.toLowerCase(), [...(standing.get(npc.name.toLowerCase()) ?? []), npc.at]);
let captains = 0;
for (const file of readdirSync(join(pack, "npc"))) {
	if (!file.endsWith(".lua")) continue;
	const source = text(join(pack, "npc", file));
	const name = source.match(/internalNpcName = "([^"]*)"/)?.[1];
	const places = name && standing.get(name.toLowerCase());
	if (!name || !places) continue;
	// addTravelKeyword("carlin", ["shown text",] 110, Position(x, y, z) [, action [, condition]])
	const rows = [...source.matchAll(/^addTravelKeyword\("([^"]+)",\s*(?:"[^"]*",\s*)?(\d+),\s*Position\((\d+),\s*(\d+),\s*(\d+)\)/gm)];
	// The steamships: addTravelKeyword("farmine", { texts }, 210, "discount" or { list }, Position(...) or a function that starts from one [, ...
	rows.push(...source.matchAll(/^addTravelKeyword\("([^"]+)",\s*\{[^}]*\},\s*(\d+),\s*(?:"[^"]*"|\{[^}]*\}),\s*(?:function\(player\)\s*local destination = )?Position\((\d+),\s*(\d+),\s*(\d+)\)/gm));
	for (const row of rows) {
		const [, keyword, cost, x, y, z] = row;
		// ... Position(...)[, nil], function(player) return <a quest is not done yet> end): refused until then.
		const refusal = source.slice(row.index! + row[0].length).match(/^,\s*(?:nil,\s*)?function\(player\)\s*return player:getStorageValue\((?:Storage\.Quest\.\w+\.)?(\w+)[^\n]*?(?:~=|<)/)?.[1];
		const quest = refusal && `${refusal.replace(/Quest$/, "").replace(/(?<=[a-z])(?=[A-Z])/g, " ")} Quest`;
		for (const at of places) links.push({ kind: "npc", at, to: { x: +x, y: +y, z: +z }, npc: name, keyword, cost: Number(cost), quest });
	}
	if (rows.length) captains++;
}
log(`${links.length} links, ${monsters.length} monster spawns, ${npcs.length} npcs, ${captains} travel npcs, ${houses} house tiles`);

const meta: WorldMeta = { x0, y0, width, height, floors: FLOORS, links, doors: doorTiles, towns, npcs, spawns: monsters, houses };
writeFileSync(join(out, "world.json"), JSON.stringify(meta));
writeFileSync(join(out, "cells.bin.gz"), gzipSync(cells));
writeFileSync(join(out, "colors.bin.gz"), gzipSync(colors));
writeFileSync(join(out, "items.json"), JSON.stringify(Object.fromEntries(itemNames)));
log(`written to ${out}`);

// --- the browser client's minimap ---------------------------------------------

const BLOCK = 64;
const Seen = { Yes: 1, NotPathable: 2, NotWalkable: 4, Empty: 8 } as const;
/** Tiles that take you somewhere else: fine as a goal, never on the way. */
const leaving = new Set(links.filter((link) => link.kind === "step" || link.kind === "teleport").map(({ at }) => index(at.x, at.y, at.z)));

function* minimap(): Generator<Uint8Array> {
	const description = Buffer.from("OTMM 1.0");
	const header = Buffer.alloc(14 + description.length);
	header.write("OTMM", 0, "latin1");
	header.writeUInt16LE(header.length, 4); // where the blocks start
	header.writeUInt16LE(1, 6);
	header.writeUInt16LE(description.length, 12);
	description.copy(header, 14);
	yield header;
	for (let z = 0; z < FLOORS; z++) {
		for (let top = y0 - (y0 % BLOCK); top <= y1; top += BLOCK) {
			for (let left = x0 - (x0 % BLOCK); left <= x1; left += BLOCK) {
				const tiles = new Uint8Array(BLOCK * BLOCK * 3);
				let used = false;
				for (let at = 0; at < BLOCK * BLOCK; at++) {
					const i = index(left + (at % BLOCK), top + Math.floor(at / BLOCK), z);
					const cell = i < 0 ? Cell.Blocked : cells[i] & 3;
					const drawn = i >= 0 && (cells[i] !== 0 || colors[i] !== 0);
					used ||= drawn;
					let flags = 0;
					if (!drawn) flags = Seen.Empty;
					else {
						flags = Seen.Yes;
						if (cell === Cell.Blocked) flags |= Seen.NotWalkable;
						if (cell === Cell.Avoid || leaving.has(i)) flags |= Seen.NotPathable;
					}
					tiles[at * 3] = flags;
					tiles[at * 3 + 1] = (drawn && colors[i]) || 255;
					// A closed door has to be opened first, so any other way is better.
					tiles[at * 3 + 2] = cell === Cell.Door ? 100 : (drawn && speeds[i]) || 10;
				}
				if (!used) continue;
				const packed = deflateSync(tiles, { level: 9 });
				const place = Buffer.alloc(7);
				place.writeUInt16LE(left, 0);
				place.writeUInt16LE(top, 2);
				place.writeUInt8(z, 4);
				place.writeUInt16LE(packed.length, 5);
				yield place;
				yield packed;
			}
		}
	}
	yield Buffer.from([0xff, 0xff, 0xff, 0xff, 0xff]); // an invalid position ends the file
}
const map = Buffer.concat([...minimap()]);
writeFileSync(join(out, "minimap.otmm"), map);
log(`minimap.otmm: ${(map.length / 1e6).toFixed(1)} MB`);
