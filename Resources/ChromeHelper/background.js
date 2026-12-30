// DeckMini detects this profile using the extension's local storage directory.
// Leave only the installation marker on disk, including when upgrading from 1.1.
chrome.runtime.onInstalled.addListener(async () => {
  await chrome.storage.local.set({ installed: true });
  await chrome.storage.local.remove(["hidden", "usedAt"]);
});

// Remember Dock/manual restores across worker suspensions, within this session.
chrome.windows.onFocusChanged.addListener(async (id) => {
  if (id === chrome.windows.WINDOW_ID_NONE) return;
  const at = Date.now();
  const { hidden } = await chrome.storage.session.get("hidden");
  if (!hidden?.length) return;
  const w = await chrome.windows.get(id).catch(() => null);
  if (w && w.state !== "minimized") await chrome.storage.session.set({ usedAt: at });
});
