import { describe, expect, it } from 'vitest';

import { metaBuildSha, readAppConfig, UNKNOWN_BUILD_SHA } from '../src/config.js';

const SHA = '0123456789abcdef0123456789abcdef01234567';

describe('readAppConfig', () => {
  it('falls back to safe defaults when no runtime config exists', () => {
    expect(readAppConfig(undefined)).toEqual({
      apiUrl: '/api',
      buildSha: UNKNOWN_BUILD_SHA,
      publicFlag: false,
    });
  });

  it('reads injected public configuration', () => {
    expect(
      readAppConfig({
        __APP_CONFIG__: {
          apiUrl: 'https://example.test/api/',
          buildSha: SHA,
          publicFlag: true,
        },
      }),
    ).toEqual({
      apiUrl: 'https://example.test/api',
      buildSha: SHA,
      publicFlag: true,
    });
  });

  it('ignores malformed injected values', () => {
    const config = readAppConfig({
      __APP_CONFIG__: {
        apiUrl: '   ',
        buildSha: '',
        publicFlag: 'yes' as unknown as boolean,
      },
    });
    expect(config.apiUrl).toBe('/api');
    expect(config.buildSha).toBe(UNKNOWN_BUILD_SHA);
    expect(config.publicFlag).toBe(false);
  });

  it('preserves a root api URL', () => {
    expect(readAppConfig({ __APP_CONFIG__: { apiUrl: '/' } }).apiUrl).toBe('/');
  });
});

describe('metaBuildSha', () => {
  it('reads the baked meta tag', () => {
    const doc = {
      querySelector: () => ({ getAttribute: () => SHA }),
    } as unknown as Document;
    expect(metaBuildSha(doc)).toBe(SHA);
  });

  it('returns the unknown sha when the tag is missing or malformed', () => {
    const missing = { querySelector: () => null } as unknown as Document;
    expect(metaBuildSha(missing)).toBe(UNKNOWN_BUILD_SHA);

    const malformed = {
      querySelector: () => ({ getAttribute: () => 'not-a-sha' }),
    } as unknown as Document;
    expect(metaBuildSha(malformed)).toBe(UNKNOWN_BUILD_SHA);
  });

  it('accepts the 64-character SHA of a SHA-256 repository', () => {
    const sha256 = 'b'.repeat(64);
    const doc = {
      querySelector: () => ({ getAttribute: () => sha256 }),
    } as unknown as Document;
    expect(metaBuildSha(doc)).toBe(sha256);
  });
});
