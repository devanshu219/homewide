// Connects the pages that play something with the Homewide app on this Mac.
const api = globalThis.browser ?? globalThis.chrome;
const address = 'ws://127.0.0.1:47831';
const ports = new Map(); // "tab.frame" -> { port, state }
let socket, retry;

function send(message) {
  if (socket?.readyState === WebSocket.OPEN) socket.send(typeof message === 'string' ? message : JSON.stringify(message));
}

function open() {
  if (socket || !ports.size) return;
  const next = new WebSocket(address);
  socket = next;
  next.onopen = () => { for (const [id, entry] of ports) if (entry.state) announce(id, entry); };
  next.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    ports.get(message.id)?.port.postMessage(message);
  };
  next.onclose = () => {
    if (socket === next) socket = undefined;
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
