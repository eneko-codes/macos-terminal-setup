# macos-terminal-setup

An opinionated look and a set of read-only views for macOS Terminal: three
phosphor-coloured Terminal profiles, a summary when a terminal opens, a
two-line prompt, and `status`, which shows the Mac one category at a time.

Everything is Swift with no package dependencies, and every value comes from a
documented macOS interface or a file in a documented format. None of the
programs runs another program, writes anything, caches anything or goes over
the network. They read, group and print what the system says: no warnings, no
verdicts, no advice.

It is not a shell configuration. It ships no zsh settings; the few lines that
connect it to zsh are below, for your own configuration.

## What is in it

| Part | What it is |
| --- | --- |
| `Terminal/*.terminal` | The Terminal profiles, one per theme: colours, font, a 120 × 36 window |
| `status` | The command: `status <category>` |
| `banner` | The summary printed when a terminal opens, run by the shell |
| `prompt` | The prompt drawn before each command, run by the shell |

`banner` and `prompt` are not commands: they are installed outside `PATH`, in
`~/.local/libexec/macos-terminal-setup`.

## Install

Requirements:

- macOS 15 or later.
- A Swift 6 toolchain to build: Xcode 16 or later, or its command-line tools.
- [JetBrainsMono Nerd Font](https://www.nerdfonts.com), the plain variant (not
  Mono or Propo): the profiles use its Light face, and the prompt its glyphs.
- Optional: UTM and Apple's container tool, which `status virtualization`
  shows when they are installed.

```
git clone https://github.com/eneko-codes/macos-terminal-setup.git
cd macos-terminal-setup
scripts/install.sh
```

This builds the three programs and installs `status` in `~/.local/bin`, and
`banner` and `prompt` in `~/.local/libexec/macos-terminal-setup`. Nothing is
installed outside the home folder and nothing needs `sudo`. To update, pull and
run `scripts/install.sh` again.

Then open the profile of the theme you want, which adds it to Terminal, and
make it the default in Terminal › Settings › Profiles:

```
open Terminal/Phosphor-Neon-Dark.terminal
```

| Profile | Theme |
| --- | --- |
| `Phosphor-Neon-Dark` | A monochrome purple CRT |
| `Phosphor-Amber-Dark` | A monochrome amber CRT |
| `Phosphor-Green-Dark` | A monochrome green CRT |

To update a profile already added, remove it in Terminal › Settings › Profiles
first: opening the file again adds a second copy named "… 1" and leaves the old
one as it was.

Each theme uses a single hue, each accent the most saturated colour of that hue
at its lightness, on an opaque dark grey with only a faint cast of the hue: a
strongly tinted or translucent background and a greyed accent both make the
colours look duller. Terminal draws no glow or scanlines; the brightness is all
the profile can give.

Add this to your `~/.zshrc`, with `path=(~/.local/bin $path)` if `~/.local/bin`
is not on your `PATH` yet:

```zsh
# The summary when a terminal opens.
~/.local/libexec/macos-terminal-setup/banner

# The prompt: the program prints the left prompt, a NUL, then the right one.
zmodload zsh/datetime
autoload -Uz add-zsh-hook
_phosphor_preexec() { _phosphor_started=$EPOCHREALTIME }
_phosphor_precmd() {
  local exit_status=$? elapsed=0
  [[ -n $_phosphor_started ]] && elapsed=$(( EPOCHREALTIME - _phosphor_started ))
  _phosphor_started=
  local -a parts=( "${(@0)$(~/.local/libexec/macos-terminal-setup/prompt $exit_status $elapsed)}" )
  # Folder and branch names are untrusted: with PROMPT_BANG a ! in them must
  # be doubled, and with PROMPT_SUBST they are reached through a variable,
  # whose value is never expanded again, so a $(…) in a name never runs.
  _phosphor_left=$parts[1] _phosphor_right=${parts[2]-}
  if [[ -o prompt_bang ]]; then
    _phosphor_left=${_phosphor_left//!/!!} _phosphor_right=${_phosphor_right//!/!!}
  fi
  if [[ -o prompt_subst ]]; then
    PROMPT='${_phosphor_left}' RPROMPT='${_phosphor_right}'
  else
    PROMPT=$_phosphor_left RPROMPT=$_phosphor_right
  fi
}
add-zsh-hook preexec _phosphor_preexec
add-zsh-hook precmd _phosphor_precmd
```

### Uninstall

Remove the lines above from `~/.zshrc`, then the three programs:

```
rm ~/.local/bin/status
rm -r ~/.local/libexec/macos-terminal-setup
```

Remove the profiles in Terminal › Settings › Profiles with the − button.

## status

```
status hardware        Mac, CPU, GPU, memory, storage, displays, power
status software        macOS, updates, apps, startup items, developer tools
status network         connection, Wi-Fi, VPN, sharing, listening sockets, interfaces
status keys            token keys, CAs, SSH, Git signing, keychain items, sudo
status git             every repository in your home folder and its branches
status virtualization  VM support, running VMs, UTM, Apple container
```

Every fact the banner shows is also in one of these, with its detail.

There are no flags and no sub-commands; `status` alone, `-h` or `--help` print
the usage. The first line names the category, the Mac and when it was read.
Each section then takes one of two layouts, the way `system_profiler`, `ps` and
`df` do:

```
 Memory
   Installed      32 GB
   Used           18.4 GB

 Storage
   VOLUME         SIZE     USED     AVAILABLE   FORMAT   ENCRYPTED   WRITABLE   MOUNTED AT
   Macintosh HD   1 TB     600 GB   400 GB      APFS     yes         yes        /
```

Facts about one thing are a label and a value a line, every value of the report
in one column. Similar things (repositories, applications, sockets, volumes)
are a table: a header, then one row per item, which reads on its own. Nothing
is cut: a table too wide for the window narrows its widest columns and wraps
their text inside them, and a long value wraps under its column. Piped output
keeps one line per row, so grep finds every item whole.

Colour and weight show what matters most: titles in the deepest shade of the
theme's hue and labels in a lighter one, both bold; values near white in the
lighter weight. Output is plain text when piped or when
`TERM` is `dumb`. `NO_COLOR` set to anything but empty (no-color.org) leaves the
colour out and keeps the bold; the prompt follows both too.

`status git` reads each repository's own files: HEAD, refs, packed-refs, config,
reflogs and worktrees. It finds repositories by walking the home folder, since
git keeps no list of them, and skips `~/Library`, the Trash, `node_modules`,
`.build` and `DerivedData`, symbolic links and bundles. A branch is compared
with its upstream by commit: the same commit, or a different one. Uncommitted
changes, and how many commits two branches are apart, are in git's object
database, which only git reads; they are not shown. The last fetch is the newest
of `FETCH_HEAD` and the remote-tracking reflogs, so a clone counts as one.

## banner

The Apple mark and the user and computer name, then one line each for the OS,
uptime, CPU and its number of cores, memory, disk, displays, battery charge,
the network connection (with Wi-Fi standard, band, signal and link rate), the
IPv4 and IPv6 addresses, the router of each, DNS and a VPN while it is
connected. A line is left out when the Mac has nothing for it: no battery, no
VPN connected. The detail behind each line is in `status`.

The mark is a gradient of the theme's hue in five shades. It comes in three
sizes, picked by the window's width: the large one beside the text from 110
columns, the medium one beside it from 90, and below that the small one above
the text, which then has the whole width. Lines are cut to the window's width.
It takes about 50 ms.

## prompt

The folder; in a repository, the branch (or "detached"), how it stands against
its upstream (a different commit, the upstream gone, no upstream, or no commits
yet; nothing when they are the same commit) and the number of stashes; a `›`
caret that turns red after a failed command; on the right, how long the last
command took when it took two seconds or more. A repository whose refs are in
a reftable shows "reftable", since that format is not read. The repository is
read from its files, like `status git`, so the prompt takes a few milliseconds.

## Reading the output

- **Identifier**: Apple's code for the hardware model, such as Mac99,1. Apple's
  support pages and update files use it to tell apart Macs that share a name.
- **Cores**: performance cores take heavy work, efficiency cores light work at
  little power.
- **In use**: the busy share of all cores over the 300 ms the report watches.
- **Load average**: threads running or waiting for a core, averaged over 1, 5
  and 15 minutes. Work queues only when it passes the number of cores.
- **Memory used**: what apps hold, what the kernel wires and what the
  compressor occupies, from the kernel's page counts. macOS keeps memory full
  on purpose, so a high figure alone says little.
- **Swap used, swap size**: memory moved to the disk at some point, and the
  space set aside for it. Swap stays until it is needed again.
- **Encrypted, writable**: DiskArbitration's report of the medium under a
  volume, and its mount flags; for the startup disk, of its Data volume, where
  everything is written.
- **MAC in use**: the address the network sees, a private Wi-Fi address when
  that is on. macOS withholds it from programs without an entitlement.
- **Download, upload**: bytes per second through the primary interface,
  measured over 300 ms.
- **Listening sockets**: TCP sockets listening and UDP sockets bound to a port;
  those on the loopback address are left out, since nothing outside the Mac
  reaches them.
- **Signed by**: Apple, App Store and Developer ID are each a code signing
  requirement the signature satisfies (Apple's TN3127), checked by the Security
  framework, never the certificate's name alone.
- **Certificate authorities**: certificates that a user or an administrator
  set to be trusted or distrusted, on top of the roots macOS ships. A CA
  trusted here can vouch for any website.
- **Passwords, certificates, keys, identities**: every item in the login and
  System keychains, by name and attributes; no password or key is read.
  iCloud Keychain items, passwords and passkeys included, are not readable.
- **Uses**: for a key, what its attributes allow (sign, decrypt, derive…);
  for a certificate, its extended key usages (TLS server, code signing,
  email…), named as RFC 5280 names them and otherwise by object identifier,
  or "any" when it lists none.
- **Held in**: where an identity's private key lives: "keychain", or the
  token that holds it (`com.apple.setoken` is the Secure Enclave).
- **SSH known hosts**: the hosts ssh has keys for, from `~/.ssh/known_hosts`
  and `/etc/ssh/ssh_known_hosts`; "hashed" for a name ssh stored hashed.
- **Auth in sudo_local, sudo**: the PAM modules each file asks, in order.

## Sources

### What is read

| Value | Interface |
| --- | --- |
| Version, model identifier, CPU, cores, uptime, load | `sysctl`, `getloadavg` |
| CPU use | `host_statistics`, two readings 300 ms apart |
| Thermal state | `ProcessInfo` |
| GPU | Metal |
| Memory, swap | `host_statistics64`, `vm.swapusage` |
| Volumes | `getfsstat` and `URLResourceValues`, counting purgeable space as Finder does |
| Disk encryption | DiskArbitration |
| Displays | Core Graphics display modes and IOKit's native-mode flag; names from AppKit |
| Battery | IOKit power sources |
| Computer and Bonjour names, connection, DNS, proxies, VPN services | System Configuration |
| Addresses, hardware MAC, traffic | `getifaddrs`, System Configuration and the routing `sysctl` |
| Wi-Fi | CoreWLAN |
| Listening sockets, running VMs | `libproc` |
| Sharing services, container jobs | launchd through ServiceManagement |
| User | `NSUserName` |
| Applications, XProtect, UTM | each app's bundle; UTM found through `NSWorkspace` |
| Who signed an app or startup item | Security framework code signing requirements |
| Startup items | launchd plists (launchd.plist(5)) |
| Toolchains and package managers | executables found on `PATH`; none is run |
| Software update settings | CFPreferences, with the keys Apple documents for device management |
| Token keys, keychain items and lock settings | Security framework, attributes only: no secret is read |
| Certificates' issuer, dates, key and uses | Security framework, the X.509 fields of RFC 5280 |
| Tokens present | CryptoTokenKit |
| Certificate authorities | Security framework trust settings (SecTrustSettings), user and admin domains |
| SSH key files and agent | OpenSSH's documented key format, read only up to the public key, and agent protocol |
| SSH known hosts, Git's allowed signers | known_hosts (sshd(8)) and allowed signers (ssh-keygen(1)) files |
| sudo with Touch ID and its other modules | sudo's PAM files (pam.conf(5)) |
| Git repositories and settings | git's documented repository layout and config format |
| What this Mac can virtualise | the Virtualization framework and `kern.hv_support` |

Two ServiceManagement calls and the keychain's lock settings are deprecated
without a successor and still answer: they are the only interface to what they
read.

### What is not shown

No documented interface or format reports these: the model's marketing name,
GPU core count, memory pressure, battery cycles and capacity, SIP, Gatekeeper,
the firewall, the screen lock delay, developer mode, Lockdown Mode, AirDrop and
Internet Sharing, configuration profiles, encrypted DNS and content filters,
Private Relay, system extensions, Time Machine, the unified log, login history,
downloads, iCloud Keychain items, Homebrew's packages, and UTM's and Apple
container's own configuration.

macOS keeps these from an ordinary program: sockets of other users' processes;
the MAC address an interface uses now (a private Wi-Fi address), given only to
entitled programs; and the Wi-Fi network's name, which needs Location Services.
Git working-tree changes need git itself, which is never run.

## Build and test

```
swift build
swift test
swift scripts/themes.swift    # writes the profiles in Terminal/ from their palettes
```

`scripts/themes.swift` needs the font installed, and takes every setting but
the colours and font from `Terminal/Phosphor-Neon-Dark.terminal`, which it then
rewrites with the others.

## License

MIT
