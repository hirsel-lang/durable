import { defineConfig } from '@playwright/test';

// ci/auth-interop.sh sets these. INTEROP_CHROME names a local Chrome for Testing;
// without it the job uses the Chromium that @playwright/test pins.
const chrome = process.env.INTEROP_CHROME;

export default defineConfig({
  testDir: '.',
  testMatch: 'interop.spec.mjs',
  workers: 1,
  retries: 0,
  forbidOnly: true,
  timeout: 60_000,
  reporter: [['list'], ['json', { outputFile: process.env.INTEROP_REPORT }]],
  use: {
    browserName: 'chromium',
    channel: chrome ? undefined : 'chromium',
    launchOptions: {
      executablePath: chrome || undefined,
      // The app and both dex instances serve leaves from throwaway CAs; trust
      // exactly their keys rather than all certificates.
      args: [`--ignore-certificate-errors-spki-list=${process.env.INTEROP_SPKI}`],
    },
  },
});
