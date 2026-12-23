# BNY Collection sale signer (bundle)

`signer.mjs` is the one-file build of `nft/signer/server.mjs` from the Banksy
source (`nft/signer/build.sh`). The sale's host downloads it by exact commit
and checks its SHA-256 before running it. It holds no keys: those come from the
host's environment. It co-signs each paid mint of the BNY Collection; it holds
no money.
