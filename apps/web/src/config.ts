export interface AppConfig {
  readonly apiUrl: string;
  readonly buildSha: string;
  readonly publicFlag: boolean;
}

declare global {
  interface Window {
    __APP_CONFIG__?: Partial<AppConfig>;
  }
}

export const UNKNOWN_BUILD_SHA = '0'.repeat(40);

function normaliseApiUrl(value: unknown): string {
  if (typeof value !== 'string' || value.trim().length === 0) {
    return '/api';
  }
  const trimmed = value.trim();
  return trimmed.length > 1 ? trimmed.replace(/\/+$/, '') : trimmed;
}

/**
 * Read public runtime configuration written to `/config.js` at container
 * start. Values are intentionally non-secret: anything here is visible to the
 * browser. The fallback keeps `vite dev` and server-rendered tests working
 * before the generator has run.
 */
export function readAppConfig(
  source: { __APP_CONFIG__?: Partial<AppConfig> } | undefined = typeof window ===
  'undefined'
    ? undefined
    : window,
): AppConfig {
  const injected = source?.__APP_CONFIG__;
  return {
    apiUrl: normaliseApiUrl(injected?.apiUrl),
    buildSha:
      typeof injected?.buildSha === 'string' && injected.buildSha.length > 0
        ? injected.buildSha
        : UNKNOWN_BUILD_SHA,
    publicFlag: injected?.publicFlag === true,
  };
}

/**
 * The build SHA baked into index.html. It is independent of `/config.js` so a
 * reviewer can compare the two and catch a stale or tampered web layer.
 */
export function metaBuildSha(
  doc: Document | undefined = typeof document === 'undefined' ? undefined : document,
): string {
  const content = doc
    ?.querySelector('meta[name="app-build"]')
    ?.getAttribute('content')
    ?.trim();
  return content && /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/.test(content) ? content : UNKNOWN_BUILD_SHA;
}
