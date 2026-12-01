// Installs Playwright and its browsers for `zig build test-web`.
//
//   node test/web/setup.mjs [--with-deps] [chromium] [firefox] [webkit]
//
// Everything goes into `.tools/web-test/` (ignored by git): the npm package
// (the exact version in package.json and package-lock.json) and the browsers
// (PLAYWRIGHT_BROWSERS_PATH). Nothing is installed globally. A second run
// with the same lock file and engines does nothing. `--with-deps` also
// installs the system libraries that the browsers need (Linux, needs sudo).
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { cpSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "../..");
export const toolDir = path.join(root, ".tools", "web-test");
export const browsersDir = path.join(toolDir, "browsers");

const args = process.argv.slice(2);
const withDeps = args.includes("--with-deps");
const engines = args.filter((a) => !a.startsWith("--"));
if (engines.length === 0) engines.push("chromium", "firefox", "webkit");

function run(command, commandArgs, options = {}) {
  const result = spawnSync(command, commandArgs, {
    stdio: "inherit",
    cwd: toolDir,
    env: { ...process.env, PLAYWRIGHT_BROWSERS_PATH: browsersDir },
    shell: process.platform === "win32",
    ...options,
  });
  if (result.status !== 0) {
    console.error(`setup: "${command} ${commandArgs.join(" ")}" failed`);
    process.exit(result.status ?? 1);
  }
}

mkdirSync(toolDir, { recursive: true });
cpSync(path.join(here, "package.json"), path.join(toolDir, "package.json"));
const lock = path.join(here, "package-lock.json");
if (existsSync(lock)) cpSync(lock, path.join(toolDir, "package-lock.json"));

const stamp = createHash("sha256")
  .update(readFileSync(path.join(here, "package.json")))
  .update(existsSync(lock) ? readFileSync(lock) : "")
  .update(engines.join(","))
  .digest("hex");
const playwrightBin = path.join(toolDir, "node_modules", ".bin", "playwright");
const marker = path.join(toolDir, ".ready");
if (existsSync(marker) && readFileSync(marker, "utf8") === stamp && existsSync(path.join(toolDir, "node_modules", "playwright"))) {
  // the system libraries are not in the cache of .tools: a fresh machine needs them each time
  if (withDeps) run(playwrightBin, ["install-deps", ...engines]);
  console.log("setup: Playwright is installed in .tools/web-test");
  process.exit(0);
}

if (existsSync(lock)) {
  run("npm", ["ci", "--no-audit", "--no-fund"]);
} else {
  run("npm", ["install", "--no-audit", "--no-fund"]);
  // keep the lock file: it pins the whole tree
  cpSync(path.join(toolDir, "package-lock.json"), lock);
  console.log("setup: wrote test/web/package-lock.json; commit it");
}
run(playwrightBin, ["install", ...(withDeps ? ["--with-deps"] : []), ...engines]);
writeFileSync(marker, stamp);
console.log("setup: done");
