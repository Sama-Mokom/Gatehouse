import { pathToFileURL } from 'node:url';

/**
 * True when the module was started with `node dist/<file>.js` rather than
 * imported by a test or another module. Used to keep entry points testable.
 */
export function isDirectRun(moduleUrl: string, argv: string[] = process.argv): boolean {
  const entry = argv[1];
  return entry !== undefined && moduleUrl === pathToFileURL(entry).href;
}
