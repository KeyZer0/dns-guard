# DNS Guard

Keeps a Mac's DNS pointed at a local [dnscrypt-proxy](https://github.com/DNSCrypt/dnscrypt-proxy), even after a macOS update resets it, and shows its status in the menu bar.

## The problem

Running dnscrypt-proxy on a Mac means setting the DNS server to `127.0.0.1`. A macOS update can remove that setting without telling you, and lookups then go to whatever DNS server the network provides.

## What it does

- **Guard:** a small script that macOS runs at startup, when network settings change, and every 5 minutes. If Wi-Fi or Ethernet DNS isn't `127.0.0.1`, it sets it back and logs the repair.
- **Menu bar shield:** shows whether DNS works, when the guard last ran, the last repair and the last problem.

| Icon | Meaning |
|---|---|
| Shield with checkmark | DNS works and the guard is running |
| Outlined shield | Waiting for DNS after login or wake |
| Wrench | DNS was reset and the guard fixed it |
| Red shield | dnscrypt-proxy isn't answering, DNS is set wrong, or the guard has stopped |
| Pause symbol | The guard is paused |

From the menu you can check now, restart dnscrypt-proxy, pause the guard and open the repair history. Restart, pause and resume ask for an administrator password.

## Who it's for

DNS Guard is for people who already run dnscrypt-proxy from Homebrew and want the DNS setting to stick. It doesn't install or configure dnscrypt-proxy, and it doesn't choose DNS servers for you.

## Requirements

- macOS 13 or later
- dnscrypt-proxy from Homebrew, listening on `127.0.0.1:53` and started with `sudo brew services start dnscrypt-proxy`
- Apple's Command Line Tools, used to build the menu bar app on your Mac

Check that dnscrypt-proxy answers first. This should print an address:

```sh
dig @127.0.0.1 example.com +short
```

## Install

Download `dns-guard-setup.sh`, read it, then run:

```sh
sudo bash dns-guard-setup.sh
```

It installs everything and tests it, including a deliberate DNS reset, so DNS drops for a few seconds. Run the same command to update.

## Uninstall

```sh
sudo bash dns-guard-setup.sh off
```

This removes everything it installed and puts Wi-Fi and Ethernet back on automatic DNS. If you had set other DNS servers by hand, enter them again.

## How it's built

Everything is in one file, `dns-guard-setup.sh`, but it isn't all shell. GitHub shows it as 100% Shell because it goes by the file type.

- **Installer and guard:** shell script. The guard mostly runs commands that come with macOS, such as `networksetup`, so it doesn't need anything more.
- **Menu bar app:** about 300 lines of Objective-C inside the same file. The installer compiles it on your Mac.

Why it's done this way:

- There's one file to download, read and run.
- There's no prebuilt app to trust. What you read is what gets built.

The tradeoffs are that it needs Apple's Command Line Tools, has no settings window, and mixes two languages in one file, which makes it harder to maintain.

## Good to know

- It only manages network services named `Wi-Fi` and `Ethernet`. Other names are ignored.
- If dnscrypt-proxy stops, DNS stops. The guard won't fall back to another DNS server, by design.
- To check that DNS works, the menu bar app looks up a random name under `example.com` through dnscrypt-proxy about once a minute.
- Public Wi-Fi that needs a sign-in page, such as in a hotel or cafe, may not show that page, because it often relies on the network's own DNS server. To sign in, choose Pause Guard from the menu, remove `127.0.0.1` from the Wi-Fi DNS settings, and sign in. Then choose Resume Guard, which sets DNS back to `127.0.0.1`.

## Status

This has had limited testing and hasn't been tried on every Mac or macOS version. It was written with Claude, Anthropic's AI assistant. Read the script before running it.

## License

[MIT](LICENSE)
