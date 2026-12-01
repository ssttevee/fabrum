// pwa.js: registers the service worker of a fabrum web app (a template).
//
//   import { registerServiceWorker } from "./pwa.js";
//   registerServiceWorker();
//
// The URL is relative to the page, so the app works under any path prefix.
// A browser without service workers, or a page that is not a secure context
// (`http://localhost` counts as secure), runs the app without them.

/** Registers `sw.js` next to the page. Returns the registration, or null. */
export async function registerServiceWorker(url = "./sw.js") {
  if (!("serviceWorker" in navigator)) return null;
  try {
    return await navigator.serviceWorker.register(url);
  } catch (error) {
    console.warn("fabrum: the service worker did not register:", error);
    return null;
  }
}
