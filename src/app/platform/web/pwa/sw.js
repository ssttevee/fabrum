// sw.js: the service worker of a fabrum web app (a template).
//
// `zig build web` fills in the version and the file list (build/web_pack.zig).
// Every URL is relative to the worker's scope, so the app works under any
// path prefix. The worker caches the app files when it installs, and then
// serves them from the cache, so the app starts offline.
//
// A new build has new file contents, so a new version. Its worker installs a
// new cache, takes control at once (`skipWaiting`, `clients.claim`) and
// deletes the old caches of this scope. A page that is open keeps what it
// loaded; the next load uses the new files. The app loads all of its files at
// the start, so a page does not mix two versions.

const VERSION = "__VERSION__";
const FILES = [__FILES__];

const scope = new URL(self.registration.scope);
// the cache names of one scope share a prefix, so an update deletes only its own
const PREFIX = `fabrum:${scope.pathname}:`;
const CACHE = PREFIX + VERSION;

self.addEventListener("install", (event) => {
  event.waitUntil(
    (async () => {
      const cache = await caches.open(CACHE);
      // `reload` skips the browser's HTTP cache: the cache gets the files of this build
      await cache.addAll(FILES.map((file) => new Request(new URL(file, scope), { cache: "reload" })));
      await self.skipWaiting();
    })(),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    (async () => {
      for (const name of await caches.keys()) {
        if (name.startsWith(PREFIX) && name !== CACHE) await caches.delete(name);
      }
      await self.clients.claim();
    })(),
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;
  const url = new URL(request.url);
  if (url.origin !== scope.origin || !url.pathname.startsWith(scope.pathname)) return;
  event.respondWith(respond(request));
});

async function respond(request) {
  const cache = await caches.open(CACHE);
  // the query string does not change a file; the page URL of the app may carry one
  const hit = await cache.match(request, { ignoreSearch: true });
  if (hit) return hit;
  try {
    return await fetch(request);
  } catch (error) {
    // offline, and not in the cache: a page load gets the app, anything else fails
    if (request.mode === "navigate") {
      const shell = await cache.match(new URL("./", scope));
      if (shell) return shell;
    }
    throw error;
  }
}
