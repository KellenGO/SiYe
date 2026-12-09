import { spawnSync } from 'node:child_process'
import { readdirSync } from 'node:fs'
import { resolve } from 'node:path'

const testDirectory = resolve('.test-dist', 'tests')
// TypeScript leaves output from deleted tests in place.
const testFiles = readdirSync('tests', { withFileTypes: true })
  .filter((entry) => entry.isFile() && entry.name.endsWith('.test.ts'))
  .map((entry) => resolve(testDirectory, entry.name.replace(/\.ts$/, '.js')))
  .sort()

if (testFiles.length === 0) {
  throw new Error('No test sources found in tests')
}

const result = spawnSync(process.execPath, ['--test', ...testFiles], {
  stdio: 'inherit',
})

if (result.error) {
  throw result.error
}

process.exit(result.status ?? 1)
