import { describe, expect, it } from 'vitest';

import { UNKNOWN_BUILD_SHA, UNKNOWN_BUILD_TIME, readBuildIdentity } from '../src/version.js';

const SHA = '0123456789abcdef0123456789abcdef01234567';

describe('readBuildIdentity', () => {
  it('reads a valid baked identity', () => {
    expect(
      readBuildIdentity({
        APP_BUILD_SHA: SHA,
        APP_BUILD_TIME: '2026-01-01T00:00:00Z',
      }),
    ).toEqual({ sha: SHA, time: '2026-01-01T00:00:00.000Z' });
  });

  it('accepts a 64-character SHA-256 commit', () => {
    const sha256 = 'a'.repeat(64);
    expect(readBuildIdentity({ APP_BUILD_SHA: sha256 })).toEqual({
      sha: sha256,
      time: UNKNOWN_BUILD_TIME,
    });
  });

  it('falls back to the explicit unknown identity', () => {
    expect(readBuildIdentity({})).toEqual({
      sha: UNKNOWN_BUILD_SHA,
      time: UNKNOWN_BUILD_TIME,
    });
  });

  it.each([
    ['short', '0123'],
    ['uppercase', SHA.toUpperCase()],
    ['non-hex', 'z'.repeat(40)],
    ['internal whitespace', `${SHA.slice(0, 20)} ${SHA.slice(20)}`],
  ])('rejects a %s sha', (_label, value) => {
    expect(() => readBuildIdentity({ APP_BUILD_SHA: value })).toThrow(/APP_BUILD_SHA/);
  });

  it('rejects an unparsable build time', () => {
    expect(() =>
      readBuildIdentity({ APP_BUILD_SHA: SHA, APP_BUILD_TIME: 'yesterday' }),
    ).toThrow(/APP_BUILD_TIME/);
  });

  it('normalises an offset timestamp to UTC', () => {
    expect(
      readBuildIdentity({ APP_BUILD_SHA: SHA, APP_BUILD_TIME: '2026-01-01T02:00:00+02:00' })
        .time,
    ).toBe('2026-01-01T00:00:00.000Z');
  });
});
