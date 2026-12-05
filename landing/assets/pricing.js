/*
 * MacClosedAwake pricing + Paddle checkout configuration.
 *
 * These values are public. They are safe to commit. Never put the Paddle API
 * key (PADDLE_API_KEY) or the webhook secret here — those live only in the
 * license Worker's Cloudflare secrets.
 *
 * OWNER SETUP — after the Paddle account exists:
 *   1. Paddle > Catalog > Products: create "MacClosedAwake Pro" and
 *      "MacClosedAwake Lifetime" as one-time prices in USD.
 *      Start with the launch prices the page shows:
 *        Pro      $12.99  (regular $19.99)
 *        Lifetime $34.99  (regular $49.99)
 *      Copy each launch price ID (starts with pri_) into PRICE_ID_PRO and
 *      PRICE_ID_LIFETIME below. After launch, create the regular prices and
 *      swap the two IDs; the page keeps the crossed-out regular price as the
 *      anchor.
 *   2. Paddle > Developer Tools > Authentication: copy the client-side token.
 *      Sandbox tokens start with test_, live tokens with live_. Paste it into
 *      PADDLE_CLIENT_TOKEN.
 *   3. Keep PADDLE_ENV = 'sandbox' until a sandbox purchase delivers a license
 *      end to end. Then switch PADDLE_ENV to 'production' and use the live
 *      token and live price IDs.
 *
 * Until the REPLACE_WITH placeholders are replaced, the Buy buttons stay
 * disabled and the page tells visitors checkout is being configured.
 */
window.MCA_PRICING = {
  PADDLE_ENV: 'sandbox',
  PADDLE_CLIENT_TOKEN: 'test_REPLACE_WITH_PADDLE_CLIENT_TOKEN',
  PRICE_ID_PRO: 'pri_REPLACE_WITH_PRO_PRICE_ID',
  PRICE_ID_LIFETIME: 'pri_REPLACE_WITH_LIFETIME_PRICE_ID',

  // Both pages ship in this repo and are served by GitHub Pages.
  CHECKOUT_SUCCESS_URL: 'https://onezion12344.github.io/mac-closed-awake/thanks.html',
  CHECKOUT_CANCEL_URL: 'https://onezion12344.github.io/mac-closed-awake/cancel.html'
};
