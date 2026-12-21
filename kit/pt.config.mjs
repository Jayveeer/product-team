// Installed by /product-team in tests/e2e/pt/. The site must already be running at
// PT_BASE_URL. Kept apart from the project's own test setup: its runners do not
// pick up *.pt.mjs files, and plain JavaScript stays out of its type check.
import os from 'node:os';
import path from 'node:path';
import { defineConfig, devices } from '@playwright/test';
export default defineConfig({
  testDir: '.',
  testMatch: ['**/*.pt.mjs', '**/*.{pt,spec,test}.{js,ts}'],
  // Outside the project, so a test run never leaves files to commit.
  outputDir: path.join(os.tmpdir(), 'pt-results', process.cwd().replace(/\W+/g, '-')),
  timeout: 30_000,
  expect: { timeout: 7_000 },
  workers: 4,
  use: { actionTimeout: 10_000, baseURL: process.env.PT_BASE_URL || 'http://localhost:3000' },
  projects: [
    { name: 'webkit', use: { ...devices['Desktop Safari'] } },
    { name: 'chromium', use: { ...devices['Desktop Chrome'] } },
    { name: 'firefox', use: { ...devices['Desktop Firefox'] } },
  ],
});
