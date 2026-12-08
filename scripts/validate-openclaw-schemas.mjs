#!/usr/bin/env node
/**
 * Schema-conformance harness validating HQ's OpenClaw RPC parameter builders directly against the
 * installed OpenClaw 2026.10.2 runtime's compiled TypeBox/AJV `validate*Params` exports.
 *
 * Parses the ES module `export { validateFooParams as alias }` map in OpenClaw dist chunks so it
 * resolves every minified AJV validator cleanly without hardcoding chunk hashes.
 */
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const DIST = process.env.OPENCLAW_DIST || "/Users/me/.bun/install/global/node_modules/openclaw/dist";

if (!fs.existsSync(DIST)) {
  console.error(`OpenClaw dist not found at ${DIST}`);
  process.exit(1);
}

const files = fs.readdirSync(DIST).filter((f) => f.endsWith(".mjs"));
const candidateFiles = files.filter((f) =>
  /^(src-|sessions-|session-placement-validators-|approval-result-validators-)/.test(f)
);

const validators = new Map();
const exportAliasRe = /\b(validate[A-Za-z0-9_]+)\s+as\s+([A-Za-z0-9_$]+)/g;

for (const file of candidateFiles) {
  const fullPath = path.join(DIST, file);
  const src = fs.readFileSync(fullPath, "utf8");
  const aliases = [];
  let m;
  while ((m = exportAliasRe.exec(src)) !== null) {
    aliases.push([m[1], m[2]]);
  }
  if (aliases.length === 0) continue;
  try {
    const mod = await import(pathToFileURL(fullPath).href);
    for (const [origName, exportAlias] of aliases) {
      if (typeof mod[exportAlias] === "function") {
        validators.set(origName, mod[exportAlias]);
      }
    }
  } catch (err) {
    console.warn(`WARN: skipped ${file}: ${err.message}`);
  }
}

const goldenPath = process.argv[2];
const cases = goldenPath
  ? JSON.parse(fs.readFileSync(goldenPath, "utf8"))
  : [
      { validator: "validateWizardStartParams", expectValid: true, params: { flow: "setup" } },
      { validator: "validateWizardNextParams", expectValid: true, params: { sessionId: "wiz-1" } },
      { validator: "validateWizardCancelParams", expectValid: true, params: { sessionId: "wiz-1", closeInput: true } },
      { validator: "validateConfigPatchParams", expectValid: true, params: { raw: "{}", baseHash: "h1", note: "update", replacePaths: ["a.b"] } },
      { validator: "validateConfigSetParams", expectValid: true, params: { raw: "{}", baseHash: "h1" } },
      // Negative check: unknown key must be rejected by closedObject
      { validator: "validateWizardCancelParams", expectValid: false, params: { sessionId: "wiz-1", bogusKey: true } },
    ];

let checked = 0;
let skipped = 0;
let failed = 0;

for (const c of cases) {
  const fn = validators.get(c.validator);
  if (!fn) {
    skipped += 1;
    console.log(`SKIP (validator not found): ${c.validator}`);
    continue;
  }
  const ok = Boolean(fn(c.params));
  checked += 1;
  if (ok !== c.expectValid) {
    failed += 1;
    console.error(`FAIL ${c.validator}: expected ${c.expectValid}, got ${ok}`, { params: c.params, errors: fn.errors });
  } else {
    console.log(`PASS ${c.validator} (expectValid=${c.expectValid})`);
  }
}

console.log(`Schema conformance: ${checked} checked, ${skipped} skipped, ${failed} failed (loaded ${validators.size} validators)`);
if (failed > 0 || checked === 0) process.exit(1);
