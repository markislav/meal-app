import type { Comp, Env, Fetch, Identification } from "./types.ts";

const API = "https://api.ebay.com";
const SCOPE = "https://api.ebay.com/oauth/api_scope";
const SOLD_SCOPE = `${SCOPE}/buy.marketplace.insights`;
/** Below this many Australian comps, overseas listings are added and the result is flagged. */
export const SPARSE = 4;
const GST = 1.1;

/** Tokens last about two hours; kept per isolate, keyed by client and scope. */
const tokens = new Map<string, { value: string; expires: number }>();
export function clearTokenCache() { tokens.clear(); }

async function token(env: Env, scope: string, fetcher: Fetch): Promise<string> {
  const key = `${env.EBAY_CLIENT_ID} ${scope}`;
  const cached = tokens.get(key);
  if (cached && cached.expires > Date.now()) return cached.value;
  const response = await fetcher(`${API}/identity/v1/oauth2/token`, {
    method: "POST",
    headers: {
      authorization: `Basic ${btoa(`${env.EBAY_CLIENT_ID}:${env.EBAY_CLIENT_SECRET}`)}`,
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({ grant_type: "client_credentials", scope }).toString(),
    signal: AbortSignal.timeout(8_000),
  });
  if (!response.ok) throw new Error(`eBay sign-in failed (${response.status})`);
  const json = await response.json() as any;
  tokens.set(key, { value: json.access_token, expires: Date.now() + (json.expires_in - 120) * 1000 });
  return json.access_token;
}

const words = (s: string) => s.toLowerCase().normalize("NFKD").replace(/[\u0300-\u036f]/g, "").match(/[a-z0-9]+/g) ?? [];
const JUNK = /\b(for parts|parts only|not working|faulty|spares|box only|manual only|empty box|replacement|compatible with|bulk lot|job lot)\b/i;

/** Keyword search returns accessories and near misses; those would skew the median. */
export function isRelevant(title: string, item: Pick<Identification, "brand" | "searchQuery">): boolean {
  if (JUNK.test(title)) return false;
  const have = new Set(words(title));
  if (item.brand && !words(item.brand).every((w) => have.has(w)) && !words(title).join("").includes(words(item.brand).join(""))) return false;
  const wanted = [...new Set(words(item.searchQuery))];
  return wanted.length === 0 || wanted.filter((w) => have.has(w)).length / wanted.length >= 0.6;
}

const cents = (money: any, currency: string): number | null => {
  const value = Number(money?.value);
  return money?.currency === currency && Number.isFinite(value) && value >= 0 ? Math.round(value * 100) : null;
};

const webURL = (v: unknown): string | null => (typeof v === "string" && v.startsWith("https://") ? v : null);

async function getJSON(url: URL, marketplace: string, bearer: string, fetcher: Fetch): Promise<any> {
  const response = await fetcher(url.toString(), {
    headers: {
      authorization: `Bearer ${bearer}`,
      "x-ebay-c-marketplace-id": marketplace,
      // Makes overseas results quote postage to Australia.
      "x-ebay-c-enduserctx": "contextualLocation=country=AU",
    },
    signal: AbortSignal.timeout(8_000),
  });
  if (!response.ok) throw new Error(`eBay search failed (${response.status})`);
  return response.json();
}

async function active(item: Identification, gtin: string | null, marketplace: Comp["marketplace"], env: Env, fetcher: Fetch,
                      rate: number, askingToSold: number): Promise<Comp[]> {
  const country = marketplace.slice(5);
  const currency = marketplace === "EBAY_AU" ? "AUD" : marketplace === "EBAY_US" ? "USD" : "GBP";
  const url = new URL(`${API}/buy/browse/v1/item_summary/search`);
  if (gtin) url.searchParams.set("gtin", gtin); else url.searchParams.set("q", item.searchQuery);
  url.searchParams.set("limit", "50");
  const conditions = item.condition === "new_with_tags" ? "NEW" : "USED";
  url.searchParams.set("filter", `conditions:{${conditions}},buyingOptions:{FIXED_PRICE},itemLocationCountry:${country}`);
  const json = await getJSON(url, marketplace, await token(env, SCOPE, fetcher), fetcher);

  return (json.itemSummaries ?? []).flatMap((s: any): Comp[] => {
    const price = cents(s.price, currency);
    if (!price || typeof s.title !== "string" || (!gtin && !isRelevant(s.title, item))) return [];
    let priceCents = price;
    if (marketplace !== "EBAY_AU") {
      // Import parity: what an Australian buyer would pay to land the same item. Without a
      // postage quote that can't be worked out, so the listing is skipped.
      const postage = cents(s.shippingOptions?.[0]?.shippingCost, currency);
      if (postage === null) return [];
      priceCents = Math.round((price + postage) * rate * GST);
    }
    return [{
      title: s.title, priceCents, adjustedCents: Math.round(priceCents * askingToSold),
      kind: "active", marketplace, soldDate: null, url: webURL(s.itemWebUrl),
    }];
  });
}

async function sold(item: Identification, gtin: string | null, env: Env, fetcher: Fetch): Promise<Comp[]> {
  const url = new URL(`${API}/buy/marketplace_insights/v1_beta/item_sales/search`);
  if (gtin) url.searchParams.set("gtin", gtin); else url.searchParams.set("q", item.searchQuery);
  url.searchParams.set("limit", "50");
  const json = await getJSON(url, "EBAY_AU", await token(env, SOLD_SCOPE, fetcher), fetcher);
  return (json.itemSales ?? []).flatMap((s: any): Comp[] => {
    const price = cents(s.lastSoldPrice, "AUD");
    if (!price || typeof s.title !== "string" || (!gtin && !isRelevant(s.title, item))) return [];
    return [{
      title: s.title, priceCents: price, adjustedCents: price, kind: "sold", marketplace: "EBAY_AU",
      soldDate: typeof s.lastSoldDate === "string" ? s.lastSoldDate : null, url: webURL(s.itemWebUrl),
    }];
  });
}

/** Today's rate to AUD from the European Central Bank's published figures. */
async function rateToAUD(currency: "USD" | "GBP", fetcher: Fetch): Promise<number> {
  const response = await fetcher(`https://api.frankfurter.dev/v1/latest?base=${currency}&symbols=AUD`, { signal: AbortSignal.timeout(5_000) });
  const rate = Number((await response.json() as any)?.rates?.AUD);
  if (!response.ok || !(rate > 0)) throw new Error("No exchange rate");
  return rate;
}

export interface CompSearch { comps: Comp[]; notices: string[] }

/** Australian comps first; overseas only when those are sparse. Never throws: a failed lookup becomes a notice. */
export async function findComps(item: Identification, gtin: string | null, env: Env, fetcher: Fetch): Promise<CompSearch> {
  if (!env.EBAY_CLIENT_ID || !env.EBAY_CLIENT_SECRET) return { comps: [], notices: ["ebay_not_configured"] };
  const configured = Number(env.ASKING_TO_SOLD);
  const askingToSold = configured > 0 && configured <= 1 ? configured : 0.8;
  const notices = new Set<string>();
  const attempt = async (search: () => Promise<Comp[]>, notice: string): Promise<Comp[]> => {
    try { return await search(); } catch (error) {
      console.error(notice, error instanceof Error ? error.message : error);
      notices.add(notice);
      return [];
    }
  };

  const local = async (code: string | null) => (await Promise.all([
    env.EBAY_SOLD_DATA === "1" ? attempt(() => sold(item, code, env, fetcher), "sold_prices_unavailable") : [],
    attempt(() => active(item, code, "EBAY_AU", env, fetcher, 1, askingToSold), "ebay_unavailable"),
  ])).flat();

  let comps = gtin ? await local(gtin) : [];
  // Second-hand listings often omit the barcode, so fall back to keywords.
  if (comps.length < SPARSE) comps = merge(comps, await local(null));
  if (comps.length < SPARSE && !notices.has("ebay_unavailable")) {
    const abroad = (marketplace: "EBAY_US" | "EBAY_GB", currency: "USD" | "GBP") =>
      attempt(async () => active(item, null, marketplace, env, fetcher, await rateToAUD(currency, fetcher), askingToSold), "overseas_unavailable");
    comps = merge(comps, (await Promise.all([abroad("EBAY_US", "USD"), abroad("EBAY_GB", "GBP")])).flat());
  }
  return { comps, notices: [...notices] };
}

function merge(a: Comp[], b: Comp[]): Comp[] {
  const seen = new Set<string>();
  return [...a, ...b].filter((c) => {
    const key = c.url?.split("?")[0] ?? `${c.title}|${c.priceCents}|${c.soldDate}`;
    return seen.has(key) ? false : (seen.add(key), true);
  });
}
