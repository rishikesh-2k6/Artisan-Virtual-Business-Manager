"""Write install.html: a QR code that downloads the Android app from CloudFront.

Usage (deploy.ps1 calls this):
  uv run --with qrcode python infra/make_install_page.py --apk-url URL --api-url URL --out FILE
"""

from __future__ import annotations

import argparse
import html
from pathlib import Path

import qrcode
import qrcode.image.svg


def build_page(apk_url: str, api_url: str, storefront_url: str) -> str:
    qr = qrcode.make(apk_url, image_factory=qrcode.image.svg.SvgPathImage, box_size=12)
    svg = qr.to_string(encoding="unicode")
    a, api, shop = html.escape(apk_url), html.escape(api_url), html.escape(storefront_url)
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Install SAHAJ</title><style>
body{{font-family:system-ui,sans-serif;background:#fff8ee;color:#3e2723;text-align:center;padding:24px}}
h1{{color:#6d3b1f;margin-bottom:4px}}.qr svg{{width:300px;height:300px;background:#fff;padding:14px;border-radius:18px}}
.btn{{display:inline-block;background:#2e7d32;color:#fff;padding:14px 24px;border-radius:12px;text-decoration:none;font-size:18px}}
ol{{text-align:left;max-width:440px;margin:22px auto;line-height:1.7}}code{{background:#f3e5d0;padding:2px 6px;border-radius:6px;word-break:break-all}}
.small{{color:#6d4c41;font-size:14px}}</style></head><body>
<h1>SAHAJ</h1>
<p>Voice-first AI platform for Indian artisans &middot; 22 Indian languages + English &middot; on AWS</p>
<div class="qr">{svg}</div>
<p><a class="btn" href="{a}">Download the Android app</a></p>
<ol>
<li>Scan the QR code with the phone camera, or tap the green button.</li>
<li>Open the downloaded file and allow <b>Install unknown apps</b> for your browser.</li>
<li>Open <b>SAHAJ</b>, choose your language and verify once.</li>
</ol>
<p class="small">Server: <code>{api}</code><br>Buyer storefront: <a href="{shop}">{shop}</a></p>
</body></html>
"""


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--apk-url", required=True)
    ap.add_argument("--api-url", required=True)
    ap.add_argument("--storefront-url", default="")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    Path(args.out).write_text(build_page(args.apk_url, args.api_url, args.storefront_url), encoding="utf-8")
    print(f"[OK] wrote {args.out}")


if __name__ == "__main__":
    main()
