// The app has to work both at an origin root and under a path prefix, because
// the deployment that exists is a shared host serving it at /safety/ (see
// deploy/nginx/safety-subpath.conf). Everything index.html asks for is
// relative, so the one thing that can break is a URL built from a string: a
// hardcoded "/api/v1" resolves against the ORIGIN, hits the outer site's 404,
// and leaves a blank map in front of a healthy API. That is a silent failure --
// the page renders fine -- so it is pinned here.
//
// Run with `node --test tests/js/`; CI runs the same command.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const app = readFileSync(new URL("../../web/app.js", import.meta.url), "utf8");
const sw = readFileSync(new URL("../../web/sw.js", import.meta.url), "utf8");

/** The text of `function basePath(url) { ... }` as `src` declares it. */
function declaration(src, name) {
  const match = src.match(new RegExp(`function ${name}\\(url\\) \\{[\\s\\S]*?\\n\\}`));
  assert.ok(match, `${name}() not found`);
  return match[0];
}

const appCopy = declaration(app, "basePath");
const swCopy = declaration(sw, "basePath");

test("app.js and sw.js derive the base path identically", () => {
  // A service worker cannot import the page's scripts, so this logic is
  // duplicated by necessity. Drift means the worker caching or refusing a
  // different set of URLs than the page requests.
  assert.equal(swCopy, appCopy);
});

const basePath = new Function(`return ${appCopy}`)();

test("basePath is empty at the origin root", () => {
  assert.equal(basePath("http://host/app.js"), "");
  assert.equal(basePath("http://host/"), "");
  assert.equal(basePath("http://host/index.html"), "");
  // The page opened with the app's query-string state on it.
  assert.equal(basePath("http://host/?city=phl&window=now"), "");
});

test("basePath keeps a path prefix, without a trailing slash", () => {
  assert.equal(basePath("http://host/safety/app.js"), "/safety");
  assert.equal(basePath("http://host/safety/"), "/safety");
  assert.equal(basePath("http://host/safety/index.html"), "/safety");
  assert.equal(basePath("http://host/safety/?city=chi"), "/safety");
  assert.equal(basePath("https://host:8000/a/b/sw.js"), "/a/b");
});

test("every API URL the page builds carries the base path", () => {
  assert.match(app, /const API = `\$\{BASE\}\/api\/v1`;/);
  // The bug this file exists for.
  assert.doesNotMatch(app, /const API = ["']\/api\/v1["']/);
  // Nothing fetches a root-absolute API path directly around it.
  assert.doesNotMatch(app, /fetch\(\s*["']\/api\//);
});

test("the worker's path tests are relative to where the app is served", () => {
  // "/api/" does not match "/safety/api/v1/cells", so without BASE the worker
  // would store data responses in the app shell and replay them when offline.
  assert.match(sw, /path\.startsWith\(`\$\{BASE\}\/api\/`\)/);
  assert.doesNotMatch(sw, /startsWith\(["']\/api\//);
  assert.doesNotMatch(sw, /path === ["']\/openapi\.json["']/);
  assert.doesNotMatch(sw, /path === ["']\/docs["']/);
});

test("the shell and its navigation fallback stay relative", () => {
  // Resolved against the worker's own URL, so they follow the prefix already.
  // An absolute entry here would cache the outer site's page as this app's.
  const shell = sw.match(/const SHELL = \[([\s\S]*?)\];/);
  assert.ok(shell, "SHELL not found in web/sw.js");
  const entries = [...shell[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]);
  assert.ok(entries.length > 0, "SHELL is empty");
  for (const entry of entries) {
    assert.ok(entry.startsWith("./"), `SHELL entry is not relative: ${entry}`);
  }
  assert.match(sw, /cache\.match\("\.\/"\)/);
});
