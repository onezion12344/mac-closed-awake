#!/usr/bin/env python3
"""Swap the three Stripe Payment Link URLs in landing/index.html.

Usage:
    scripts/set-stripe-links.py MONTHLY_URL LIFETIME_URL UPDATES_URL

Each URL must be a live Stripe Payment Link (https://buy.stripe.com/...),
not a test link (https://buy.stripe.com/test_...). The script refuses test
links and refuses to run unless all three are supplied, so the pricing grid
cannot end up half-live.

It edits only the three <a ... data-stripe-plan="..."> hrefs and leaves the
rest of the page byte-for-byte alone.
"""
import re
import sys

PLANS = ("monthly", "lifetime", "updates")


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__.strip())
        return 2
    urls = dict(zip(PLANS, sys.argv[1:]))
    for plan, url in urls.items():
        if not url.startswith("https://buy.stripe.com/"):
            print(f"refusing {plan}: not a buy.stripe.com URL: {url}", file=sys.stderr)
            return 1
        if "/test_" in url:
            print(f"refusing {plan}: still a TEST link: {url}", file=sys.stderr)
            return 1

    path = "landing/index.html"
    with open(path, encoding="utf-8") as f:
        html = f.read()

    changed = 0
    for plan, url in urls.items():
        pattern = re.compile(
            r'(<a href=")[^"]+(" target="_blank" rel="noopener" class="[^"]*price-cta" data-stripe-plan="'
            + re.escape(plan)
            + r'")'
        )
        html, n = pattern.subn(lambda m: m.group(1) + url + m.group(2), html)
        if n != 1:
            print(f"expected exactly one {plan} CTA, found {n}", file=sys.stderr)
            return 1
        changed += n

    with open(path, "w", encoding="utf-8") as f:
        f.write(html)
    print(f"updated {changed} Stripe CTAs in {path}")
    for plan in PLANS:
        print(f"  {plan:9s} {urls[plan]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
