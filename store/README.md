# Store listing assets

Upload these on the snap's listing page (snapcraft.io → owncast → Listing):

- `banner.png`: featured banner, 2160×720 (3:1)
- `screenshots/`: viewer page, admin dashboard, hardware encoder choice, phone view

The screenshots are of the stable snap with demo content (server name, a generated
gradient stream, a few chat messages). `banner.html` is the banner's source: it
expects `owncast.png` (snap/local), `viewer.png` and `mobile.png` (the screenshots)
and the Poppins 600 / Inter fonts from Owncast's `static/web` next to it, and is
rendered at 2160×720 in headless Chromium.
