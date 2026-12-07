/**
 * Build identity is baked into the image at build time (`ARG APP_BUILD_SHA`),
 * never generated at runtime. That is what lets the host, the workflow, and a
 * reviewer prove which commit is actually serving traffic.
 */
export interface BuildIdentity {
  /** 40 (SHA-1) or 64 (SHA-256) lowercase hexadecimal characters. */
  readonly sha: string;
  /** Canonical ISO-8601 UTC timestamp. */
  readonly time: string;
}

export const UNKNOWN_BUILD_SHA = '0'.repeat(40);
export const UNKNOWN_BUILD_TIME = '1970-01-01T00:00:00.000Z';

const SHA_PATTERN = /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/;

export function readBuildIdentity(source: NodeJS.ProcessEnv = process.env): BuildIdentity {
  const rawSha = source.APP_BUILD_SHA?.trim() || UNKNOWN_BUILD_SHA;
  if (!SHA_PATTERN.test(rawSha)) {
    throw new Error(
      'APP_BUILD_SHA must be a 40-character (SHA-1) or 64-character (SHA-256) lowercase hex commit SHA; ' +
        'the image was built without a valid --build-arg APP_BUILD_SHA',
    );
  }

  const rawTime = source.APP_BUILD_TIME?.trim() || UNKNOWN_BUILD_TIME;
  const parsedTime = Date.parse(rawTime);
  if (Number.isNaN(parsedTime)) {
    throw new Error(
      `APP_BUILD_TIME must be an ISO-8601 timestamp, got ${JSON.stringify(rawTime)}`,
    );
  }

  return { sha: rawSha, time: new Date(parsedTime).toISOString() };
}
