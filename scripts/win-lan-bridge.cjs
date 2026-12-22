// Transparent TCP bridge (HTTP + Socket.IO WebSockets) from Windows LAN interfaces (:3001) to WSL2 backend (127.0.0.1:3001)
const net = require('node:net');

const LISTEN_HOST = '0.0.0.0';
const LISTEN_PORT = 3001;
const TARGET_HOST = '127.0.0.1';
const TARGET_PORT = 3101;

const server = net.createServer((clientSocket) => {
  const upstream = net.connect(TARGET_PORT, TARGET_HOST);
  clientSocket.pipe(upstream);
  upstream.pipe(clientSocket);

  const cleanup = () => {
    if (!clientSocket.destroyed) clientSocket.destroy();
    if (!upstream.destroyed) upstream.destroy();
  };
  clientSocket.on('error', cleanup);
  upstream.on('error', cleanup);
});

server.on('error', (err) => {
  console.error('[win-lan-bridge] error:', err.message);
  process.exit(1);
});

server.listen(LISTEN_PORT, LISTEN_HOST, () => {
  console.log(`[win-lan-bridge] forwarding ${LISTEN_HOST}:${LISTEN_PORT} -> ${TARGET_HOST}:${TARGET_PORT}`);
});
