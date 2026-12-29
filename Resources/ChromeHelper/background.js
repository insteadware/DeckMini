// DeckMini looks for this extension's storage folder to know it is installed in a profile.
chrome.runtime.onInstalled.addListener(() => chrome.storage.local.set({ installed: true }));

// Notice when windows are used again without DeckMini (e.g. from the Dock).
chrome.windows.onFocusChanged.addListener(async (id) => {
  if (id === chrome.windows.WINDOW_ID_NONE) return;
  const at = Date.now();
  const w = await chrome.windows.get(id).catch(() => null);
  if (w && w.state !== "minimized") await chrome.storage.local.set({ usedAt: at });
});
