import { defineConfig, devices } from '@playwright/test';

// Hidden judge suite. Run one task at a time by path, e.g.
//   BASE_URL=http://127.0.0.1:4500 npx playwright test a-booking/
// BASE_URL is required; nothing else is fetched from the network.
if (!process.env.BASE_URL) {
  throw new Error('Set BASE_URL to the running contender site, e.g. BASE_URL=http://127.0.0.1:4500');
}

export default defineConfig({
  testDir: '.',
  testMatch: '**/hidden.spec.ts',
  fullyParallel: true,
  forbidOnly: true,
  retries: 0,
  workers: process.env.JUDGE_WORKERS ? Number(process.env.JUDGE_WORKERS) : 4,
  timeout: 30_000,
  expect: { timeout: 5_000 },
  reporter: [['list'], ['json', { outputFile: process.env.JUDGE_JSON || 'last-run.json' }]],
  use: {
    baseURL: process.env.BASE_URL,
    actionTimeout: 5_000,
    navigationTimeout: 10_000,
    trace: 'off',
    viewport: { width: 1280, height: 900 },
  },
  projects: [
    { name: 'webkit', use: { ...devices['Desktop Safari'], viewport: { width: 1280, height: 900 } } },
    { name: 'chromium', use: { ...devices['Desktop Chrome'], viewport: { width: 1280, height: 900 } } },
    { name: 'firefox', use: { ...devices['Desktop Firefox'], viewport: { width: 1280, height: 900 } } },
  ],
});
