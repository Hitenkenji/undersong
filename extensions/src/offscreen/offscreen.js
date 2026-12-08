// Chrome only: hears the tab the listener started listening to (chrome.tabCapture), keeps it
// playing out loud, and sends short clips of it to that tab's overlay to be written out.
let session = null;

async function start({ streamId, tabId, mode }) {
  stop();
  const stream = await navigator.mediaDevices.getUserMedia({
    audio: { mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: streamId } },
    video: false,
  });
  const ctx = new AudioContext();
  const source = ctx.createMediaStreamSource(stream);
  // Capturing a tab mutes it: play it on so the listener still hears it.
  source.connect(ctx.destination);
  const talk = mode === "talk";
  const clipper = new AudioClips.Clipper({
    seconds: talk ? 6 : 8,
    leadIn: talk ? 1.5 : 0,
    onClip: (clip) => {
      ext.runtime.sendMessage({
        type: "offscreen.clip",
        tabId,
        b64: AudioClips.base64(clip.wav),
        leadIn: clip.leadIn,
        seconds: clip.seconds,
        endWall: clip.endWall,
        level: clip.level,
      }).catch(() => {});
    },
  });
  const tap = AudioClips.tapNode(ctx, source, clipper);
  for (const track of stream.getAudioTracks()) track.addEventListener("ended", () => ext.runtime.sendMessage({ type: "offscreen.ended" }).catch(() => {}));
  session = { stream, ctx, tap };
}

function stop() {
  if (!session) return;
  session.tap.stop();
  for (const t of session.stream.getTracks()) t.stop();
  session.ctx.close().catch(() => {});
  session = null;
}

ext.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.target !== "offscreen") return false;
  if (msg.type === "start") start(msg).then(() => sendResponse({ ok: true }), (e) => sendResponse({ error: String(e?.message || e) }));
  else { stop(); sendResponse({ ok: true }); }
  return true;
});
