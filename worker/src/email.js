/**
 * Pluggable license-delivery email.
 *
 * Set EMAIL_PROVIDER to `resend`, `postmark` or `none`.
 * `none` logs the buyer + plan but never prints the license key; use it only
 * for local/sandbox runs where you mint keys by hand.
 *
 * The owner has no email provider wired today; Resend is the smallest setup
 * (verify a domain, create an API key, set RESEND_API_KEY and EMAIL_FROM).
 */

export async function sendLicenseEmail(env, delivery) {
  const provider = String(env.EMAIL_PROVIDER || 'none').toLowerCase();

  if (provider === 'none') {
    console.log(
      `[license] EMAIL_PROVIDER=none; license for ${delivery.to} (${delivery.plan}) was minted but not emailed`
    );
    return { provider: 'none', skipped: true };
  }

  if (!delivery.to || !delivery.to.includes('@')) {
    throw new Error('Cannot send license email without a buyer address');
  }
  if (!delivery.licenseKey) {
    throw new Error('Cannot send license email without a license key');
  }

  const subject = 'Your MacClosedAwake license';
  const text = textBody(delivery);
  const html = htmlBody(delivery);

  if (provider === 'resend') {
    if (!env.RESEND_API_KEY) throw new Error('EMAIL_PROVIDER=resend but RESEND_API_KEY is not set');
    if (!env.EMAIL_FROM) throw new Error('EMAIL_PROVIDER=resend but EMAIL_FROM is not set');
    return postJson(
      'https://api.resend.com/emails',
      {
        from: env.EMAIL_FROM,
        to: [delivery.to],
        subject,
        text,
        html,
      },
      {
        Authorization: `Bearer ${env.RESEND_API_KEY}`,
        'Content-Type': 'application/json',
      },
      'Resend'
    );
  }

  if (provider === 'postmark') {
    if (!env.POSTMARK_SERVER_TOKEN) {
      throw new Error('EMAIL_PROVIDER=postmark but POSTMARK_SERVER_TOKEN is not set');
    }
    if (!env.EMAIL_FROM) throw new Error('EMAIL_PROVIDER=postmark but EMAIL_FROM is not set');
    return postJson(
      'https://api.postmarkapp.com/email',
      {
        From: env.EMAIL_FROM,
        To: delivery.to,
        Subject: subject,
        TextBody: text,
        HtmlBody: html,
        MessageStream: env.POSTMARK_MESSAGE_STREAM || 'outbound',
      },
      {
        'X-Postmark-Server-Token': env.POSTMARK_SERVER_TOKEN,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      'Postmark'
    );
  }

  throw new Error(`Unknown EMAIL_PROVIDER: ${provider}`);
}

async function postJson(url, body, headers, label) {
  const response = await fetch(url, {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    const text = await response.text();
    throw new Error(`${label} ${response.status}: ${text.slice(0, 300)}`);
  }
  return { provider: label.toLowerCase(), skipped: false, response: await response.json().catch(() => null) };
}

function planLabel(plan) {
  return plan === 'lifetime' ? 'Lifetime' : 'Pro';
}

function updatesSentence(delivery) {
  if (delivery.plan === 'lifetime') return 'Updates are included for life.';
  if (!delivery.updatesUntil) return 'This license includes 12 months of updates.';
  return `Updates are included through ${new Date(delivery.updatesUntil).toISOString().slice(0, 10)}.`;
}

function textBody(delivery) {
  return [
    `Thanks for buying MacClosedAwake ${planLabel(delivery.plan)}.`,
    '',
    'Your license code:',
    delivery.licenseKey,
    '',
    'Open MacClosedAwake → Settings → Licence, paste the code and press Activate.',
    'The code is verified offline on your Mac. Keep this email for your other Macs.',
    '',
    updatesSentence(delivery),
    '',
    'The app keeps working after the updates window; you only stop receiving new builds.',
    'Questions or a refund within 14 days: reply to this email or open an issue at',
    'https://github.com/onezion12344/mac-closed-awake/issues',
  ].join('\n');
}

function htmlBody(delivery) {
  const plan = escapeHtml(planLabel(delivery.plan));
  const key = escapeHtml(delivery.licenseKey);
  return `<!doctype html>
<html><body style="margin:0;padding:24px;background:#0d1b2a;color:#f5eeda;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif">
  <div style="max-width:560px;margin:0 auto;background:#162236;border:1px solid #1e3050;border-radius:18px;padding:28px">
    <h1 style="margin:0 0 8px;font-size:22px">Your MacClosedAwake ${plan} license</h1>
    <p style="margin:0 0 18px;color:#8a9ab0;font-size:14px">Thanks for buying MacClosedAwake. Paste this code into the app.</p>
    <pre style="margin:0 0 18px;padding:14px;border:1px solid #1e3050;border-radius:10px;background:#0d1b2a;color:#3a8a8a;white-space:pre-wrap;word-break:break-all;font-family:ui-monospace,monospace;font-size:13px">${key}</pre>
    <ol style="margin:0 0 18px;padding-left:20px;font-size:14px;line-height:1.7">
      <li>Open MacClosedAwake.</li>
      <li>Go to <strong>Settings → Licence</strong>.</li>
      <li>Paste the code and press <strong>Activate</strong>.</li>
    </ol>
    <p style="margin:0 0 8px;color:#8a9ab0;font-size:13px">${escapeHtml(updatesSentence(delivery))} The code is verified offline on your Mac. Keep this email for your other Macs.</p>
    <p style="margin:0;color:#8a9ab0;font-size:13px">The app keeps working after the updates window; you only stop receiving new builds. Questions or a 14-day refund: reply to this email or <a href="https://github.com/onezion12344/mac-closed-awake/issues" style="color:#3a8a8a">open an issue</a>.</p>
  </div>
</body></html>`;
}

function escapeHtml(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#039;');
}
