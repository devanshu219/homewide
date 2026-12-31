// Watches the audio and video of one page, does what Homewide asks, and, only while this tab has its own speakers,
// sends its sound to Homewide instead of playing it here.
(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  const known = new Set();
  const sources = new WeakMap();
  let port, context, capture, capturing = false, lastState = '';

  const isAudible = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0 && m.readyState > 2;
  const main = () => {
    const all = [...known].filter((m) => m.isConnected || !m.paused);
    return all.find(isAudible) ?? all.filter((m) => m.currentTime > 0).at(-1);
  };

  /** Why this sound cannot be taken over. Browsers hand over silence for these, and that cannot be undone without a reload. */
  function obstacle(media) {
    if (media.srcObject) return 'live';
    if (media.mediaKeys) return 'protected';
    const url = media.currentSrc;
    if (/^https?:/.test(url) && new URL(url).origin !== location.origin && !media.crossOrigin) return 'foreign';
  }

  function report() {
    const media = main();
    const state = media ? { type: 'state', playing: !media.paused && !media.ended, volume: media.volume, muted: media.muted, capturing } : { type: 'gone' };
    const text = JSON.stringify(state);
    if (text === lastState || (!media && !lastState)) return;
    lastState = text;
    connect().postMessage(state);
  }

  function connect() {
    if (port) return port;
    port = api.runtime.connect({ name: 'media' });
    port.onMessage.addListener(obey);
    port.onDisconnect.addListener(() => { port = undefined; lastState = ''; release(); });
    return port;
  }

  function adopt(media) {
    if (known.has(media)) return;
    known.add(media);
    for (const event of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied']) media.addEventListener(event, report);
    media.addEventListener('encrypted', check);
    media.addEventListener('loadeddata', check);
    if (capturing) { check(); if (capturing) route(media); }
  }

  /** The page moved on to something that cannot be taken over. */
  function check() {
    if (!capturing) return;
    const reason = [...known].filter((m) => m.isConnected || !m.paused).map(obstacle).find(Boolean);
    if (!reason) return;
    release();
    connect().postMessage({ type: 'refused', reason });
  }

  // Players such as Spotify's never add their element to the page, so elements are also found by their events.
  for (const event of ['play', 'playing']) {
    document.addEventListener(event, (e) => { if (e.target instanceof HTMLMediaElement) { adopt(e.target); report(); } }, true);
  }
  setInterval(() => { for (const media of document.querySelectorAll('audio, video')) adopt(media); report(); }, 2000);

  function route(media) {
    let source = sources.get(media);
    if (!source) {
      source = context.createMediaElementSource(media);
      sources.set(media, source);
    }
    source.disconnect();
    source.connect(capturing ? capture : context.destination);
  }

  async function takeOver() {
    if (capturing) return;
    const reason = [...known].filter((m) => m.isConnected || !m.paused).map(obstacle).find(Boolean);
    if (reason) return connect().postMessage({ type: 'refused', reason });
    context ??= new AudioContext({ latencyHint: 'interactive' });
    await Promise.race([context.resume(), new Promise((r) => setTimeout(r, 1000))]);
    // Without a click on the page the browser keeps the sound engine off, and the tab would go silent.
    if (context.state !== 'running') return connect().postMessage({ type: 'refused', reason: 'click' });
    if (!capture) {
      await context.audioWorklet.addModule(api.runtime.getURL('capture.js'));
      capture = new AudioWorkletNode(context, 'homewide-capture', { numberOfInputs: 1, numberOfOutputs: 0, channelCount: 2, channelCountMode: 'explicit' });
      capture.port.onmessage = ({ data }) => {
        if (!capturing) return;
        const bytes = new Uint8Array(data.buffer);
        let text = '';
        for (let i = 0; i < bytes.length; i += 4096) text += String.fromCharCode(...bytes.subarray(i, i + 4096));
        connect().postMessage({ type: 'sound', rate: context.sampleRate, data: btoa(text) });
      };
    }
    capturing = true;
    known.forEach(route);
    report();
  }

  /** The tab plays through the browser again. */
  function release() {
    if (!capturing) return;
    capturing = false;
    known.forEach(route);
    if (port) report();
  }

  function obey(message) {
    const media = main();
    switch (message.type) {
      case 'capture': takeOver().catch((e) => { release(); connect().postMessage({ type: 'refused', reason: String(e) }); }); break;
      case 'release': release(); break;
      case 'volume': if (media) { media.volume = message.value; media.muted = false; } break;
      case 'mute': if (media) media.muted = message.value; break;
      case 'playPause': if (media) media.paused ? media.play() : media.pause(); break;
      case 'back': if (media) media.currentTime = Math.max(0, media.currentTime - 10); break;
      case 'forward': if (media) media.currentTime += 10; break;
    }
  }
})();
