export interface Env {
  APP_TOKEN?: string;
  GEMINI_API_KEY?: string;
  GEMINI_MODEL?: string;
  EBAY_CLIENT_ID?: string;
  EBAY_CLIENT_SECRET?: string;
  EBAY_SOLD_DATA?: string;
  ASKING_TO_SOLD?: string;
}

export type Fetch = (input: string, init?: RequestInit) => Promise<Response>;

export interface Cues {
  textLines: string[];
  barcodes: string[];
}

export const CONDITIONS = ["new_with_tags", "like_new", "good", "fair", "poor"] as const;
export const PARCELS = ["small", "medium", "large", "extra_large", "pickup_only"] as const;
export const PLUGS = ["au", "foreign", "not_visible", "none"] as const;

/** What the model reports. It never decides the final price when comps exist. */
export interface Identification {
  identified: boolean;
  title: string;
  brand: string | null;
  model: string | null;
  category: string;
  size: string | null;
  colour: string | null;
  material: string | null;
  condition: (typeof CONDITIONS)[number];
  flaws: string[];
  keywords: string[];
  searchQuery: string;
  identificationConfidence: number;
  visiblePriceTagCents: number | null;
  isElectrical: boolean;
  plug: (typeof PLUGS)[number];
  suggestedParcel: (typeof PARCELS)[number];
  demandNote: string | null;
  roughLowCents: number;
  roughLikelyCents: number;
  roughHighCents: number;
}

export interface Comp {
  title: string;
  /** AUD. For overseas comps, the landed cost: item + postage to Australia + GST. */
  priceCents: number;
  /** What this comp suggests the item would sell for here. */
  adjustedCents: number;
  kind: "sold" | "active";
  marketplace: "EBAY_AU" | "EBAY_US" | "EBAY_GB";
  soldDate: string | null;
  url: string | null;
}

export interface Valuation {
  schemaVersion: 1;
  item: Omit<Identification, "roughLowCents" | "roughLikelyCents" | "roughHighCents" | "searchQuery" | "visiblePriceTagCents" | "suggestedParcel" | "demandNote" | "isElectrical" | "plug">;
  searchQuery: string;
  currency: "AUD";
  estimatedSoldCents: number | null;
  lowCents: number | null;
  highCents: number | null;
  confidence: number;
  basis: "sold_comps" | "active_listings" | "model_estimate" | "none";
  lowLocalCompConfidence: boolean;
  comps: Comp[];
  visiblePriceTagCents: number | null;
  suggestedParcel: Identification["suggestedParcel"];
  electrical: { isElectrical: boolean; plug: Identification["plug"]; needsComplianceCheck: boolean };
  demandNote: string | null;
  notices: string[];
}

export class APIError extends Error {
  status: number;
  code: string;
  retryAfter: number | undefined;
  constructor(status: number, code: string, message: string, retryAfter?: number) {
    super(message);
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
  }
}
