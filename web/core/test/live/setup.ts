// Shared setup for live checks against rb-heard-you-say-23ef. The App Check debug token is read from a file
// outside the repo (HYS_APPCHECK_DEBUG_TOKEN_FILE); its value is kept outside the repository, in that file only.
import { readFileSync } from "node:fs";
import { initFirebase, startCustomAppCheck } from "../../src/firebase";

// The project's web config (from the Firebase console) is not in the repo: HYS_WEB_CONFIG_FILE points to it
// (default firebase/web-config.json, which .gitignore keeps out).
const webConfigFile = process.env.HYS_WEB_CONFIG_FILE ?? new URL("../../../../firebase/web-config.json", import.meta.url);
export const webConfig = JSON.parse(readFileSync(webConfigFile, "utf8"));

function debugToken(): string {
  const f = process.env.HYS_APPCHECK_DEBUG_TOKEN_FILE;
  if (!f) throw new Error("HYS_APPCHECK_DEBUG_TOKEN_FILE is not set (App Check debug token file outside the repo)");
  return readFileSync(f, "utf8").trim();
}

export async function exchangeDebugToken() {
  const url = `https://firebaseappcheck.googleapis.com/v1/projects/${webConfig.projectId}/apps/${webConfig.appId}:exchangeDebugToken?key=${webConfig.apiKey}`;
  const res = await fetch(url, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ debugToken: debugToken() }) });
  const j = (await res.json()) as { token?: string; ttl?: string };
  if (!res.ok || !j.token) throw new Error(`App Check exchange failed: HTTP ${res.status}`);
  return { token: j.token, expireTimeMillis: Date.now() + (parseInt(j.ttl ?? "3600", 10) - 60) * 1000 };
}

/** A Firebase app with App Check (custom provider fed by the debug token). */
export function appWithAppCheck(name: string) {
  const init = initFirebase(webConfig, {}, { isBrowser: false, startAppCheck: () => null, name });
  startCustomAppCheck(init.app, exchangeDebugToken);
  return init;
}

/** A Firebase app without App Check (the control). */
export function appWithoutAppCheck(name: string) {
  return initFirebase(webConfig, {}, { isBrowser: false, startAppCheck: () => null, name });
}
