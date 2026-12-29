/** Turns wiki markup into short plain text that a model can read cheaply. */

/** Facts of an info box that nobody asks about. */
const DULL = new Set("list getvalue article actualname plural implemented posx posy posz posx2 posy2 posz2 posx3 posy3 posz3 gender image map links transcripts sounds itemid effectid lookid missileid outfitid flavortext scene legend primarytype secondarytype objectclass illusionable pushable pushobjects walksaround walksthrough paraimmune senseinvis abilities_raw spawntype sprite sprites mapcolor lightcolor lightradius volume blocking blockspath unwrapable rotatable animation wrap subarea1 subarea2 id race race_id raceid bestiaryclass bestiarylevel occurrence notrequired size history storevalue damagedebuff usedpower".split(" "));
/** Who buys and who sells is easy to mix up. */
const CLEARER: Record<string, string> = { sellto: "NPCs who take it from players (sell it to)", buyfrom: "NPCs who sell it to players (buy it from)", npcvalue: "gold a player gets from an NPC for it", npcprice: "gold an NPC asks for it", value: "market value between players" };
const DROPPED = /^(clear|toc|notoc|jsspoiler|reflist|stub|cleanup|image|video|scene|main|navbox.*|.*navigation|dplwarning|disambig.*|spoiler ?warning)$/i;

/** Splits on `|` outside of nested templates and links. */
function parts(body: string): string[] {
	const out: string[] = [];
	let depth = 0;
	let from = 0;
	for (let i = 0; i < body.length; i++) {
		const two = body.slice(i, i + 2);
		if (two === "{{" || two === "[[") [depth, i] = [depth + 1, i + 1];
		else if (two === "}}" || two === "]]") [depth, i] = [depth - 1, i + 1];
		else if (body[i] === "|" && depth === 0) {
			out.push(body.slice(from, i));
			from = i + 1;
		}
	}
	return [...out, body.slice(from)];
}
const NAMED = /^\s*([\w -]{1,40}?)\s*=([\s\S]*)$/;

function template(body: string): string {
	const [head, ...args] = parts(body);
	const name = head.trim();
	if (name.startsWith(":") || name.startsWith("#") || DROPPED.test(name)) return "";
	if (/^infobox/i.test(name)) {
		const facts = args.flatMap((arg) => {
			const [, key, raw] = arg.match(NAMED) ?? [];
			const value = raw === undefined ? "" : plain(raw).replace(/\s+/g, " ").trim();
			return !key || DULL.has(key.trim().toLowerCase()) || /^(|\?|-+|no|none|unknown)$/i.test(value) ? [] : [`${CLEARER[key.trim().toLowerCase()] ?? key.trim()}: ${value}`];
		});
		return `${facts.join("\n")}\n`;
	}
	const text = args.map((arg) => arg.match(/^\s*text\s*=([\s\S]*)$/)?.[1]).find((value) => value !== undefined);
	if (text !== undefined) return plain(text);
	const listed = args.filter((arg) => !NAMED.test(arg) || /\{\{|\[\[/.test(arg.split("=")[0]));
	const nested = listed.some((arg) => arg.includes("{{")) || listed.length > 4;
	return listed.map((arg) => plain(arg).trim()).filter(Boolean).join(nested ? ", " : " ");
}

/** The end of what opens at `from`, or -1. */
function closing(text: string, from: number, open: string, close: string) {
	let depth = 0;
	for (let i = from; i < text.length - 1; i++) {
		const two = text.slice(i, i + 2);
		if (two === open) [depth, i] = [depth + 1, i + 1];
		else if (two === close) {
			depth--;
			i++;
			if (!depth) return i + 1;
		}
	}
	return -1;
}

export function plain(source: string): string {
	let out = "";
	for (let i = 0; i < source.length; ) {
		const two = source.slice(i, i + 2);
		const end = two === "{{" ? closing(source, i, "{{", "}}") : two === "[[" ? closing(source, i, "[[", "]]") : 0;
		if (end > 0) {
			const inner = source.slice(i + 2, end - 2);
			if (two === "{{") out += template(inner);
			else if (!/^\s*(file|image|category|[a-z]{2}):/i.test(inner)) out += plain(parts(inner).at(-1)!.replace(/^:/, ""));
			i = end;
		} else out += source[i++];
	}
	return out;
}

export function clean(source: string): string {
	const text = source
		.replace(/<!--[\s\S]*?-->/g, "")
		.replace(/<(gallery|ref|math|script|style)\b[^>]*>[\s\S]*?<\/\1>/gi, "")
		.replace(/<br\s*\/?>/gi, "\n")
		.replace(/\{\{\{(?:[^{}|]*)\|?([^{}]*)\}\}\}/g, "$1")
		.replace(/<\/?(noinclude|includeonly|onlyinclude|nowiki)[^>]*>/gi, "");
	return plain(text)
		.replace(/<[^>]+>/g, "")
		.replace(/\[https?:\/\/\S+ ([^\]]+)\]/g, "$1").replace(/https?:\/\/\S+/g, "")
		.replace(/^\s*(\{\||\|\}|\|-).*$/gm, "")
		.replace(/^\s*[|!]\s*(?:[\w-]+="[^"]*"\s*)*\|?\s*/gm, "").replace(/\s*(\|\||!!)\s*/g, " | ")
		.replace(/'{2,}/g, "").replace(/__[A-Z]+__/g, "")
		.replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&[a-z]+;/g, " ")
		.replace(/[ \t]+/g, " ").replace(/ *\n */g, "\n").replace(/\n{2,}/g, "\n").trim();
}

/** Books, transcripts, other servers and people are not what a player asks about. */
export const worthKeeping = (title: string, text: string) => !/\{\{Infobox[ _](Transcript|World|Fansite|Cipsoft|Missile|Effect|Street|TibiaDrome|Update)/i.test(text) && !/^(Updates\/|.*\/(Transcripts?|DPL|Sandbox|Navigation|Archive|Old|Historical))/i.test(title);

const PIECE = 900;
/** An article cut where its sections and lines end. */
export function pieces(text: string): { section: string; body: string }[] {
	const out: { section: string; body: string }[] = [];
	let section = "";
	let body = "";
	const close = () => {
		if (body.trim().length > 25) out.push({ section, body: body.trim() });
		body = "";
	};
	for (const line of text.split("\n")) {
		const heading = line.match(/^(={2,5})\s*(.+?)\s*\1\s*$/)?.[2];
		if (heading) {
			close();
			section = heading;
			continue;
		}
		for (let rest = line; rest; ) {
			const room = PIECE - body.length;
			if (rest.length <= room) {
				body += `${rest}\n`;
				break;
			}
			if (body.length > PIECE / 2) {
				close();
				continue;
			}
			const cut = Math.max(rest.lastIndexOf(". ", room), rest.lastIndexOf(", ", room));
			const at = cut > 100 ? cut + 1 : room;
			body += rest.slice(0, at);
			rest = rest.slice(at).trim();
			close();
		}
	}
	close();
	return out;
}
