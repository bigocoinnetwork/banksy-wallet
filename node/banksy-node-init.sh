#!/bin/bash
# First-boot script (cloud-init user data) for a Banksy testnet node, for
# example on Oracle Cloud: Create instance -> Advanced options -> Management
# -> Initialization script. It downloads setup.sh from the public website
# repository and runs it; the log is /var/log/banksy-setup.log.
curl -fsSL --retry 5 -o /root/banksy-setup.sh https://raw.githubusercontent.com/bigocoinnetwork/banksy-wallet/main/node/setup.sh
bash /root/banksy-setup.sh --domain auto --site https://bigocoinnetwork.github.io --network testnet > /var/log/banksy-setup.log 2>&1
