import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

/**
 * LiteLLM-backed web search for the built-in `web_search` tool.
 *
 * Registered through `registerProvider("web", { webSearch })`: OMP keeps its
 * own tool schema, post-filtering and formatting, and this hook replaces the
 * outbound search request for every `web/<engine>` candidate.
 *
 * Provider/mode selection comes from an optional query marker because the
 * built-in tool schema has no arguments for it:
 *
 *   @ws{providers=exa,tavily mode=aggregate} real query
 *   @ws{providers=brave} real query
 *   real query                       -> serial fallback, default order
 *
 * Keys stay in LiteLLM: only LITELLM_API_KEY / LITELLM_BASE_URL are read.
 */

type ProviderName = "exa" | "tavily" | "brave" | "deepseek";
const PROVIDERS: ProviderName[] = ["exa", "tavily", "brave", "deepseek"];
const DEFAULT_LIMIT = 8;
const PER_REQUEST_TIMEOUT_MS = 12_000;
const SNIPPET_CHARS = 240;
const RRF_K = 12;
const CONSENSUS_BONUS = 0.06;

interface ParsedMarker {
	query: string;
	providers: ProviderName[] | null;
	mode: "aggregate" | "fallback" | null;
	limit: number | null;
}

interface SearchParamsLike {
	query: string;
	limit?: number;
	numSearchResults?: number;
	parsedQuery?: { sites?: string[] };
	signal?: AbortSignal;
}

interface Source {
	title: string;
	url: string;
	snippet?: string;
	publishedDate?: string;
}

interface ProviderResult {
	provider: ProviderName;
	sources: Source[];
}

/** Narrow the runtime hook argument; the public ProviderConfig type omits `webSearch`. */
function readParams(raw: unknown): SearchParamsLike {
	// The provider hook contract supplies SearchParams; its public type is not
	// exported in this version, so assert the named shape at this boundary.
	const params = raw as SearchParamsLike;
	const query = typeof params.query === "string" ? params.query : "";
	const sites = Array.isArray(params.parsedQuery?.sites)
		? params.parsedQuery.sites.filter((site): site is string => typeof site === "string")
		: undefined;
	return {
		query,
		limit: typeof params.limit === "number" ? params.limit : undefined,
		numSearchResults: typeof params.numSearchResults === "number" ? params.numSearchResults : undefined,
		parsedQuery: sites ? { sites } : undefined,
		signal: params.signal instanceof AbortSignal ? params.signal : undefined,
	};
}

function parseMarker(input: string): ParsedMarker {
	const text = input.trim();
	const match = /^@ws\s*\{([^}]*)\}\s*(?:::|：)?\s*/i.exec(text);
	if (!match) return { query: text, providers: null, mode: null, limit: null };

	const opts: Record<string, string> = {};
	const body = match[1] ?? "";
	for (const part of body.split(/[;\s]+/)) {
		if (!part) continue;
		const eq = part.indexOf("=");
		if (eq < 0) continue;
		const key = part.slice(0, eq).trim().toLowerCase();
		const value = part.slice(eq + 1).trim();
		if (key) opts[key] = value;
	}

	let providers: ProviderName[] | null = null;
	const rawProviders = opts.providers ?? "";
	if (rawProviders && rawProviders.toLowerCase() !== "all") {
		const seen = new Set<ProviderName>();
		providers = [];
		for (const item of rawProviders.split(/[+,]/)) {
			const name = item.trim().toLowerCase();
			if (!name) continue;
			if (!(PROVIDERS as string[]).includes(name)) {
				throw new Error(`web search: unknown provider "${name}" (valid: ${PROVIDERS.join(", ")})`);
			}
			if (!seen.has(name as ProviderName)) {
				seen.add(name as ProviderName);
				providers.push(name as ProviderName);
			}
		}
		if (providers.length === 0) providers = null;
	}

	let mode: "aggregate" | "fallback" | null = null;
	if (opts.mode === "aggregate" || opts.mode === "fallback") mode = opts.mode;
	else if (opts.mode) throw new Error(`web search: unknown mode "${opts.mode}" (aggregate|fallback)`);

	let limit: number | null = null;
	if (opts.limit) {
		const value = Number(opts.limit);
		if (Number.isFinite(value) && value > 0) limit = Math.min(20, Math.floor(value));
	}

	return { query: text.slice(match[0].length).trim(), providers, mode, limit };
}

function baseUrl(): string {
	const raw = process.env.LITELLM_SEARCH_BASE_URL ?? process.env.LITELLM_BASE_URL;
	if (!raw) throw new Error("web search: LITELLM_BASE_URL is not set");
	return raw.replace(/\/+$/, "").replace(/\/v1$/, "");
}

function apiKey(): string {
	const key = process.env.LITELLM_API_KEY;
	if (!key) throw new Error("web search: LITELLM_API_KEY is not set");
	return key;
}

function cleanSnippet(value: unknown): string | undefined {
	if (typeof value !== "string") return undefined;
	const text = value
		.replace(/<[^>]{1,200}>/g, " ")
		.replace(/&nbsp;/gi, " ")
		.replace(/&amp;/gi, "&")
		.replace(/\s+/g, " ")
		.trim();
	if (!text) return undefined;
	return text.length > SNIPPET_CHARS ? `${text.slice(0, SNIPPET_CHARS - 1).trimEnd()}…` : text;
}

function normalizeDate(value: unknown): string | undefined {
	if (typeof value !== "string" || !value.trim()) return undefined;
	const parsed = Date.parse(value);
	return Number.isNaN(parsed) ? undefined : new Date(parsed).toISOString();
}

function canonicalKey(url: string): string | null {
	let parsed: URL;
	try {
		parsed = new URL(url);
	} catch {
		return null;
	}
	if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
	const host = parsed.hostname.toLowerCase().replace(/^www\./, "");
	const port = parsed.port && parsed.port !== "80" && parsed.port !== "443" ? `:${parsed.port}` : "";
	let path = parsed.pathname.replace(/\/{2,}/g, "/");
	if (path.length > 1) path = path.replace(/\/+$/, "");
	const drop = /^(utm_|fbclid$|gclid$|msclkid$|ref$|ref_src$|spm$|from$|si$|ved$|ei$|mc_cid$|mc_eid$)/i;
	const pairs = [...parsed.searchParams.entries()]
		.filter(([key]) => !drop.test(key))
		.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
	const query = pairs.length ? `?${pairs.map(([key, value]) => `${key}=${value}`).join("&")}` : "";
	return `${host}${port}${path}${query}`;
}

async function searchOne(
	provider: ProviderName,
	query: string,
	limit: number,
	domains: string[],
	signal: AbortSignal | undefined,
): Promise<ProviderResult> {
	let text = query;
	if (provider === "deepseek" && [...text].length > 128) text = [...text].slice(0, 128).join("");

	const body: Record<string, unknown> = { query: text, max_results: Math.max(1, Math.min(20, limit)) };
	if (domains.length) body.search_domain_filter = domains.slice(0, 20);

	const perRequest = AbortSignal.timeout(PER_REQUEST_TIMEOUT_MS);
	const composed = signal ? AbortSignal.any([signal, perRequest]) : perRequest;

	const response = await fetch(`${baseUrl()}/v1/search/${provider}`, {
		method: "POST",
		headers: { Authorization: `Bearer ${apiKey()}`, "Content-Type": "application/json" },
		body: JSON.stringify(body),
		signal: composed,
	});
	if (!response.ok) {
		const detail = (await response.text().catch(() => "")).replace(/\s+/g, " ").slice(0, 180);
		throw new Error(`${provider}: HTTP ${response.status}${detail ? ` ${detail}` : ""}`);
	}
	const payload: unknown = await response.json();
	const results = typeof payload === "object" && payload !== null && "results" in payload ? payload.results : undefined;
	if (!Array.isArray(results)) throw new Error(`${provider}: malformed response`);

	const sources: Source[] = [];
	for (const item of results) {
		if (typeof item !== "object" || item === null || !("url" in item)) continue;
		const url = typeof item.url === "string" ? item.url : "";
		if (!canonicalKey(url)) continue;
		const rawTitle = "title" in item && typeof item.title === "string" ? item.title : "";
		const title = rawTitle.trim() ? rawTitle.trim() : url;
		sources.push({
			title,
			url,
			snippet: cleanSnippet("snippet" in item ? item.snippet : undefined),
			publishedDate:
				normalizeDate("date" in item ? item.date : undefined) ??
				normalizeDate("last_updated" in item ? item.last_updated : undefined),
		});
	}
	return { provider, sources };
}

function aggregate(results: ProviderResult[], limit: number): Source[] {
	interface Merged extends Source {
		ranks: Map<ProviderName, number>;
	}
	const merged = new Map<string, Merged>();

	for (const { provider, sources } of results) {
		sources.forEach((source, index) => {
			const key = canonicalKey(source.url);
			if (!key) return;
			const rank = index + 1;
			const current = merged.get(key);
			if (!current) {
				merged.set(key, { ...source, ranks: new Map([[provider, rank]]) });
				return;
			}
			if (!current.ranks.has(provider) || rank < (current.ranks.get(provider) ?? Infinity)) {
				current.ranks.set(provider, rank);
			}
			if ((source.snippet?.length ?? 0) > (current.snippet?.length ?? 0)) current.snippet = source.snippet;
			current.publishedDate = current.publishedDate ?? source.publishedDate;
			if (current.title === current.url) current.title = source.title;
		});
	}

	const scored = [...merged.values()].map((entry) => {
		let score = 0;
		for (const rank of entry.ranks.values()) score += 1 / (RRF_K + rank);
		score += CONSENSUS_BONUS * Math.max(0, entry.ranks.size - 1);
		return { entry, score };
	});
	scored.sort((a, b) => {
		if (b.score !== a.score) return b.score - a.score;
		if (b.entry.ranks.size !== a.entry.ranks.size) return b.entry.ranks.size - a.entry.ranks.size;
		const bestA = Math.min(...a.entry.ranks.values());
		const bestB = Math.min(...b.entry.ranks.values());
		if (bestA !== bestB) return bestA - bestB;
		return a.entry.url < b.entry.url ? -1 : a.entry.url > b.entry.url ? 1 : 0;
	});

	return scored.slice(0, limit).map(({ entry }) => ({
		title: entry.title,
		url: entry.url,
		snippet: entry.snippet,
		publishedDate: entry.publishedDate,
	}));
}

export default function litellmSearchExtension(pi: ExtensionAPI) {
	const config = {
		webSearch: async (raw: unknown) => {
			const params = readParams(raw);
			const marker = parseMarker(params.query);
			if (!marker.query) throw new Error("web search: empty query after removing the @ws marker");

			const requested = params.numSearchResults ?? params.limit ?? DEFAULT_LIMIT;
			const limit = marker.limit ?? Math.max(1, Math.min(20, Math.floor(requested)));
			const explicitProviders = marker.providers !== null;
			const providers = marker.providers ?? PROVIDERS;
			// No provider list means "serial fallback"; only an explicit
			// multi-provider selection defaults to aggregation.
			const mode = marker.mode ?? (explicitProviders && providers.length > 1 ? "aggregate" : "fallback");
			const domains = (params.parsedQuery?.sites ?? [])
				.map((site) => site.replace(/^https?:\/\//, "").split(/[/?#]/)[0] ?? "")
				.filter(Boolean)
				.slice(0, 20);

			if (params.signal?.aborted) throw params.signal.reason ?? new Error("web search aborted");

			if (mode === "fallback") {
				const failures: string[] = [];
				for (const provider of providers) {
					try {
						const result = await searchOne(provider, marker.query, limit, domains, params.signal);
						if (result.sources.length > 0) {
							return {
								provider: "litellm",
								model: `fallback(${provider})`,
								sources: result.sources.slice(0, limit),
							};
						}
						failures.push(`${provider}: no results`);
					} catch (error) {
						if (params.signal?.aborted) throw error;
						failures.push(error instanceof Error ? error.message : String(error));
					}
				}
				throw new Error(`web search failed (fallback ${providers.join("->")}): ${failures.join("; ")}`);
			}

			const settled = await Promise.allSettled(
				providers.map((provider) => searchOne(provider, marker.query, limit, domains, params.signal)),
			);
			if (params.signal?.aborted) throw params.signal.reason ?? new Error("web search aborted");

			const successes: ProviderResult[] = [];
			const failures: string[] = [];
			settled.forEach((outcome, index) => {
				const provider = providers[index] as ProviderName;
				if (outcome.status === "fulfilled") {
					if (outcome.value.sources.length > 0) successes.push(outcome.value);
					else failures.push(`${provider}: no results`);
				} else {
					failures.push(`${provider}: ${outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason)}`);
				}
			});

			if (successes.length === 0) {
				throw new Error(`web search failed (aggregate ${providers.join("+")}): ${failures.join("; ") || "no results"}`);
			}

			return {
				provider: "litellm",
				model: `aggregate(${successes.map((result) => result.provider).join("+")})`,
				sources: aggregate(successes, limit),
			};
		},
	};

	// Runtime supports the provider-level webSearch hook, but the public
	// ProviderConfig type of this version does not declare it yet.
	pi.registerProvider("web", config as unknown as Parameters<ExtensionAPI["registerProvider"]>[1]);
}
