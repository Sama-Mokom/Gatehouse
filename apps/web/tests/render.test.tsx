import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';

import { App } from '../src/App.js';
import { UNKNOWN_BUILD_SHA } from '../src/config.js';

describe('App', () => {
  it('renders the shell, form, and build identity', () => {
    const html = renderToStaticMarkup(<App />);

    expect(html).toContain('Gatehouse');
    expect(html).toContain('Build identity');
    expect(html).toContain('<label>Title');
    expect(html).toContain('<label>Body');
    expect(html).toContain('Add note');
    expect(html).toContain('Runtime config SHA');
    expect(html).toContain(UNKNOWN_BUILD_SHA);
  });

  it('renders an accessible empty/loading state', () => {
    const html = renderToStaticMarkup(<App />);
    expect(html).toContain('Loading notes');
    expect(html).not.toContain('role="alert"');
  });
});
