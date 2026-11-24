// The cloud model seam. Production: Firebase AI Logic with InferenceMode.ONLY_IN_CLOUD (src/firebase.ts).
// Tests: a scripted stand-in.

export interface JsonModelResult {
  json: unknown;
  /** Where Firebase AI Logic says it ran ("in_cloud" for the comparison path). */
  source: "in_cloud" | "on_device";
  modelVersion?: string;
}

export interface JsonModel {
  readonly name: string;
  generateJson(prompt: string, schema: unknown, systemInstruction: string): Promise<JsonModelResult>;
}
