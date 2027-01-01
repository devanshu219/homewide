// Connects the pages that play something with the Homewide app on this Mac.
const api = globalThis.browser ?? globalThis.chrome;
const address = 'ws://127.0.0.1:47831';
const ports = new Map(); // "tab.frame" -> { port, state }
let socket, retry, code;
let ready = false; // Homewide has proved who it is, and so has this add-on.

function send(message) {
  if (ready && socket?.readyState === WebSocket.OPEN) socket.send(typeof message === 'string' ? message : JSON.stringify(message));
}

/** Shows that this side knows the pairing code, without sending it. */
async function proof(side, challenge) {
  const bytes = (text) => new TextEncoder().encode(text);
  const key = await crypto.subtle.importKey('raw', bytes(code), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.sign('HMAC', key, bytes(`${side}|${challenge}`)))));
}

function open() {
  if (socket || !ports.size || !code) return;
  const next = new WebSocket(address);
  socket = next;
  const nonce = crypto.randomUUID();
  let isHomewide = false;
  next.onopen = () => next.send(JSON.stringify({ type: 'hello', id: '', nonce }));
  next.onmessage = async ({ data }) => {
    if (socket !== next) return;
    const message = JSON.parse(data);
    if (ready) return ports.get(message.id)?.port.postMessage(message);
    // Any program could answer at this address while Homewide is closed.
    if (message.type === 'prove') {
      const challenge = `${nonce}|${message.nonce}`;
      if (message.proof !== await proof('homewide', challenge)) return next.close();
      isHomewide = true;
      next.send(JSON.stringify({ type: 'proof', id: '', proof: await proof('add-on', challenge) }));
    } else if (message.type === 'ready' && isHomewide) {
      ready = true;
      for (const [id, entry] of ports) if (entry.state) announce(id, entry);
    } else next.close();
  };
  next.onclose = () => {
    if (socket === next) { socket = undefined; ready = false; }
    // Homewide quit: every tab must be heard through the browser again.
    for (const { port } of ports.values()) port.postMessage({ type: 'release' });
    clearTimeout(retry);
    retry = setTimeout(open, 5000);
  };
}

async function announce(id, entry) {
  const tab = await api.tabs.get(entry.port.sender.tab.id).catch(() => undefined);
  if (!tab || !ports.has(id)) return;
  let site = '';
  try { site = new URL(tab.url).hostname.replace(/^www\./, ''); } catch {}
  send({ ...entry.state, id, title: tab.title ?? '', site, tab: tab.id });
}

// Pages must not read the code. Not every browser has this call.
api.storage.local.setAccessLevel?.({ accessLevel: 'TRUSTED_CONTEXTS' });
api.storage.local.get('code').then((stored) => { code = stored.code; open(); });
api.storage.onChanged.addListener((changes) => {
  if (!changes.code) return;
  code = changes.code.newValue;
  if (socket) socket.close(); else open();
});
api.runtime.onInstalled.addListener(async () => { if (!(await api.storage.local.get('code')).code) api.runtime.openOptionsPage(); });
api.action.onClicked.addListener(() => api.runtime.openOptionsPage());

// Browsers stop an add-on that is quiet for 30 seconds, and every tab would lose its speakers.
setInterval(() => send({ type: 'ping', id: '' }), 20000);

api.runtime.onConnect.addListener((port) => {
  if (port.name !== 'media' || !port.sender?.tab) return;
  const id = `${port.sender.tab.id}.${port.sender.frameId ?? 0}`;
  const entry = { port, state: undefined };
  ports.set(id, entry);
  port.onMessage.addListener((message) => {
    if (message.type === 'sound' || message.type === 'refused') return send({ ...message, id });
    entry.state = message.type === 'gone' ? undefined : message;
    if (entry.state) { open(); announce(id, entry); } else send({ type: 'gone', id });
  });
  port.onDisconnect.addListener(() => { if (ports.get(id) === entry) ports.delete(id); send({ type: 'gone', id }); });
  open();
});

api.tabs.onUpdated.addListener((tabId, change) => {
  if (!change.title) return;
  for (const [id, entry] of ports) if (entry.state && entry.port.sender.tab.id === tabId) announce(id, entry);
});
