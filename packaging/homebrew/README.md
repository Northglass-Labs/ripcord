# Ripcord Homebrew tap

```sh
brew install northglass-labs/tap/ripcord
```

This installs the `ripcord` command-line tool as a ready-made program, for Macs and for Linux, each with an ARM or an Intel processor. GitHub builds the programs from the tagged source, and the formula holds the checksum of each one. Ripcord asks a person to approve what an agent is about to do; see https://getripcord.app.

The tap is `Northglass-Labs/homebrew-tap`, a copy of [`packaging/homebrew`](https://github.com/Northglass-Labs/ripcord/tree/main/packaging/homebrew) in Ripcord's repository: changes and issues go there. Its workflow checks the formula with `brew test-bot`, then installs and tests it on Macs and on Linux, with an ARM and with an Intel processor.

Licence: [Apache-2.0](https://github.com/Northglass-Labs/ripcord/blob/main/LICENSE).
