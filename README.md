# Nethermind Dappnode Package

Light wrapper around the Nethermind Ethereum client

> Nethermind - The world’s fastest Ethereum .NET Client and P2P Data Marketplace for the decentralised future\nOur flagship .NET Core-based Ethereum client is all about performance and flexibility. We have built a lean, stable and feature-rich gateway to allow anyone, anywhere, to take part in the decentralised future.

## Node status report

The package reports its sync phase to the DAppNode dashboard through its Docker healthcheck: `/usr/local/bin/node-status` prints one JSON line with what Nethermind is doing (sync phase, progress, latest block, peers, background work and health issues). The script is [`nethermind/node-status.sh`](nethermind/node-status.sh), built on the shared helpers of [staker-package-scripts](https://github.com/dappnode/staker-package-scripts). Its tests are in [`test/node_status_test.sh`](test/node_status_test.sh): run `sh test/node_status_test.sh` with a clone of `staker-package-scripts` next to this repository, or point `NODE_STATUS_TOOLS` at its `scripts/node_status_tools.sh`.
