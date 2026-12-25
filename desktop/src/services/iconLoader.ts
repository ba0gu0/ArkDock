const MAX_CONCURRENT_ICONS = 4;
const ICON_LOAD_TIMEOUT_MS = 8000;

const loadedIconUrls = new Set<string>();
const failedIconUrls = new Set<string>();

interface QueuedIconTask {
  img: HTMLImageElement;
  url: string;
}

const pendingQueue: QueuedIconTask[] = [];
const queuedElements = new WeakSet<HTMLImageElement>();
const visibleElements = new WeakSet<HTMLImageElement>();
let activeLoads = 0;
let activeObserver: IntersectionObserver | null = null;

export function isIconLoaded(url: string): boolean {
  return loadedIconUrls.has(url);
}

export function isIconFailed(url: string): boolean {
  return failedIconUrls.has(url);
}

export function resetIconLoaderForTests(): void {
  loadedIconUrls.clear();
  failedIconUrls.clear();
  pendingQueue.length = 0;
  activeLoads = 0;
}

function dropStaleAndPickNext(): QueuedIconTask | null {
  for (let i = pendingQueue.length - 1; i >= 0; i--) {
    const item = pendingQueue[i];
    if (!item.img.isConnected || item.img.dataset.iconState === "done") {
      pendingQueue.splice(i, 1);
    }
  }
  if (pendingQueue.length === 0) return null;
  // Prioritize icons currently intersecting the viewport so fast scrolling never stalls behind offscreen rows
  const visibleIdx = pendingQueue.findIndex((item) => visibleElements.has(item.img));
  if (visibleIdx >= 0) {
    return pendingQueue.splice(visibleIdx, 1)[0];
  }
  return pendingQueue.shift() || null;
}

function pumpIconQueue(): void {
  while (activeLoads < MAX_CONCURRENT_ICONS) {
    const task = dropStaleAndPickNext();
    if (!task) break;
    const { img, url } = task;
    if (failedIconUrls.has(url)) {
      img.remove();
      continue;
    }
    if (loadedIconUrls.has(url)) {
      img.src = url;
      img.classList.add("loaded");
      img.dataset.iconState = "done";
      continue;
    }

    activeLoads += 1;
    let settled = false;
    const finish = (ok: boolean) => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timer);
      activeLoads = Math.max(0, activeLoads - 1);
      img.dataset.iconState = "done";
      if (ok) {
        loadedIconUrls.add(url);
        if (img.isConnected) img.classList.add("loaded");
      } else {
        failedIconUrls.add(url);
        if (img.isConnected) img.remove();
      }
      pumpIconQueue();
    };

    const timer = window.setTimeout(() => {
      // Abort hung remote connection without permanently blacklisting transient timeout?
      // Mark failed for this session so a blocked host doesn't repeatedly stall scrolling.
      img.src = "";
      finish(false);
    }, ICON_LOAD_TIMEOUT_MS);

    img.onload = () => finish(true);
    img.onerror = () => finish(false);
    img.src = url;
    if (img.complete && img.naturalWidth > 0) {
      finish(true);
    }
  }
}

function enqueueIcon(img: HTMLImageElement): void {
  const url = (img.dataset.iconSrc || "").trim();
  if (!url || img.dataset.iconState === "done") return;
  if (failedIconUrls.has(url)) {
    img.remove();
    return;
  }
  if (loadedIconUrls.has(url)) {
    img.src = url;
    img.classList.add("loaded");
    img.dataset.iconState = "done";
    return;
  }
  if (queuedElements.has(img)) return;
  queuedElements.add(img);
  pendingQueue.push({ img, url });
  pumpIconQueue();
}

export function observeDeferredIcons(container: Element | null, scrollRoot: Element | null = null): void {
  if (!container) return;
  const imgs = Array.from(container.querySelectorAll<HTMLImageElement>("img[data-icon-src]"));
  if (imgs.length === 0) return;

  if (typeof IntersectionObserver === "undefined") {
    imgs.forEach(enqueueIcon);
    return;
  }

  if (scrollRoot && activeObserver) {
    // Recreate observer only when container root changes; disconnecting clears old unmounted targets
    activeObserver.disconnect();
    activeObserver = null;
  }

  const observer = new IntersectionObserver(
    (entries, obs) => {
      for (const entry of entries) {
        const img = entry.target as HTMLImageElement;
        if (entry.isIntersecting) {
          visibleElements.add(img);
          obs.unobserve(img);
          enqueueIcon(img);
        }
      }
    },
    {
      root: scrollRoot,
      rootMargin: "220px 0px",
      threshold: 0.01,
    }
  );

  if (scrollRoot) {
    activeObserver = observer;
  }

  for (const img of imgs) {
    const url = (img.dataset.iconSrc || "").trim();
    if (!url || img.dataset.iconState === "done") continue;
    if (failedIconUrls.has(url)) {
      img.remove();
      continue;
    }
    if (loadedIconUrls.has(url)) {
      img.src = url;
      img.classList.add("loaded");
      img.dataset.iconState = "done";
      continue;
    }
    observer.observe(img);
  }
}
