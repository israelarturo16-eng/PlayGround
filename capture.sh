#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the project}"
CAPTURE_DIR="$(/usr/bin/realpath -m "$CAPTURE_DIR")"
case "$CAPTURE_DIR/" in
  "$PROJECT_DIR/"*) echo 'CAPTURE_DIR must be outside the project source.' >&2; exit 1 ;;
esac

/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node --input-type=module - "$CAPTURE_URL" "$CAPTURE_DIR" "$PROJECT_DIR" <<'CAPTURE'
import { createRequire } from 'node:module'
import { mkdirSync, readFileSync } from 'node:fs'
import { join, resolve, sep } from 'node:path'

const [url, outputArg, projectArg] = process.argv.slice(2)
let parsed
try { parsed = new URL(url) } catch { console.error('CAPTURE_URL must be an absolute HTTP(S) URL.'); process.exit(1) }
if (!['http:', 'https:'].includes(parsed.protocol)) { console.error('CAPTURE_URL must use HTTP or HTTPS.'); process.exit(1) }
const output = resolve(outputArg), project = resolve(projectArg)
if (output === project || output.startsWith(project + sep)) { console.error('Capture output must stay outside the project.'); process.exit(1) }
mkdirSync(output, { recursive: true })

const runtime = join(process.env.HOME || '', '.local/share/omgithub-playwright')
let chromium, launchOptions
try {
  const require = createRequire(join(runtime, 'package.json'))
  chromium = require('playwright').chromium
  const configPath = join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json')
  const config = JSON.parse(readFileSync(configPath, 'utf8'))
  launchOptions = config.browser.launchOptions
  if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim()
} catch (error) {
  console.error(`Browser runtime is unavailable: ${error.message}`)
  process.exit(75)
}

let browser
let exitCode = 0
const temporary = error => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 })
try {
  try { browser = await chromium.launch({ ...launchOptions, timeout: 30000 }) }
  catch (error) { throw temporary(error) }
  for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
    let page
    try { page = await browser.newPage({ viewport: { width, height } }) }
    catch (error) { throw temporary(error) }
    page.setDefaultTimeout(30000)
    const defects = []
    page.on('pageerror', error => defects.push(`JavaScript error: ${error.message}`))
    page.on('response', response => {
      if (response.status() >= 400 && new URL(response.url()).origin === parsed.origin)
        defects.push(`HTTP ${response.status()} loading ${response.url()}`)
    })
    let response
    try { response = await page.goto(url, { waitUntil: 'load', timeout: 45000 }) }
    catch (error) { await page.close().catch(() => {}); throw temporary(error) }
    if (!response?.ok()) {
      const status = response?.status()
      await page.close().catch(() => {})
      throw Object.assign(new Error(`HTTP ${status ?? 'no response'} opening ${url}`), {
        exitCode: !status || [408, 429, 500, 502, 503, 504].includes(status) ? 75 : 1
      })
    }
    try {
      await page.locator('[data-capture-ready="true"]').waitFor({ state: 'visible', timeout: 15000 })
      await page.locator('.world-card').waitFor({ state: 'visible', timeout: 10000 })
      await page.waitForFunction(() => document.fonts.status === 'loaded' && document.body.innerText.trim().length > 80, null, { timeout: 10000 })
      await page.waitForTimeout(400)
    } catch (error) {
      await page.close().catch(() => {})
      throw new Error(`Rendered-content check failed at ${name}: ${error.message}`)
    }
    if (defects.length) {
      await page.close().catch(() => {})
      throw new Error(`Page rendering defect at ${name}: ${defects.join('; ')}`)
    }
    try { await page.screenshot({ path: join(output, `final-${name}.png`), type: 'png', timeout: 30000 }) }
    catch (error) {
      await page.close().catch(() => {})
      if (error.name === 'TimeoutError' || !browser.isConnected()) throw temporary(error)
      throw error
    }
    await page.close()
    console.log(`Saved ${name} screenshot (${width}×${height}) from ${url}`)
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await browser.close() }
    catch (error) { console.error(`Browser close failed: ${error.message}`); exitCode ||= 75 }
  }
}
process.exitCode = exitCode
CAPTURE
