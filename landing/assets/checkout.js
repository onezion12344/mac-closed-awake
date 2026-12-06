/*
 * Bind the pricing buttons to Paddle Checkout.
 *
 * The page is static GitHub Pages. Everything here is public; the license key
 * is issued by the Cloudflare Worker after Paddle sends a signed webhook.
 */
(function () {
  'use strict';

  var config = window.MCA_PRICING || {};
  var PLACEHOLDER = /REPLACE_WITH/;
  var buttons = Array.prototype.slice.call(document.querySelectorAll('[data-plan]'));
  var status = document.getElementById('checkoutStatus');

  function configured() {
    return Boolean(
      config.PADDLE_CLIENT_TOKEN &&
      !PLACEHOLDER.test(config.PADDLE_CLIENT_TOKEN) &&
      config.PRICE_ID_PRO &&
      !PLACEHOLDER.test(config.PRICE_ID_PRO) &&
      config.PRICE_ID_LIFETIME &&
      !PLACEHOLDER.test(config.PRICE_ID_LIFETIME)
    );
  }

  function setPending(message) {
    buttons.forEach(function (button) {
      button.disabled = true;
      button.setAttribute('aria-disabled', 'true');
      if (message) button.title = message;
    });
    if (status) status.hidden = false;
  }

  function paddleReady() {
    if (!window.Paddle) return false;
    try {
      if (config.PADDLE_ENV === 'sandbox' && window.Paddle.Environment) {
        window.Paddle.Environment.set('sandbox');
      }
      window.Paddle.Initialize({ token: config.PADDLE_CLIENT_TOKEN });
      return true;
    } catch (error) {
      console.error('Paddle failed to initialise', error);
      return false;
    }
  }

  function openCheckout(plan) {
    var priceId = plan === 'lifetime' ? config.PRICE_ID_LIFETIME : config.PRICE_ID_PRO;
    if (!priceId || PLACEHOLDER.test(priceId)) return;

    var settings = {
      displayMode: 'overlay',
      theme: 'dark',
      locale: 'en'
    };
    if (config.CHECKOUT_SUCCESS_URL) settings.successUrl = config.CHECKOUT_SUCCESS_URL;

    window.Paddle.Checkout.open({
      items: [{ priceId: priceId, quantity: 1 }],
      customData: { product: 'mac-closed-awake', plan: plan },
      settings: settings
    });
  }

  function bind() {
    if (!buttons.length) return;

    if (!configured()) {
      setPending('Checkout is being configured.');
      return;
    }

    if (!paddleReady()) {
      setPending('Checkout could not load. Download free or try again later.');
      return;
    }

    buttons.forEach(function (button) {
      button.disabled = false;
      button.removeAttribute('aria-disabled');
      button.addEventListener('click', function (event) {
        event.preventDefault();
        openCheckout(button.getAttribute('data-plan'));
      });
    });

    if (status) status.hidden = true;
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', bind);
  } else {
    bind();
  }
})();
