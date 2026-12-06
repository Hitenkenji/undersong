document.getElementById("toggle").addEventListener("click", async () => {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  if (tab) await browser.tabs.sendMessage(tab.id, { type: "toggle" }).catch(() => {});
  window.close();
});
