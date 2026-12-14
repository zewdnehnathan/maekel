/**
 * Single-process demo/QA boot for Render free tier.
 * Imports every service into one Node process (one V8 heap, many ports).
 */
async function main(): Promise<void> {
  await import('@maekel/shared');

  if (process.env.PORT) {
    process.env.GATEWAY_PORT = process.env.PORT;
  }

  // Existing QA deployments may predate the explicit OTP-mode setting.
  // The production Identity service still requires Twilio and a production secret.
  if (process.env.MAEKEL_ENV !== 'production') {
    process.env.AUTH_OTP_MODE ??= 'mock';
    if (process.env.AUTH_OTP_MODE === 'mock' &&
        (!process.env.MOCK_OTP_CODE || process.env.MOCK_OTP_CODE === '828694')) {
      process.env.MOCK_OTP_CODE = '555555';
    }
  }

  console.log(
    `Maekel single-process demo starting (gateway ${process.env.GATEWAY_PORT ?? 8080})`,
  );

  // Start domain services before the gateway proxy.
  await import('../apps/identity-service/src/main.ts');
  await import('../apps/market-service/src/main.ts');
  await import('../apps/food-service/src/main.ts');
  await import('../apps/ride-service/src/main.ts');
  await import('../apps/chat-service/src/main.ts');
  await import('../apps/games-service/src/main.ts');
  await import('../apps/events-service/src/main.ts');
  await import('../apps/gateway/src/main.ts');
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
