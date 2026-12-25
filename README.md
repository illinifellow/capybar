# capybar

<!-- cover: docs/cpu.png -->
<!-- date: 2026-10-06T02:00:00Z -->

**Five instruments in the macOS menu bar: the Claude allowance, CPU and memory, network throughput, ping and Wi-Fi, and the microphone.**

[![CI](https://img.shields.io/github/actions/workflow/status/illinifellow/capybar/ci.yml?label=CI)](https://github.com/illinifellow/capybar/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-ff905c)](LICENSE)
[![macOS](https://img.shields.io/badge/macOS-14%2B-88bd66)](https://www.apple.com/macos/)
[![Buy me a coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-ffdd04?logo=buymeacoffee&logoColor=000)](https://buymeacoffee.com/illinifellow)

![The Constitution opened: the five processes using the most CPU and the five holding the most memory, each with a cross that ends it at once, the rest folded under More](docs/cpu.png)

The menu bar is never out of sight, yet it is spent on matters consulted twice a day. capybar puts there what a gentleman at work actually glances at: what remains of his Claude allowance, the load on the machine, the traffic, the line and the microphone, each red only when it matters and each naming the culprit upon a click. Nothing else is admitted.

![The Ping opened: Wi-Fi network, channel, signal and noise, addresses, router, DNS, VPN and the last minute's pings](docs/ping.png)

## Of How the Thing Is Built

One native Swift program with five instruments in a single status item, so that no other program's icon may squeeze between them, admitted at login by a launch agent, reading the system directly and redrawing only what changed.

*Being a Brief and Respectful Account of Four Instruments of Measurement, Lately Elevated to the macOS Menu Bar, and of Nothing Else Whatever.*

## I. Of the Establishment, and Why It Exists at All

The menu bar had been given over to persons of no particular breeding: a clock, a battery, icons nobody recalls admitting. Into this company come five practical attendants, the household living in one process, as a respectable household ought. From left to right, the microphone beside the clock:

1. **The Allowance**: above, the share of the weekly Claude limit still unspent, to the tenth (`45.2%`, a whole figure without its decimal), its colour running from green at 100% through yellow to red at nothing; below, the context tokens of the Claude Code session written to last (`275K`). A click lays out the account (name, email, plan, tier, organisation, role, subscription), the limits (the week used and left, when it began and when it is renewed, each model's own weekly limit, where the week went) and every agent in service: each Claude Code session and subagent written to within the hour, with its title, folder, last action, how long it has run, whether it works or waits, its context and model, and beneath them the other agent programs running (`codex`, `grok`, `agy` and their kind) with their folders and age. The open list is read afresh each second. The limits are asked of the endpoint Claude Code itself consults, with the token Claude Code keeps in the keychain, once a minute and again on each opening, that being as often as the endpoint will tolerate a caller; a refused answer keeps the last figure, which is also remembered across restarts so the bar never begins with a dash; when Claude Code's status line has fetched the same answer within the minute (`~/.claude/cache/usage.json`), capybar reads that copy rather than trouble the endpoint twice. The context is read each second from the end of the newest transcript in `~/.claude/projects`, and only when that file has changed.
2. **The Constitution**: CPU above, memory used below (Activity Monitor's *Memory Used*), each second; red at CPU 85% or memory 90%. A click lists the top five processes by CPU and by memory, grouped by name, the next forty under *More* with its count. Each row's cross force-quits every process of that name, without the interview; it acts on the processes named when pressed, each re-identified first, so a reordering list cannot send the wrong guest to the door. Crosses are greyed for other users' processes and for `loginwindow`, `launchd` and `WindowServer`, whose departure ends the session. The open list refreshes each second from a separate thread.
3. **The Network**: upload above, download below, every 500 ms, counting physical interfaces (`en*`) only, so a VPN cannot claim traffic twice. A click lists each process's current and total traffic both ways, busiest first, the rest under *More*, fed by `nettop` each second while open; until fresh figures arrive, old rows show with a dash for rates, yesterday's gossip not being passed off as today's.

   ![The Network opened: per process, rates now and totals, busiest first](docs/network.png)

4. **The Ping**: round-trip to `8.8.8.8` above, Wi-Fi quality below (−100 dBm = 0%, −50 dBm or better = 100%), each second, via capybar's own ICMP socket. No reply within a second, or one over 150 ms, turns the ping red, as one raises an eyebrow at a footman late with the tea; quality turns red below 50% or without Wi-Fi. A click lays out the connection: network, channel, band, PHY mode, signal, noise, SNR, transmit rate, security, country; interface, IPv4, IPv6, router, DNS, VPN, public address; the last minute's pings with min, average, max and losses. Clicking any figure copies it (*Copied*). macOS withholds the BSSID from an unbundled program, and capybar says so; the network name comes from `system_profiler` once per network; the public address from `api.ipify.org`, kept five minutes or until the network changes.

5. **The Microphone**: crossed out and red when the default input is muted. A click on it toggles it, as does each press of the keyboard's microphone key, and nothing else may: capybar remaps the key to F5 with `hidutil` (ending macOS's Dictation prompts), catches it, and listens to the device, restoring at once any state another party alters. Each device is governed through one control, its mute switch where settable, else its volume, so the icon never claims a silence it cannot enforce; a muted volume's level is remembered per device and restored, and a device with neither control says so in the tooltip. The microphone is muted at every start, wake and unlock, unless at unlock the key last unmuted it and an application is listening, a call that outlasted a locked screen not being silenced behind its owner's back.

## II. Of Installation, Which Requires No Great Talent

You require macOS and the Swift compiler of the Xcode Command Line Tools. Those lacking both are advised to take up antique barometers, which likewise concern pressure, at a more forgiving pace.

```bash
git clone https://github.com/illinifellow/capybar.git
cd capybar
./install.sh
```

`install.sh` builds `Sources/` beside `~/.local/bin/capybar`, signs it, and only then replaces the old binary, so a failed build changes nothing. It registers the launchd agent `com.illinifellow.capybar`, which starts at login and returns after a crash (a deliberate *Quit* is respected). Rerun it to rebuild and restart.

To dismiss the household, its key remaps, preferences and earlier versions' leavings:

```bash
./uninstall.sh
```

*Quit* in any item's menu closes the whole household, which dines as one, and returns the microphone key to macOS; logging out does the same. It returns at the next login.

## III. Of Certain Services Rendered Without Ceremony

- While capybar runs, F5 is its own in every application; whoever relies on it must make other arrangements. A held key counts once.
- `install.sh` signs with the identity `capybar local signing` when the keychain holds one, so macOS remembers its permissions across rebuilds.

## IV. Of Instructions Given from the Command Line

| Command                       | Effect                                                    |
| ----------------------------- | --------------------------------------------------------- |
| `capybar`                     | Runs the household (what the launchd agent does at login) |
| `capybar --version`           | Prints the version                                        |
| `capybar --remove-key-remaps` | Returns the microphone key to macOS                       |

Whatever capybar finds amiss it enters quietly in the unified log: `log show --last 1h --predicate 'subsystem == "com.illinifellow.capybar"'`.

## V. Of the Arrangement of the Sources

| File                        | Responsibility                                                             |
| --------------------------- | -------------------------------------------------------------------------- |
| `Sources/main.swift`        | Start-up, the five instruments, the command line                           |
| `Sources/bar.swift`         | The single status item and the instruments' places in it                   |
| `Sources/shared.swift`      | Quit menu, timers, label colour, two-line inscription, hotkeys             |
| `Sources/menu.swift`        | Shared rows, sections, crosses and Quit entry; the open-menu refresh timer |
| `Sources/command.swift`     | Running other programs; the log                                            |
| `Sources/version.swift`     | The version, declared here alone                                           |
| `Sources/ping.swift`        | The ping and Wi-Fi item and its account of the connection                  |
| `Sources/icmp.swift`        | The echo request and its reply                                             |
| `Sources/network.swift`     | Interface counters and the upload and download item                        |
| `Sources/claude.swift`      | The weekly Claude allowance, the session's context and their item          |
| `Sources/system.swift`      | CPU ticks, memory statistics and their item                                |
| `Sources/counters.swift`    | Counters that wrap or reset                                                |
| `Sources/format.swift`      | Rates and sizes                                                            |
| `Sources/processes.swift`   | Sampling through `ps` and `nettop`; the force quit                         |
| `Sources/usage.swift`       | Reading the samples, grouping by name, folding under More                  |
| `Sources/microphone.swift`  | The microphone item and the mute guard                                     |
| `Sources/mutecontrol.swift` | Choosing the control a device is muted through                             |
| `Sources/keymap.swift`      | The `hidutil` remap of the microphone key                                  |
| `Tests/main.swift`          | Tests of everything that needs no menu bar                                 |

Thresholds, intervals and the ping host are constants at the head of each file. Alter them there and run `./install.sh`; the household obeys at once and asks no questions.

## VI. Of Improvements, and the Proper Manner of Proposing Them

Every change begins as a [bug report](https://github.com/illinifellow/capybar/issues/new?template=bug_report.yml) or a [feature request](https://github.com/illinifellow/capybar/issues/new?template=feature_request.yml), proceeds on a branch from `develop`, and arrives by a pull request into `develop` that closes it; the branch is removed on merge, as a guest's coat is returned at the door. Releases merge `develop` into `master` under a tag of the version in `Sources/version.swift`, without the vulgar «v»; CI refuses a pull request into `master` that does not raise it, and a tag that disagrees.

To build and test without installing, as CI does:

```bash
mkdir -p .build
swiftc -O Sources/*.swift -o .build/capybar
swiftc $(ls Sources/*.swift | grep -v main.swift) Tests/main.swift -o .build/tests && .build/tests
```

## VII. Of Licence

MIT. Do with it very nearly as you please, provided you do not mistake a ping for a pulse in polite company.
