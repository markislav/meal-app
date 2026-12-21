import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { beforeEach, test } from "node:test";
import { Ajv } from "ajv";
import { clearTokenCache, isRelevant } from "../src/ebay.ts";
import { parseIdentification } from "../src/gemini.ts";
import { handle, isGTIN } from "../src/index.ts";
import { price, weightedQuantile } from "../src/pricing.ts";
import type { Comp, Env, Fetch } from "../src/types.ts";

const schema = JSON.parse(readFileSync(new URL("../valuation.schema.json", import.meta.url), "utf8"));
const validate = new Ajv({ allowUnionTypes: true }).compile(schema);

const blazer = {
  identified: true, title: "Country Road wool blazer", brand: "Country Road", model: null, category: "Women's clothing",
  size: "AU 12", colour: "Navy", material: "Wool", condition: "good", flaws: ["Light pilling at cuffs"], keywords: ["tailored", "work"],
  searchQuery: "Country Road wool blazer", identificationConfidence: 0.9, visiblePriceTagCents: 1200, isElectrical: false, plug: "none",
  suggestedParcel: "medium", demandNote: null, roughLowCents: 3000, roughLikelyCents: 5000, roughHighCents: 8000,
};
const env: Env = { APP_TOKEN: "secret", GEMINI_API_KEY: "g", EBAY_CLIENT_ID: "id", EBAY_CLIENT_SECRET: "s", ASKING_TO_SOLD: "0.8" };

const listing = (value: number, i: number, currency = "AUD", extra = {}) => ({
  title: `Country Road wool blazer size ${8 + i}`, price: { value: value.toFixed(2), currency }, itemWebUrl: `https://www.ebay.com.au/itm/${currency}${i}`, ...extra,
});

interface World { item?: object; au?: object[]; us?: object[]; sold?: object[] | number; gemini?: Response; ebayDown?: boolean }
function world(w: World) {
  const calls: { url: string; init?: RequestInit }[] = [];
  const fetcher: Fetch = async (url, init) => {
    calls.push({ url, init });
    if (url.includes("generativelanguage")) {
      return w.gemini ?? Response.json({ candidates: [{ content: { parts: [{ text: JSON.stringify(w.item ?? blazer) }] } }] });
    }
    if (url.includes("frankfurter")) return Response.json({ rates: { AUD: 1.5 } });
    if (w.ebayDown) return new Response("", { status: 503 });
    if (url.includes("oauth2/token")) return Response.json({ access_token: "t", expires_in: 7200 });
    if (url.includes("item_sales")) return typeof w.sold === "number" ? new Response("", { status: w.sold }) : Response.json({ itemSales: w.sold ?? [] });
    const market = (init?.headers as Record<string, string>)["x-ebay-c-marketplace-id"];
    return Response.json({ itemSummaries: market === "EBAY_AU" ? w.au ?? [] : market === "EBAY_US" ? w.us ?? [] : [] });
  };
  return { fetcher, calls };
}
const post = (body: unknown = { imageBase64: "/9j/abc", cues: { textLines: ["COUNTRY ROAD"], barcodes: [] } }, token = "secret") =>
  new Request("https://x/v1/valuations", { method: "POST", headers: { authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
async function value(w: World, e: Env = env, body?: unknown) {
  const { fetcher, calls } = world(w);
  const response = await handle(post(body), e, fetcher);
  const json = await response.json() as any;
  if (response.ok) assert.ok(validate(json), JSON.stringify(validate.errors));
  return { response, json, calls };
}

beforeEach(clearTokenCache);

test("asking prices are discounted, and labelled as asking prices", async () => {
  const { json } = await value({ au: [50, 60, 70, 80, 90].map((v, i) => listing(v, i)) });
  assert.equal(json.basis, "active_listings");
  assert.equal(json.estimatedSoldCents, 5600); // median 70 x 0.8
  assert.equal(json.lowLocalCompConfidence, false);
  // The Swift tests decode this exact file, so the two sides can't drift apart.
  const fixture = new URL("../fixtures/valuation-response.json", import.meta.url);
  if (process.env.UPDATE_FIXTURES) writeFileSync(fixture, JSON.stringify(json, null, 2) + "\n");
  assert.deepEqual(json, JSON.parse(readFileSync(fixture, "utf8")));
});

test("enough Australian sold prices override asking prices, undiscounted", async () => {
  const sold = [40, 44, 48].map((v, i) => ({ title: `Country Road wool blazer ${i}`, lastSoldPrice: { value: String(v), currency: "AUD" }, lastSoldDate: "2026-12-01T00:00:00Z", itemWebUrl: `https://e/${i}` }));
  const { json } = await value({ sold, au: [200, 210, 220, 230].map((v, i) => listing(v, i)) }, { ...env, EBAY_SOLD_DATA: "1" });
  assert.equal(json.basis, "sold_comps");
  assert.equal(json.estimatedSoldCents, 4400);
  assert.ok(json.comps.every((c: Comp) => c.kind === "sold"));
});

test("a refused sold-price API degrades to asking prices with a notice", async () => {
  const { json } = await value({ sold: 403, au: [50, 60, 70, 80].map((v, i) => listing(v, i)) }, { ...env, EBAY_SOLD_DATA: "1" });
  assert.equal(json.basis, "active_listings");
  assert.deepEqual(json.notices, ["sold_prices_unavailable"]);
});

test("overseas comps are used only when local ones are sparse, at landed cost, and flagged", async () => {
  const us = [listing(20, 0, "USD", { shippingOptions: [{ shippingCost: { value: "10.00", currency: "USD" } }] }), listing(5, 1, "USD")];
  const { json } = await value({ au: [], us });
  assert.equal(json.lowLocalCompConfidence, true);
  assert.equal(json.comps.length, 1, "a listing with no postage quote can't be landed");
  assert.equal(json.comps[0].priceCents, 4950); // (20 + 10) x 1.5 x 1.1
  const local = await value({ au: [50, 60, 70, 80].map((v, i) => listing(v, i)), us });
  assert.ok(!local.calls.some((c) => c.url.includes("frankfurter")));
});

test("with no market data the price is the model's guess, with low confidence", async () => {
  const { json } = await value({}, { APP_TOKEN: "secret", GEMINI_API_KEY: "g" });
  assert.equal(json.basis, "model_estimate");
  assert.equal(json.estimatedSoldCents, 5000);
  assert.ok(json.confidence < 0.4);
  assert.deepEqual(json.notices, ["ebay_not_configured"]);
});

test("an eBay outage still returns a valuation", async () => {
  const { json } = await value({ ebayDown: true });
  assert.equal(json.basis, "model_estimate");
  assert.deepEqual(json.notices, ["ebay_unavailable"]);
});

test("nothing identified means no price and no eBay search", async () => {
  const { json, calls } = await value({ item: { ...blazer, identified: false } });
  assert.equal(json.basis, "none");
  assert.equal(json.estimatedSoldCents, null);
  assert.equal(calls.length, 1);
});

test("a valid barcode is searched first", async () => {
  const body = { imageBase64: "/9j/abc", cues: { textLines: [], barcodes: ["123", "9780141439518"] } };
  const { calls } = await value({ au: [1, 2, 3, 4].map((v, i) => listing(v * 10, i)) }, env, body);
  const searches = calls.filter((c) => c.url.includes("item_summary"));
  assert.equal(searches.length, 1);
  assert.match(searches[0]!.url, /gtin=9780141439518/);
});

test("mains items are always flagged for a compliance check", async () => {
  const { json } = await value({ item: { ...blazer, isElectrical: true, plug: "au" } });
  assert.deepEqual(json.electrical, { isElectrical: true, plug: "au", needsComplianceCheck: true });
});

test("requests are authenticated and validated before any upstream call", async () => {
  const { fetcher, calls } = world({});
  assert.equal((await handle(post(undefined, "wrong"), env, fetcher)).status, 401);
  assert.equal((await handle(post(undefined, ""), { ...env, APP_TOKEN: "" }, fetcher)).status, 500, "an unset token must not let anyone in");
  assert.equal((await handle(post({ imageBase64: "iVBOR" }), env, fetcher)).status, 400);
  assert.equal((await handle(post({ imageBase64: "/9j/" + "a".repeat(3_000_001) }), env, fetcher)).status, 413);
  assert.equal(calls.length, 0);
});

test("a used-up quota is passed on with a retry time; upstream detail is not", async () => {
  const quota = await value({ gemini: new Response("", { status: 429, headers: { "retry-after": "17" } }) });
  assert.equal(quota.response.status, 429);
  assert.equal(quota.response.headers.get("retry-after"), "17");
  const failed = await value({ gemini: new Response("internal detail", { status: 400 }) });
  assert.equal(failed.response.status, 502);
  assert.ok(!JSON.stringify(failed.json).includes("internal detail"));
});

test("comp relevance", () => {
  const item = { brand: "Sunbeam", searchQuery: "Sunbeam Mixmaster MX8900" };
  assert.ok(isRelevant("Vintage SUNBEAM Mixmaster MX8900 stand mixer", item));
  assert.ok(!isRelevant("Kenwood Mixmaster MX8900", item));
  assert.ok(!isRelevant("Sunbeam Mixmaster MX8900 for parts", item));
  assert.ok(!isRelevant("Sunbeam electric blanket", item));
  assert.ok(isRelevant("RM Williams boots 9G", { brand: "R.M. Williams", searchQuery: "RM Williams boots" }));
});

test("one silly price doesn't move the estimate", () => {
  const comps: Comp[] = [50, 52, 54, 56, 58, 5000].map((v, i) => ({ title: `${i}`, priceCents: v * 100, adjustedCents: v * 100, kind: "sold", marketplace: "EBAY_AU", soldDate: null, url: null }));
  const result = price(parseIdentification(blazer), comps, []);
  assert.equal(result.comps.length, 5);
  assert.equal(result.estimatedSoldCents, 5400);
});

test("model output is sanitised", () => {
  const item = parseIdentification({ title: "  Vase\n ", identified: true, brand: "Unknown", condition: "mint", identificationConfidence: 7, roughLowCents: 900, roughLikelyCents: -5, roughHighCents: 400 });
  assert.equal(item.title, "Vase");
  assert.equal(item.brand, null);
  assert.equal(item.condition, "good");
  assert.equal(item.identificationConfidence, 1);
  assert.deepEqual([item.roughLowCents, item.roughLikelyCents, item.roughHighCents], [0, 400, 900]);
  assert.throws(() => parseIdentification(null));
});

test("helpers", () => {
  assert.equal(weightedQuantile([{ cents: 10, weight: 1 }, { cents: 20, weight: 1 }], 0.5), 15);
  assert.ok(isGTIN("9780141439518") && !isGTIN("9780141439519") && !isGTIN("abc"));
});
