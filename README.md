# Banksy Wallet (website)

The published files of the Banksy Wallet: a private BNY wallet that runs in
the browser. Keys and seed words stay on the visitor's device.

These are built files. They come from `web-wallet/site` in the private Banksy
repository; to change the site, change it there, rebuild, and copy the files
here. GitHub Pages publishes this repository's `main` branch.

| File | What it is |
|---|---|
| `index.html` | The page; its Content-Security-Policy is in the page itself |
| `guard.js` | Hides the page if another site puts it in a frame |
| `config.json` | The networks and Banksy nodes the wallet offers |
| `main.js`, `*.js` | The wallet (built) |
| `monero.worker.js` | The wallet's cryptography, compiled to WebAssembly |
| `licenses.txt` | Licenses of the parts it is built from |
| `.nojekyll` | Tells GitHub Pages to publish the files as they are |

The `check` workflow shows whether GitHub Pages is on and whether the live
site serves the same `index.html` and `config.json` as this repository.
