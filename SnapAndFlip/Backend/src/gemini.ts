import { IDENTIFICATION_SCHEMA, SYSTEM_PROMPT, userPrompt } from "./prompt.ts";
import { APIError, CONDITIONS, PARCELS, PLUGS } from "./types.ts";
import type { Cues, Env, Fetch, Identification } from "./types.ts";

const DEFAULT_MODEL = "gemini-flash-lite-latest";
const FALLBACK_MODEL = "gemini-2.5-flash-lite";

export async function identify(imageBase64: string, cues: Cues, env: Env, fetcher: Fetch): Promise<Identification> {
  if (!env.GEMINI_API_KEY) throw new APIError(500, "not_configured", "The backend has no GEMINI_API_KEY.");
  const body = JSON.stringify({
    systemInstruction: { parts: [{ text: SYSTEM_PROMPT }] },
    contents: [{
      role: "user",
      parts: [{ inlineData: { mimeType: "image/jpeg", data: imageBase64 } }, { text: userPrompt(cues) }],
    }],
    generationConfig: { responseMimeType: "application/json", responseSchema: IDENTIFICATION_SCHEMA },
  });
  const call = (model: string) =>
    fetcher(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY! },
      body,
      signal: AbortSignal.timeout(45_000),
    });

  const model = env.GEMINI_MODEL || DEFAULT_MODEL;
  let response: Response;
  try {
    response = await call(model);
    if (response.status === 404 && model !== FALLBACK_MODEL) response = await call(FALLBACK_MODEL);
  } catch {
    throw new APIError(504, "vision_unreachable", "The photo reader didn't respond in time.");
  }
  if (response.status === 429) {
    const after = Number(response.headers.get("retry-after"));
    throw new APIError(429, "quota", "The photo reader's limit is used up for now.", after > 0 ? after : 60);
  }
  if (!response.ok) {
    // Logged for the operator; the upstream message is not passed to the app.
    console.error("Gemini", response.status, (await response.text()).slice(0, 500));
    throw new APIError(502, "vision_failed", `The photo reader failed (${response.status}).`);
  }

  const json = await response.json() as any;
  const text = (json?.candidates?.[0]?.content?.parts ?? [])
    .filter((p: any) => !p.thought && typeof p.text === "string").map((p: any) => p.text).join("");
  if (!text) throw new APIError(422, "unreadable", "The photo reader couldn't read this photo.");
  try {
    return parseIdentification(JSON.parse(text));
  } catch {
    throw new APIError(502, "vision_malformed", "The photo reader sent an unexpected answer.");
  }
}

/** Model output is untrusted: coerce every field, and drop anything out of range. */
export function parseIdentification(raw: any): Identification {
  if (typeof raw !== "object" || raw === null) throw new Error("not an object");
  const text = (v: unknown) => (typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, 200) : "");
  const optional = (v: unknown) => { const t = text(v); return t && !/^(null|unknown|n\/a|none)$/i.test(t) ? t : null; };
  const list = (v: unknown) => (Array.isArray(v) ? v.map(text).filter(Boolean).slice(0, 12) : []);
  const cents = (v: unknown) => (typeof v === "number" && Number.isFinite(v) && v > 0 && v < 100_000_000 ? Math.round(v) : 0);
  const oneOf = <T extends string>(v: unknown, all: readonly T[], fallback: T) => (all.includes(v as T) ? (v as T) : fallback);

  const title = text(raw.title);
  const rough = [cents(raw.roughLowCents), cents(raw.roughLikelyCents), cents(raw.roughHighCents)].sort((a, b) => a - b);
  const confidence = Number(raw.identificationConfidence);
  return {
    identified: raw.identified === true && title !== "",
    title,
    brand: optional(raw.brand),
    model: optional(raw.model),
    category: text(raw.category) || "Other",
    size: optional(raw.size),
    colour: optional(raw.colour),
    material: optional(raw.material),
    condition: oneOf(raw.condition, CONDITIONS, "good"),
    flaws: list(raw.flaws),
    keywords: list(raw.keywords),
    searchQuery: text(raw.searchQuery) || title,
    identificationConfidence: Number.isFinite(confidence) ? Math.min(1, Math.max(0, confidence)) : 0,
    visiblePriceTagCents: cents(raw.visiblePriceTagCents) || null,
    isElectrical: raw.isElectrical === true,
    plug: oneOf(raw.plug, PLUGS, raw.isElectrical === true ? "not_visible" : "none"),
    suggestedParcel: oneOf(raw.suggestedParcel, PARCELS, "medium"),
    demandNote: optional(raw.demandNote),
    roughLowCents: rough[0]!,
    roughLikelyCents: rough[1]!,
    roughHighCents: rough[2]!,
  };
}
