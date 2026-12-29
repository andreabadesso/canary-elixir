/**
 * Copies the articles of TibiaWiki (tibia.fandom.com, CC BY-SA) through its public
 * API into one JSON line per article. One request at a time, and it goes on from
 * where it stopped. Usage: bun scripts/fetch-wiki.ts <file.ndjson>
 */
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";

const API = "https://tibia.fandom.com/api.php";
const file = process.argv[2];
if (!file) throw new Error("say where to: bun scripts/fetch-wiki.ts <file.ndjson>");
const bookmark = `${file}.next`;
type Page = { title: string; revisions?: { slots: { main: { content?: string } } }[] };

async function call(params: Record<string, string>): Promise<any> {
	for (let attempt = 1; ; attempt++) {
		const response = await fetch(`${API}?${new URLSearchParams({ action: "query", format: "json", formatversion: "2", maxlag: "5", ...params })}`, { headers: { "User-Agent": "wiki-reader/1.0" } }).catch(() => undefined);
		const reply: any = response?.ok ? await response.json().catch(() => undefined) : undefined;
		if (reply && !reply.error) return reply;
		if (attempt === 6) throw new Error(`the wiki does not answer: ${response?.status} ${reply?.error?.code ?? ""}`);
		await Bun.sleep(Math.max(Number(response?.headers.get("retry-after") ?? 0) * 1000, attempt * 5000));
	}
}

let next: Record<string, string> | undefined = existsSync(bookmark) ? JSON.parse(readFileSync(bookmark, "utf8")) : {};
if (!existsSync(bookmark)) writeFileSync(file, "");
let count = 0;
while (next) {
	const reply = await call({ generator: "allpages", gapnamespace: "0", gaplimit: "50", prop: "revisions", rvprop: "content", rvslots: "main", ...next });
	const pages: Page[] = reply.query?.pages ?? [];
	const lines = pages.flatMap(({ title, revisions }) => (revisions?.[0]?.slots.main.content ? [JSON.stringify({ title, text: revisions[0].slots.main.content })] : []));
	if (lines.length) appendFileSync(file, `${lines.join("\n")}\n`);
	count += lines.length;
	next = reply.continue;
	writeFileSync(bookmark, JSON.stringify(next ?? null));
	if (count % 1000 < 50) console.log(`${count} pages, now at ${pages.at(-1)?.title}`);
	await Bun.sleep(300);
}
console.log(`done: ${count} pages`);
