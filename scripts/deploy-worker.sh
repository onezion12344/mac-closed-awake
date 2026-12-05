#!/bin/bash
# Deploy the MacClosedAwake license Worker to Cloudflare.
#
# One-time setup (interactive):
#   1. cd worker && npx wrangler login
#   2. Create the Paddle products/prices and copy PRICE_ID_PRO and
#      PRICE_ID_LIFETIME into worker/wrangler.jsonc.
#   3. Create a Paddle notification destination pointing at
#      https://<worker-domain>/webhooks/paddle and copy its secret.
#
# Then run:  bash scripts/deploy-worker.sh
set -euo pipefail

cd "$(dirname "$0")/../worker"

echo "==> 1/3 Setting secrets on the mca-license Worker"
# Prompts for each secret. Nothing is written to the repo.
for secret in MCA_PRIVATE_KEY PADDLE_WEBHOOK_SECRET PADDLE_API_KEY ADMIN_TOKEN; do
  if ! npx wrangler secret list | grep -q "$secret"; then
    echo "--- Setting secret: $secret"
    npx wrangler secret put "$secret"
  else
    echo "--- Secret $secret already set, skipping (use 'wrangler secret put $secret' to rotate)"
  fi
done

# Optional email provider secret. Set EMAIL_PROVIDER in wrangler.jsonc first;
# add RESEND_API_KEY (or POSTMARK_SERVER_TOKEN) with:
#   npx wrangler secret put RESEND_API_KEY

echo "==> 2/3 Deploying worker"
npx wrangler deploy

echo "==> 3/3 Smoke test"
sleep 2
# Set WORKER_URL to the URL `wrangler deploy` printed. The old
# mca-license.onezion.workers.dev name is only a default; the account
# subdomain may be different.
WORKER_URL="${WORKER_URL:-https://mca-license.onezion.workers.dev}"
curl -s "$WORKER_URL/health" || true
echo
echo "✅ Done. Verify:"
echo "   curl '$WORKER_URL/verify?key=MCA-...'"
echo "   Paddle Dashboard > Notifications: send a test transaction.completed event."
