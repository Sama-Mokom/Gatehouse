import { readBuildIdentity, type BuildIdentity } from './version.js';

export interface RuntimeConfig {
  readonly port: number;
  readonly databaseUrl: string;
  readonly identity: BuildIdentity;
}

export function readRuntimeConfig(source: NodeJS.ProcessEnv = process.env): RuntimeConfig {
  const rawPort = source.PORT?.trim() || '8000';
  const port = Number.parseInt(rawPort, 10);
  if (!/^[0-9]+$/.test(rawPort) || !Number.isInteger(port) || port < 1 || port > 65_535) {
    throw new Error(`PORT must be an integer between 1 and 65535, got ${JSON.stringify(rawPort)}`);
  }

  const databaseUrl = source.DATABASE_URL?.trim();
  if (!databaseUrl) {
    throw new Error('DATABASE_URL is required');
  }

  return { port, databaseUrl, identity: readBuildIdentity(source) };
}
