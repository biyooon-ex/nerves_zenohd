# NervesZenohd

A Nerves app that runs [zenohd](https://github.com/eclipse-zenoh/zenoh) as a
supervised OTP child so it starts automatically on boot — same mechanism on
every board, only the pre-built `zenohd` binary differs per target's
architecture/libc triple.

## How auto-start works (common to every target)

- `lib/nerves_zenohd/application.ex` starts `zenohd` via `MuonTrap.Daemon` as an
  OTP-supervised child (`/usr/bin/zenohd --config /etc/zenoh/config.json5`).
  If `/usr/bin/zenohd` isn't present on the target, it logs a warning and
  skips starting it instead of crash-looping — so a board without a matching
  binary still boots normally.
- `config/config.exs` merges `rootfs_overlay/` (common files: `etc/zenoh/config.json5`)
  with `rootfs_overlay-#{Mix.target()}/` (per-target: `usr/bin/zenohd`), keeping
  only overlay directories that actually exist on disk.
- The `zenohd` binaries and the storage_manager plugin
  (`usr/lib/zenoh/libzenoh_plugin_storage_manager.so`) were cross-built from
  [eclipse-zenoh/zenoh](https://github.com/eclipse-zenoh/zenoh) tag `1.10.2`
  (2026-12-11; before that `e096c6ba2`, 1.7.1 + 13 commits), with the Rust
  toolchain the tag pins in `rust-toolchain.toml` (1.97.1). That source checkout
  isn't tracked here (see `.gitignore`) — re-clone it at that tag to rebuild any
  of the binaries below. 1.10.2 is the version migsvtree 0.2 / bns are tested
  with; their requirements (`migsvtree/**` and `bns/**` storages, a readable
  admin space) are in `rootfs_overlay/etc/zenoh/config.json5`.

Bundled so far: `bbb` (armv7, cross-built and verified on real hardware —
see below), `rpi2` (armv7, same toolchain triple as bbb — see below).

Not built: `rpi3`, `grisp2`, `osd32mp1` (armv7 — same triple as bbb/rpi2,
reusing that binary would work, but there was no actual need for those
targets, so no overlay dir was created for them). Also not built: `rpi4`,
`rpi5`, `rpi0_2`, `qemu_aarch64` (aarch64), `rpi`/`rpi0` (armv6),
`mangopi_mq_pro` (riscv64), `x86_64` (musl).

Note: unlike `nerves_toolchain_*`/`nerves_system_*`, `mix deps.get`/`mix firmware`
never fetch `zenohd` for you — it has nothing to do with Nerves' own toolchain
or system packages. Every `rootfs_overlay-<target>/usr/bin/zenohd` here was
placed there manually (copied or cross-built), and a new target needs the
same treatment before it'll actually run zenohd.

## RPi2B (`armv7-nerves-linux-gnueabihf`)

`nerves_system_rpi2` uses the exact same toolchain triple as `nerves_system_bbb`
(`nerves_toolchain_armv7_nerves_linux_gnueabihf`), so no separate cross-build
was needed — the `bbb` binary was simply copied into
`rootfs_overlay-rpi2/usr/bin/zenohd` as-is.

```sh
MIX_TARGET=rpi2 mix deps.get   # downloads nerves_toolchain_armv7_nerves_linux_gnueabihf + nerves_system_rpi2
MIX_TARGET=rpi2 mix firmware   # bundles rootfs_overlay/ + rootfs_overlay-rpi2/
MIX_TARGET=rpi2 mix burn       # or mix upload for an existing device
```

If `mix upload` hangs or fails when run from a non-interactive environment
(a script, an editor's task runner, an AI agent's shell), use the plain ssh
pipe instead. `mix upload` runs ssh under `script(1)` to get a pty
(`InteractiveCmd`); without a terminal that either fails at once
(`script: tcgetattr/ioctl: Operation not supported on socket`) or, as on
2026-12-11, hangs with no progress. With `ControlMaster auto` in
`~/.ssh/config`, the hung upload is also the connection master, so every
other ssh session to the board hangs too until it is killed (remove the
stale `~/.ssh/mux-*` socket afterwards). The plain pipe works with or without
connection sharing:

```sh
cat _build/rpi2_dev/nerves/images/nerves_zenohd.fw | ssh -s 192.168.10.99 fwup
```

## BeagleBone Black (`armv7-nerves-linux-gnueabihf`)

BBB needs a 32-bit armv7 hard-float binary — a different triple from the
aarch64 boards above, so `zenohd` had to be cross-built from source instead
of reused.

1. **Install Rust + the armv7 target** (nothing Rust-related was on this
   machine beforehand):
   ```sh
   brew install rustup
   rustup-init -y --default-toolchain stable --profile minimal   # or `rustup toolchain install stable`
   rustup target add armv7-unknown-linux-gnueabihf
   ```
2. **Fetch the Nerves toolchain for BBB** — this is what actually links the
   binary, so it matches the exact glibc/kernel headers the BBB Nerves system
   ships (not a generic armv7 cross toolchain):
   ```sh
   MIX_TARGET=bbb mix deps.get
   # downloads nerves_toolchain_armv7_nerves_linux_gnueabihf to ~/.nerves/artifacts/
   ```
3. **Point cargo at that toolchain's gcc/ar** for the `armv7-unknown-linux-gnueabihf`
   Rust target, appended to `zenoh/.cargo/config.toml` (this file isn't tracked —
   `zenoh/` is a gitignored vendored checkout):
   ```toml
   [target.armv7-unknown-linux-gnueabihf]
   linker = "/Users/<you>/.nerves/artifacts/nerves_toolchain_armv7_nerves_linux_gnueabihf-darwin_arm-13.2.0/bin/armv7-nerves-linux-gnueabihf-gcc"
   ar     = "/Users/<you>/.nerves/artifacts/nerves_toolchain_armv7_nerves_linux_gnueabihf-darwin_arm-13.2.0/bin/armv7-nerves-linux-gnueabihf-ar"
   ```
4. **Cross-build `zenohd` and the storage_manager plugin** from the vendored
   `zenoh/` checkout, **in one cargo invocation**: zenohd refuses a plugin built
   with different zenoh features, and building them separately unifies the
   features differently.
   ```sh
   cd zenoh
   rustup toolchain install 1.97.1 --profile minimal -t armv7-unknown-linux-gnueabihf
   cargo build --release --target armv7-unknown-linux-gnueabihf \
     -p zenohd -p zenoh-plugin-storage-manager
   # (1.10.2: about 6 min on an M-series Mac)
   ```
5. **Verify the architecture and drop it into the overlay**:
   ```sh
   file target/armv7-unknown-linux-gnueabihf/release/zenohd
   # ELF 32-bit LSB pie executable, ARM, EABI5 version 1 (SYSV), dynamically
   # linked, interpreter /lib/ld-linux-armhf.so.3, for GNU/Linux 5.4.255
   for t in bbb rpi2; do
     mkdir -p ../rootfs_overlay-$t/usr/bin ../rootfs_overlay-$t/usr/lib/zenoh
     cp target/armv7-unknown-linux-gnueabihf/release/zenohd ../rootfs_overlay-$t/usr/bin/zenohd
     cp target/armv7-unknown-linux-gnueabihf/release/libzenoh_plugin_storage_manager.so \
       ../rootfs_overlay-$t/usr/lib/zenoh/
   done
   ```
6. **Build and check the firmware** the same way as any other target:
   ```sh
   MIX_TARGET=bbb mix deps.get
   MIX_TARGET=bbb mix firmware   # Copying rootfs_overlay: .../rootfs_overlay-bbb
   MIX_TARGET=bbb mix burn       # or mix upload for an existing device
   ```

Verified by unzipping the built `.fw` (it's a zip archive: `data/rootfs.img` is
a squashfs image), extracting `usr/bin/zenohd` with `unsquashfs`, and checking
its architecture with `file` — confirmed 32-bit ARM/EABI5, not the aarch64 one.

Host note: building/running this app locally also needs Erlang/OTP to match
the Nerves system's OTP major version (this repo pins Erlang 28 / Elixir 1.19
via `.mise.toml`) — a host/target OTP mismatch makes `mix firmware` refuse to
build with a clear error, unrelated to the architecture work above.

## NTP (`chrony`)

`rpi2`/`bbb` have no hardware RTC. The stock image's busybox `ntpd` is
client-only (`CONFIG_FEATURE_NTPD_SERVER` is off) and `nerves_time` (pulled in
by `nerves_pack`) has no server mode, so this project ships **chrony** to make
the board both keep its own clock synced *and* serve time to the LAN.

### How auto-start works (same pattern as `zenohd`)

- `lib/nerves_zenohd/application.ex` starts `chronyd` via `MuonTrap.Daemon` as
  an OTP-supervised child (`chronyd -d -f /etc/chrony.conf`, child `id:
  :chronyd_daemon`), *before* zenohd so the clock is being disciplined first.
  `-d` keeps it foreground and logs to stderr, which `MuonTrap` routes into
  `RingLogger`. If `/usr/sbin/chronyd` isn't present it logs a warning and
  skips, so a board without the binary still boots.
- It `File.mkdir_p("/run/chrony")` first — that tmpfs dir holds chrony's pidfile
  and the local `chronyc` command socket and is empty on every boot.
- `config/target.exs` sets `config :nerves_time, servers: []` so `nerves_time`'s
  busybox `ntpd` stays off and only chrony disciplines the clock. `nerves_time`'s
  boot-time clock clamp (`NervesTime.SystemTime`) and `erlinit update_clock`
  still run — complementary, they only guarantee "not decades off" before chrony
  syncs.

### What it does

Client + server, configured in `rootfs_overlay/etc/chrony.conf`:

- upstream sources: `192.168.10.1` (LAN gateway, an IP so it works before DNS)
  and `ntp.nict.jp`;
- `allow 192.168.10.0/24` + `local stratum 10` — serves the LAN, and keeps
  serving (at stratum 11) even when every upstream is unreachable;
- `makestep 1.0 3` for the large offset a RTC-less board can boot with;
- `driftfile /data/chrony.drift` (persistent), `pidfile`/socket under
  `/run/chrony`, `user root` (no `_chrony` user on Nerves), `cmdport 0`.

### File layout

- `rootfs_overlay/etc/chrony.conf` — common overlay, shipped to every target
  (inert where there's no `chronyd` binary).
- `rootfs_overlay-bbb/usr/sbin/chronyd`, `rootfs_overlay-rpi2/usr/sbin/chronyd`
  — per-target, the **same** `armv7-nerves-linux-gnueabihf` binary copied into
  both trees (identical triple), exactly like `zenohd`. Update both together.
- `rootfs_overlay-bbb/usr/bin/chronyc`, `rootfs_overlay-rpi2/usr/bin/chronyc`
  — the client, for on-device debugging (busybox has no `ss`/`netstat`).

### Cross-build

Same approach as the BeagleBone Black `zenohd` cross-build above — same Nerves
toolchain (`armv7-nerves-linux-gnueabihf`), and like `zenohd` it is **not**
fetched by `mix deps.get`; the binaries below were built and placed by hand from
a gitignored `chrony/` checkout (built from release tag `4.9`).

`mix deps.get` only downloads a stub — the real toolchain is unpacked on the
first `mix firmware`/`mix compile` for the target. Get its path afterwards:

```sh
export MIX_TARGET=rpi2
mix firmware                                   # unpacks the toolchain under ~/.nerves/artifacts
NERVES_TC=$(mix run --no-start -e 'IO.puts(System.get_env("NERVES_TOOLCHAIN"))')
export CC="$NERVES_TC/bin/armv7-nerves-linux-gnueabihf-gcc"
"$CC" --version                                # must be armv7-nerves-linux-gnueabihf-gcc, not host gcc
```

Then build chrony (its `configure` is hand-rolled; `$CC` is read from the env):

```sh
git clone https://gitlab.com/chrony/chrony.git chrony && cd chrony && git checkout 4.9
CC="$CC" ./configure --host-machine=armv7l --host-system=Linux \
  --prefix=/usr --sysconfdir=/etc \
  --without-nettle --without-nss --without-gnutls --without-tomcrypt \
  --without-libcap --without-seccomp --without-readline --without-editline --disable-rtc
grep -E '^CC[[:space:]]*=' Makefile            # sanity: the cross gcc, not "gcc"
make chronyd chronyc
file chronyd                                   # ELF 32-bit LSB ... ARM, EABI5 ... interpreter /lib/ld-linux-armhf.so.3
cd ..
for t in bbb rpi2; do
  mkdir -p rootfs_overlay-$t/usr/sbin rootfs_overlay-$t/usr/bin
  cp chrony/chronyd rootfs_overlay-$t/usr/sbin/chronyd
  cp chrony/chronyc rootfs_overlay-$t/usr/bin/chronyc
  chmod +x rootfs_overlay-$t/usr/sbin/chronyd rootfs_overlay-$t/usr/bin/chronyc
done
```

glibc note: chrony 4.9 built against this toolchain references
`__isoc23_fscanf` / `__isoc23_sscanf` / `__isoc23_strtol` at `GLIBC_2.38`.
`nerves_system_rpi2` 1.32.0 ships glibc 2.38, so it resolves — verified with
`strings ~/.nerves/artifacts/nerves_system_rpi2-portable-*/staging/lib/libc.so.6 | grep GLIBC_2.38`.
Re-check that for `bbb` (or any older system) before shipping there.

### Verify

```sh
MIX_TARGET=rpi2 mix firmware
unzip -p _build/rpi2_dev/nerves/images/nerves_zenohd.fw data/rootfs.img > /tmp/rootfs.img
unsquashfs -f -d /tmp/fwroot /tmp/rootfs.img usr/sbin/chronyd etc/chrony.conf
file /tmp/fwroot/usr/sbin/chronyd   # ELF 32-bit ARM, EABI5 — not aarch64
MIX_TARGET=rpi2 mix upload 192.168.10.99
```

On the device (IEx): `Process.whereis(:chronyd_daemon)` is a live pid;
`RingLogger.grep("chronyd")` shows startup with no `duplicate_child_name` and no
restart loop; `cmd("ps | grep ntpd")` is empty (nerves_time's ntpd is off);
`cmd("chronyc tracking")` / `cmd("chronyc sources -v")` show `192.168.10.1` and
`ntp.nict.jp`; `cmd("date")` jumps to real time within a minute or two.

To prove LAN serving, from another host on `192.168.10.0/24` run
`sntp 192.168.10.99` — it returns an offset. Cut the board's upstream
reachability and repeat: it still answers (now at stratum 11), from the
`local stratum 10` fallback.

## Targets

Nerves applications produce images for hardware targets based on the
`MIX_TARGET` environment variable. If `MIX_TARGET` is unset, `mix` builds an
image that runs on the host (e.g., your laptop). This is useful for executing
logic tests, running utilities, and debugging. Other targets are represented by
a short name like `rpi3` that maps to a Nerves system image for that platform.
All of this logic is in the generated `mix.exs` and may be customized. For more
information about targets see:

https://hexdocs.pm/nerves/supported-targets.html

## Getting Started

To start your Nerves app:
  * `export MIX_TARGET=my_target` or prefix every command with
    `MIX_TARGET=my_target`. For example, `MIX_TARGET=rpi3`
  * Install dependencies with `mix deps.get`
  * Create firmware with `mix firmware`
  * Burn to an SD card with `mix burn`

## Learn more

  * Official docs: https://hexdocs.pm/nerves/getting-started.html
  * Official website: https://nerves-project.org/
  * Forum: https://elixirforum.com/c/nerves-forum
  * Elixir Slack #nerves channel: https://elixir-slack.community/
  * Elixir Discord #nerves channel: https://discord.gg/elixir
  * Source: https://github.com/nerves-project/nerves
