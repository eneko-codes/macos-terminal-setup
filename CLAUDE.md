# macos-terminal-setup

A public repository with two things only: the Terminal profiles
(`Terminal/Phosphor-*.terminal`) and three Swift programs that display the
state of this Mac. Shell configuration (zsh files, aliases, plugins) never goes
here: it is personal and stays out of the repository. The one exception is the
hook snippet in the README, which connects the programs to zsh.

## The rules every program follows

These are the purpose of the project, not preferences. A change that breaks one
is wrong, however useful it looks.

- **Display only.** A program reads, groups and prints. It never acts: it does
  not write, delete, cache, change a setting, open an app, send anything over
  the network or start a pager. It never reads a secret: keychain items are
  read by their attributes, and an SSH private key file only up to the end of
  its public key (`SecureShell.KeyFileReader`), so the private section is
  never read.
- **Documented interfaces only.** Every value comes from a documented macOS
  framework or system call (sysctl names declared in the SDK's headers, Mach,
  `getloadavg`, `getfsstat`, `getifaddrs`, IOKit power sources and graphics,
  Core Graphics, AppKit, Metal, Foundation's `URLResourceValues` and
  `ProcessInfo`, System Configuration, CoreWLAN, Security, CryptoKit,
  CryptoTokenKit, DiskArbitration, ServiceManagement, Virtualization, libproc,
  CFPreferences) or from a file in a format its owner documents (git's
  repository layout and config, OpenSSH's key format, agent protocol,
  known_hosts (sshd(8)) and allowed signers (ssh-keygen(1)), launchd.plist(5),
  pam.conf(5), a bundle's Info.plist, X.509 (RFC 5280) as the Security
  framework gives it). Undocumented stores, undocumented sysctl names,
  registry or preference keys and reverse-engineered formats are not read,
  however useful the value. No program starts another program: no
  `Process`, `posix_spawn`, shell, `system` or `popen`, and no wrapping of a
  command-line tool, Apple's included. A value with no documented source is not
  shown, and the README says so.
- **No third-party dependencies.** No Swift packages. Another tool's data is
  read only from files in a format that tool documents (git); the tool is
  never run and never required.
- **Reality, not verdicts.** Show what the system reports. No warnings, levels,
  ticks, tallies, thresholds, colour by severity, advice or "needs
  attention". A claim
  about who signed code is a code signing requirement the Security framework
  verified (TN3127), never a certificate's name.
- **Two layouts in `status`, both spanning down, never across.** Output
  grows in rows, not columns, and shows its levels by indentation. Facts about
  one thing: a label and a value a line, every value of the report in one
  column. Collections of similar things (repositories, applications, sockets,
  volumes, keys, VPN services): a list of records, one per item, each its name
  as a title one level in, then its facts one level further, a label and a
  value a line. Never a table of columns. A record's first field is what names
  the item, so it is the title. A label is always the program's own word;
  anything the user or the system named (a VPN service, a volume) is data and
  goes in a value or a title. Nothing tacked on after a value: a state gets its
  own fact. No separators and no blank lines inside a section. Nothing in
  `status` is ever cut: a long value wraps under its value column (at a space,
  else after punctuation). Only the banner, a one-screen glance, cuts its
  lines to the window. Every fact the banner shows is also in `status`.
- **Importance is shown by colour and weight together.** Every piece of text
  has one of four roles. The three accents are bold and climb in equal steps
  of lightness, from the darkest, the main accent, to the lightest, the
  secondary; text, the least important, is near white and the only thing in
  the lighter face:

  | Role | Where | SGR code (profile slot) | Weight |
  | --- | --- | --- | --- |
  | Main accent | the banner's `user@host`, the prompt's folder and caret | 1;94, bright blue (slot 12) | bold |
  | Primary accent | category, section and record titles, the prompt's branch | 1;96, bright cyan (slot 14) | bold |
  | Secondary accent | fact labels, the banner's labels, the prompt's upstream state | 1;35, magenta (slot 5) | bold |
  | Text | values, counts and times | 37, white (slot 7) | regular: the profile's Light face |

  Terminal draws two weights only, the profile's font and its bold, so the
  three accents share bold and lightness orders them. A value is never bold and
  never an accent: no value or word is singled out. A record's title is the
  one piece of data in an accent, since it titles its facts. Bold red (1;31) is
  the one exception: the prompt's caret after a failed command, in place of
  the main accent. The banner's mark is a picture, not text: a gradient of the
  theme's hue in five even steps of lightness, from the main accent at the
  leaf to the secondary at the base, through bright magenta (1;95) and cyan
  (1;36), which every theme fills with the shades halfway between the accents.
  Each role's escape is defined once, in `Palette`
  (`TerminalKit/Terminal.swift`), and every program takes it from there. No
  colour is ever sent as 24-bit, and bright colours are asked for by number.
  Every profile turns "Use bright colors for bold text" off: the secondary and
  the mark's cyan are bold in normal slots and would otherwise become their
  bright twins. There is no grey and no separator line.
- **Themes are data.** `scripts/themes.swift` holds every Phosphor palette and
  writes the `.terminal` files; edit a palette there and run it, never a
  profile by hand. Every palette is monochrome: one hue, each accent the most
  saturated colour of that hue at its lightness, in equal steps of CIELAB
  lightness from the darkest to the lightest (main accent L* 72, primary 80,
  secondary 88; the mark's in-between shades halfway), text near white; all at
  least 4.5:1 against the background, which the script prints. The font is
  JetBrainsMono Nerd Font Light (`JetBrainsMonoNF-Light`, the plain variant),
  whose bold Terminal takes from the Bold face. The background is an opaque
  dark grey with a faint cast of the theme's hue (not black, not strongly
  tinted). A palette keeps red a red and green a green for other programs.
- **Terminal conventions** (clig.dev, no-color.org). Plain text when stdout is
  not a terminal or `TERM` is `dumb`; `NO_COLOR` set and not empty drops colour
  but keeps weight. The prompt's output is always captured by zsh, so it
  follows `TERM` and `NO_COLOR` alone. Usage and help go to stdout and exit 0;
  errors go to stderr and exit 2. The usage fits 80 columns.
- **Categories, not options.** `status <category>` is the whole interface: no
  flags, no sub-commands, no item arguments. The categories are hardware,
  software, network, keys, keychain, certificates, git and virtualization; a
  value goes in the one a reader would look in first, and each category groups
  its facts in sections that read top to bottom. A category that grows past
  what a reader takes in is split into categories, never into flags.
- `banner` and `prompt` are run by the shell, not typed: they are separate
  executables installed outside `PATH`, never `status` sub-commands.
- **The banner is a glance.** One line per subject, only what a reader takes
  in at once: OS, uptime, CPU and cores, memory, disk, displays, battery
  charge, the connection, IPv4, IPv6, each router, DNS, and a VPN only while it
  is connected. Detail belongs in `status`: the model identifier, core types,
  load, MAC addresses.
- **The prompt reads git's files.** The branch, how it stands against its
  upstream, and stashes; never git itself, never anything that waits. Folder
  and branch names are untrusted: `%` is escaped by the program, and the
  README's hook keeps `PROMPT_SUBST` and `PROMPT_BANG` from acting on them.
- **Speed.** The banner runs when every terminal opens and the prompt before
  every command: the banner stays near 50 ms and the prompt under 5 ms. Time a
  new value before adding it to either; one that is slow (Metal takes 50 to
  85 ms to load) goes only in `status`. The banner reads its slow values side
  by side.

## Layout

| Path | What it holds |
| --- | --- |
| `Package.swift` | The package: the TerminalKit library, the three executables, the tests |
| `Sources/TerminalKit` | Readers shared by the programs: machine, hardware, network, git files, executables on `PATH`, formatting, the palette |
| `Sources/status/Status.swift` | The entry point: usage, the category, exit codes |
| `Sources/status/Areas` | One file per category; each returns a `Report` and prints nothing |
| `Sources/status/Probes` | Readers only `status` needs: keychain, SSH, processes, and code signatures with the preferences reader (`Signing.swift`) |
| `Sources/status/Core` | `Report`, `Section`, `Row`, `Table`, and the renderer |
| `Sources/banner`, `Sources/prompt` | The two programs the shell runs |
| `Tests/TerminalSetupTests` | Swift Testing suites, by subject |
| `Terminal` | The profiles `scripts/themes.swift` writes; never edited by hand |
| `scripts/install.sh` | Builds in release and installs for this user only |
| `scripts/themes.swift` | The Phosphor palettes; writes the profiles in `Terminal/` |

## Adding or changing a value

1. Find the documented interface or documented file format that owns the
   value and read its documentation in full. If there is none, leave the value
   out and add it to the README's "What is not shown" list.
2. Name the interface or format at the reader, in a comment.
3. Put the parsing in a function that takes the raw input (text, `Data`, a
   folder), so a test can feed it invented data.
4. Test the edge cases the source can produce: absent, empty, malformed,
   truncated, other line endings, other time zones, values that wrap or round
   across a unit, counters that go down.
5. Missing data reads as what it is: "none", "not set", "not readable",
   "not installed". Never guess a default and never call an unknown "on" or
   "off".

## Commands

```
swift build
swift test
scripts/install.sh       # status in ~/.local/bin, banner and prompt in ~/.local/libexec/macos-terminal-setup
swift scripts/themes.swift
```

`scripts/themes.swift` needs the font installed (it stops without it). It
takes every setting but the colours and font from
`Terminal/Phosphor-Neon-Dark.terminal`, then rewrites all three profiles, that
one included.

Check a change by running the programs, not only the tests, and the banner at
80, 100 and 120 columns, where it takes each of its three layouts:

```
NO_COLOR=1 .build/debug/status <category>
```

## Privacy

The repository is public. Tests, comments and documentation use invented data
(`example.com`, `/Users/user`, documentation ranges such as `192.0.2.0/24` and
the MAC range `00:00:5e:00:53:00`, made-up model names such as `Mac99,1`, round
made-up figures). Never copy a value read from this Mac (names, addresses,
serials, model, sizes, keys, fingerprints, app lists) into the repository.
Commits are authored as `eneko-codes`.

## Style

- Comments say why, not what. Name a source and its format where it is read.
- Descriptive names, no abbreviations.
- Standard library and Apple frameworks only.
- Keep the shared palette in `TerminalKit/Terminal.swift`; plain text when
  output is not a terminal or `NO_COLOR` is set.
