/** Binary layout shared by the baker and the gateway. */

export const Cell = {
	/** Nothing there, or something that cannot be walked through. */
	Blocked: 0,
	Walkable: 1,
	/** A closed door anyone can open by using it. */
	Door: 2,
	/** Walkable, but it hurts or belongs to a house: last resort. */
	Avoid: 3,
} as const;

export const CELL_MASK = 0x03;
export const PROTECTION_ZONE = 0x04;

export type Pos = { x: number; y: number; z: number };

/** Entering `at` (or interacting with it from next to it) puts you on `to`. */
export type LinkKind = "step" | "teleport" | "ladder" | "grate" | "rope" | "shovel" | "npc";
export type Link = {
	kind: LinkKind;
	at: Pos;
	to: Pos;
	itemId?: number;
	/** npc links */
	npc?: string;
	keyword?: string;
	cost?: number;
	/** The quest this passenger must have done first. */
	quest?: string;
};

export type WorldMeta = {
	x0: number;
	y0: number;
	width: number;
	height: number;
	floors: number;
	links: Link[];
	doors: Record<string, number>;
	towns: { id: number; name: string; temple: Pos }[];
	npcs: { name: string; at: Pos }[];
	spawns: { name: string; at: Pos }[];
	houses: number;
};
