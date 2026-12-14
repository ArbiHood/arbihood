/*
 * Arbihood shared configuration. Plain data, no DOM and no Node APIs, so the site, the Telegram bot
 * and the tools import the same file. Contract addresses live in deployment.json (written by
 * `npm run sync-deploy` after the Foundry deploy) and the pool universe in universe.json
 * (written by `npm run scan`).
 */
import deployment from './deployment.json' with { type: 'json' };
import preview from './preview.json' with { type: 'json' };

export const BRAND = {
  name: 'Arbihood',
  site: 'https://arbihood.com',
  tagline: 'Take from the rich pool. Give to the poor one.',
  x: 'https://x.com/RunArbihood',
  xHandle: 'RunArbihood',
  github: 'https://github.com/ArbiHood',
  telegramBot: 'https://t.me/arbihood_bot',
  footer: '© 2026 Robinhood Builders Camp',
} as const;

export const CHAIN = {
  id: 4663,
  hex: '0x1237',
  name: 'Robinhood Chain',
  // Public endpoints with browser CORS first. The official node has no CORS (fine for the bot).
  rpcs: [
    'https://4663.rpc.thirdweb.com',
    'https://robinhood.drpc.org',
    'https://rpc.mainnet.chain.robinhood.com',
  ],
  walletRpc: 'https://rpc.mainnet.chain.robinhood.com',
  explorer: 'https://robinhoodchain.blockscout.com',
  nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
  logsChunk: 1_000_000,
} as const;

/** The Arbihood deployer: owner of the engine and desk, and the protocol treasury. */
export const DEPLOYER = '0xe6bB9001289EeD35c766e9cC28228398Ac6E9C82';

export const UNI = {
  factory: '0x1f7d7550B1b028f7571E69A784071F0205FD2EfA',
  weth: '0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73',
  usdg: '0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168',
  wethUsdgPool: '0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca', // WETH/USDG 0.01%, the ETH price
  wethUsdgFee: 100,
  fees: [100, 500, 3000, 10000],
  stockCodehash: '0x6c1fdd40002dcb440c7fff6a84171404d279ccb057803b65826f7546acd65630',
} as const;

export const TOKENS = {
  USDG: { address: UNI.usdg, symbol: 'USDG', decimals: 6 },
  WETH: { address: UNI.weth, symbol: 'WETH', decimals: 18 },
} as const;

export const PROTOCOL = {
  feeBps: 1000, // 10% of profit; the engine is the authority, read feeBps()
  maxFeeBps: 2000,
  maxHops: 4,
  minSideUsd: 200, // a pool with less than this on either side is thin and left out of the mid
  refreshMs: 6000,
  sizeGridUsd: [25, 50, 100, 250, 500, 1000, 2500, 5000, 10000, 25000],
  twapSeconds: 1800,
} as const;

export type Deployment = {
  chainId: number;
  deployer: string;
  engine: string | null;
  runner: string | null;
  desk: string | null;
  lens: string | null;
  block: number | null;
};

export const DEPLOYMENT = deployment as Deployment;

/** Runtime code for eth_call state overrides, so quotes and reads work before anything is deployed. */
export const PREVIEW = {
  engineAddress: '0x00000000000000000000000000000000a4b1d000',
  lensAddress: '0x00000000000000000000000000000000a4b1d001',
  engineCode: (preview as { engine: string; lens: string }).engine,
  lensCode: (preview as { engine: string; lens: string }).lens,
} as const;

export const engineLive = (): boolean => Boolean(DEPLOYMENT.engine);
