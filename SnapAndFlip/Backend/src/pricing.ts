import { SPARSE } from "./ebay.ts";
import type { Comp, Identification, Valuation } from "./types.ts";

const OVERSEAS_WEIGHT = 0.35;
const MIN_SOLD = 3;

type Weighted = { cents: number; weight: number };

export function weightedQuantile(values: Weighted[], q: number): number {
  const sorted = [...values].sort((a, b) => a.cents - b.cents);
  const total = sorted.reduce((sum, v) => sum + v.weight, 0);
  let running = 0;
  for (const [i, v] of sorted.entries()) {
    running += v.weight;
    if (Math.abs(running - total * q) < 1e-9 && sorted[i + 1]) return Math.round((v.cents + sorted[i + 1]!.cents) / 2);
    if (running > total * q) return v.cents;
  }
  return sorted.at(-1)!.cents;
}

/** Drops prices outside 1.5x the interquartile range; needs enough points to mean anything. */
function withoutOutliers(comps: Comp[]): Comp[] {
  if (comps.length < 5) return comps;
  const all = comps.map((c) => ({ cents: c.adjustedCents, weight: 1 }));
  const q1 = weightedQuantile(all, 0.25), q3 = weightedQuantile(all, 0.75), slack = 1.5 * (q3 - q1);
  return comps.filter((c) => c.adjustedCents >= q1 - slack && c.adjustedCents <= q3 + slack);
}

export function price(item: Identification, comps: Comp[], notices: string[]): Valuation {
  const local = comps.filter((c) => c.marketplace === "EBAY_AU");
  const sold = local.filter((c) => c.kind === "sold");
  // Real sold prices beat asking prices, so once there are enough, use nothing else.
  const pool = withoutOutliers(sold.length >= MIN_SOLD ? sold : comps);
  const lowLocal = local.length < SPARSE && sold.length < MIN_SOLD;

  let basis: Valuation["basis"];
  let numbers: [number, number, number] | null;
  let compFactor: number;
  if (pool.length > 0) {
    basis = sold.length >= MIN_SOLD ? "sold_comps" : "active_listings";
    const weighted = pool.map((c) => ({ cents: c.adjustedCents, weight: c.marketplace === "EBAY_AU" ? 1 : OVERSEAS_WEIGHT }));
    numbers = [weightedQuantile(weighted, 0.25), weightedQuantile(weighted, 0.5), weightedQuantile(weighted, 0.75)];
    compFactor = pool.length >= 8 ? 1 : pool.length >= SPARSE ? 0.85 : 0.6;
    if (basis === "active_listings") compFactor *= 0.75;
    if (lowLocal) compFactor *= 0.7;
    if (numbers[2] - numbers[0] > numbers[1]) compFactor *= 0.8;
  } else if (item.identified && item.roughLikelyCents > 0) {
    basis = "model_estimate";
    numbers = [item.roughLowCents, item.roughLikelyCents, item.roughHighCents];
    compFactor = 0.35;
  } else {
    basis = "none";
    numbers = null;
    compFactor = 0;
  }

  const { roughLowCents, roughLikelyCents, roughHighCents, searchQuery, visiblePriceTagCents, suggestedParcel, demandNote,
          isElectrical, plug, ...identity } = item;
  return {
    schemaVersion: 1,
    item: identity,
    searchQuery,
    currency: "AUD",
    lowCents: numbers?.[0] ?? null,
    estimatedSoldCents: numbers?.[1] ?? null,
    highCents: numbers?.[2] ?? null,
    confidence: Math.round(item.identificationConfidence * compFactor * 100) / 100,
    basis,
    lowLocalCompConfidence: lowLocal,
    comps: [...pool].sort((a, b) => Number(b.marketplace === "EBAY_AU") - Number(a.marketplace === "EBAY_AU")).slice(0, 12),
    visiblePriceTagCents,
    suggestedParcel,
    // Second-hand mains goods need checking before resale, whatever the plug looks like.
    electrical: { isElectrical, plug, needsComplianceCheck: isElectrical },
    demandNote,
    notices,
  };
}
