import { findComps } from "./ebay.ts";
import { identify } from "./gemini.ts";
import { price } from "./pricing.ts";
import { APIError } from "./types.ts";
import type { Cues, Env, Fetch } from "./types.ts";

/** A 1024 px JPEG is well under 1 MB; base64 adds a third. */
const MAX_BODY = 3_000_000;

export async function handle(request: Request, env: Env, fetcher: Fetch): Promise<Response> {
  try {
    const { pathname } = new URL(request.url);
    if (pathname !== "/v1/valuations" && pathname !== "/v1/status") throw new APIError(404, "not_found", "No such endpoint.");
    await authorise(request, env);
    if (pathname === "/v1/status") {
      return Response.json({ ok: true, vision: !!env.GEMINI_API_KEY, ebay: !!(env.EBAY_CLIENT_ID && env.EBAY_CLIENT_SECRET), soldPrices: env.EBAY_SOLD_DATA === "1" });
    }
    if (request.method !== "POST") throw new APIError(405, "method", "Use POST.");
    const { image, cues } = await readBody(request);
    const item = await identify(image, cues, env, fetcher);
    const { comps, notices } = item.identified
      ? await findComps(item, cues.barcodes.find(isGTIN) ?? null, env, fetcher)
      : { comps: [], notices: ["not_identified"] };
    return Response.json(price(item, comps, notices));
  } catch (error) {
    const known = error instanceof APIError ? error : new APIError(500, "internal", "Something went wrong on the backend.");
    if (!(error instanceof APIError)) console.error(error);
    const headers: Record<string, string> = known.retryAfter ? { "retry-after": String(known.retryAfter) } : {};
    return Response.json({ error: { code: known.code, message: known.message } }, { status: known.status, headers });
  }
}

async function authorise(request: Request, env: Env) {
  if (!env.APP_TOKEN) throw new APIError(500, "not_configured", "The backend has no APP_TOKEN.");
  const given = request.headers.get("authorization")?.replace(/^Bearer /, "") ?? "";
  // Compare digests so timing reveals nothing about the token.
  const digest = async (s: string) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const [a, b] = await Promise.all([digest(given), digest(env.APP_TOKEN)]);
  if (a.reduce((diff, byte, i) => diff | (byte ^ b[i]!), 0) !== 0) throw new APIError(401, "unauthorised", "The access token wasn't accepted.");
}

async function readBody(request: Request): Promise<{ image: string; cues: Cues }> {
  if (Number(request.headers.get("content-length")) > MAX_BODY) throw new APIError(413, "too_large", "The photo is too large.");
  const raw = await request.text();
  if (raw.length > MAX_BODY) throw new APIError(413, "too_large", "The photo is too large.");
  let json: any;
  try { json = JSON.parse(raw); } catch { throw new APIError(400, "bad_request", "The request isn't JSON."); }
  const image = json?.imageBase64;
  // "/9j/" is the JPEG signature in base64.
  if (typeof image !== "string" || !image.startsWith("/9j/")) throw new APIError(400, "bad_request", "imageBase64 must be a JPEG.");
  const strings = (v: unknown, max: number) =>
    (Array.isArray(v) ? v.filter((s): s is string => typeof s === "string").slice(0, max).map((s) => s.slice(0, 120)) : []);
  return { image, cues: { textLines: strings(json.cues?.textLines, 25), barcodes: strings(json.cues?.barcodes, 5) } };
}

/** EAN/UPC/ISBN-13 check digit. */
export function isGTIN(code: string): boolean {
  if (!/^(\d{8}|\d{12,14})$/.test(code)) return false;
  const digits = [...code].map(Number);
  const check = digits.pop()!;
  const sum = digits.reverse().reduce((total, d, i) => total + d * (i % 2 === 0 ? 3 : 1), 0);
  return (10 - (sum % 10)) % 10 === check;
}

export default { fetch: (request: Request, env: Env) => handle(request, env, (input, init) => fetch(input, init)) };
