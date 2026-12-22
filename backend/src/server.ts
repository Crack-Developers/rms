import { buildApp } from './app.js';

async function main() {
  const server = await buildApp();
  const { app, config, shutdown } = server;

  await app.listen({ port: config.PORT, host: config.HOST });
  app.log.info(`LAN endpoint http://${config.lanIp ?? '127.0.0.1'}:${config.PORT}`);

  const handleSignal = async (signal: string) => {
    app.log.info({ signal }, 'shutting down CampBee RMS backend');
    await shutdown();
    process.exit(0);
  };

  process.on('SIGINT', () => void handleSignal('SIGINT'));
  process.on('SIGTERM', () => void handleSignal('SIGTERM'));
}

main().catch((err) => {
  console.error('Failed to start CampBee RMS backend:', err);
  process.exit(1);
});
