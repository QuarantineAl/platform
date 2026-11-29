# VM sizing and provisioning

How to size an Incus VM for this platform, how to change one that is already
running, and the handful of things that bite if you do it the obvious way.

The typical failure it guards against: a busy app container is killed
mid-request because its memory ceiling is too low and the VM has no swap, so
memory pressure goes straight to a SIGKILL instead of slowing things down.
Where a figure below is a guess, it says so.

- [The short version](#the-short-version)
- [The host](#the-host)
- [How to size a VM](#how-to-size-a-vm)
- [Creating a new VM](#creating-a-new-vm)
- [Changing an existing VM's memory](#changing-an-existing-vms-memory)
- [Guest setup checklist](#guest-setup-checklist)
- [Things that bite](#things-that-bite)
- [Open items](#open-items)

## The short version

| | Minimum | Recommended |
|---|---|---|
| RAM | `2.5 GiB + Σ app ceilings − swap` | `2.5 GiB + Σ app ceilings`, in RAM alone |
| Swap | **4 GiB, never zero** | 4–8 GiB |
| vCPU | 4 | 4, or 6–8 for many busy apps |
| Disk | 100 GiB | 150–200 GiB on a host that also builds images |

`Σ app ceilings` is the sum of every container `mem_limit` on that VM,
counting each open PR sandbox as another copy of its app.

For example, if QualiSoft's prod runs `billing` with a 2700 MiB limit and
three other apps with 1800 MiB each:

```
2700 + 1800 + 1800 + 1800  = 8100 MiB of ceilings
                    + 2500 = 10600 MiB ≈ 10.4 GiB
```

So that prod should get **12 GiB** for the recommended tier. It may survive
on 8 GiB, because ceilings are not reservations, but only until several apps
are busy at once.

## The host

If your servers are Incus/LXD (QEMU) virtual machines sharing one
hypervisor host, as in the examples on this page, then before growing a
VM add up what is already committed on the host: every VM's full
`limits.memory` (see [Things that bite](#things-that-bite) for why), the
host's own containers and daemons, and the kernel. Leave room on top:

- a **page-cache floor** of a few GiB, because the VM disk images, Docker's
  overlay2 and the volumes usually share one filesystem, and squeezing the
  cache to zero slows every VM's disk I/O;
- **burst reserve** for host services, especially any that have no memory
  limit (a local model server, for example, can take 4–8 GiB in one go).

**What breaks first if you overshoot**, in order:

1. Page cache evicts — host and VM disk latency rises.
2. The host starts swapping VM RAM. This is a cliff, not a slope; see
   [Things that bite](#things-that-bite).
3. The host OOM killer fires **and it kills QEMU.** QEMU processes usually
   carry the highest `oom_score` on the box, and nothing protects them
   unless `incus.service` has a memory limit. That is a hard power-off of
   every VM at once, not a container kill.

## How to size a VM

```
VM RAM  ≥  baseline + Σ app ceilings − swap
```

**Baseline is 2.5 GiB.** Measured on a prod VM, it is everything that is not
an application container:

| | MiB |
|---|---|
| Platform containers (traefik, postgres, zitadel ×2, searxng, portainer, runner, oauth2-proxies) | 1280 |
| `dockerd` + `containerd` anon + init/user slices | ~1030 |
| Unreclaimable slab + page tables | ~200 |
| **Baseline** | **~2510** |

Read that as a floor that grows with the platform, not a constant. Note that
`containerd.service` can show ~1.9 GiB of `memory.current`, but most of it is
reclaimable page cache for unpacked image layers — do not budget it as anon.

**Σ app ceilings** is a sum of `mem_limit` values, so it is the *theoretical*
simultaneous peak. Real load is lower, which is why a VM can run
oversubscribed. Which of the two numbers your RAM should cover is the whole
distinction between the two tiers:

- **Minimum** — RAM covers the realistic concurrent peak, swap covers the
  theoretical one. The VM works; it will swap during a broad peak, and a
  request takes a one-off hiccup rather than dying.
- **Recommended** — RAM covers `baseline + Σ ceilings` on its own. Nothing
  swaps in normal operation and swap is purely a crash-avoidance backstop.

### vCPU

4 is enough for most environments. Apps that mostly wait on network calls
use very little CPU; builds are the real load. Two VMs at 4 vCPU each on a
16-thread host is comfortable; oversubscribing is fine for I/O-bound work.

One coupling to know about: a container's CPU quota also decides its memory
appetite, because Node reads the cgroup quota in `os.availableParallelism()`
and JS toolchains size worker pools from it. **Giving a VM more vCPU raises the
memory ceiling its containers need**, unless those containers pin `cpus`.
Verified: uncapped reports 4, `--cpus 2` reports 2, `--cpus 1.5` reports 1.

### Disk

Image layers and build cache grow without bound on a VM that also runs a CI
runner (several GiB of reclaimable build cache in `docker system df` is
normal). 100 GiB minimum, 150–200 GiB where builds happen.

## Creating a new VM

If you already have a VM, read its config first and copy from it rather than
from this document — it is the live source of truth:

```bash
sudo incus config show prod --expanded
```

```bash
sudo incus remote list && sudo incus image list images: ubuntu/24.04 type=virtual-machine
```

Then launch, sizing per [How to size a VM](#how-to-size-a-vm):

```bash
sudo incus launch images:ubuntu/24.04 NAME --vm -c limits.cpu=4 -c limits.memory=12GiB -d root,size=150GiB
```

`limits.memory` is what becomes QEMU's `-m`, and it is the one value you cannot
raise later without a stop/start — so err high at creation time. Lowering it
later is live and free.

Then work through the [guest setup checklist](#guest-setup-checklist).

## Changing an existing VM's memory

**Growing needs a stop/start. Shrinking is live.** This asymmetry is the single
most important thing on this page, and it is not obvious from the CLI.

Incus 6.0.0 changes a running VM's memory by driving QEMU's **virtio-balloon**
over QMP. A balloon can only inflate — that is, take memory *away* from the
guest, down from the boot-time `-m`. It can never exceed it. `virtio-mem`, the
device that could hot-add memory, is **absent**: not merely unconfigured, the
string does not appear in the `incusd` binary at all. There are no DIMM hotplug
slots either. And `limits.memory.hotplug` does not exist in this version —
the complete set of keys is `limits.memory`, `.enforce`, `.hugepages`, `.swap`
and `.swap.priority`.

So:

- `sudo incus config set prod limits.memory 12GiB` on a **running** 8 GiB VM
  cannot deliver 12 GiB. Incus asks the balloon for a size QEMU clamps to
  8 GiB, the poll loop never sees the target, and after ~5 s you get
  `Failed setting memory to 12288MiB (currently 8192MiB) as it was taking too long`.
  The guest stays where it was.
- **A `reboot` from inside the guest does not help.** Same QEMU process, same
  `-m`. It has to be `incus stop` + `incus start`, which re-renders
  `qemu.conf`.
- Shrinking *does* apply live, which is a useful lever: live-shrink `dev` to
  hand RAM back to the host, then stop/start `prod` larger.

### Growing (needs an outage)

```bash
sudo incus config get prod limits.memory
```

```bash
sudo incus stop prod --timeout 180 && sudo incus config set prod limits.memory 12GiB && sudo incus start prod
```

Everything on the VM comes back by itself — `docker.service` is enabled and
every container is `restart: unless-stopped` or `always`. What does *not*
survive is any request in flight, so drain first if you can.

Verify from the host and then from inside the guest:

```bash
grep -E 'MemTotal|MemFree|MemAvailable|Shmem' /proc/meminfo && free -h
```

```bash
ssh root@<prod-server> 'head -4 /proc/meminfo; free -h; docker ps --format "{{.Names}}\t{{.Status}}" | column -t; systemctl --failed'
```

Expect `MemTotal` ≈ 12,290,000–12,600,000 kB at 12 GiB — the guest loses ~290
MB of the nominal figure to e820-reserved regions (an 8 GiB guest shows about
8,102,648 kB out of 8,388,608 kB).

### Shrinking (live)

```bash
sudo incus config set dev limits.memory 6GiB
```

Applies immediately; the balloon inflates and QEMU `MADV_DONTNEED`s the freed
memfd pages, so host RSS drops within seconds. Reversible the same way, as long
as you stay at or below the boot-time `-m`.

### Rolling back

```bash
sudo incus stop prod --timeout 180 && sudo incus config set prod limits.memory 8GiB && sudo incus start prod
```

## Guest setup checklist

Everything here is inside the VM.

**1. Swap. Never skip this.** It is the difference between "a request takes a
one-off hiccup" and "the kernel kills the process".

```bash
sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile && echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

4 GiB is sized against a worst-case overshoot of one busy container. Note
that for **VM** instances this is a guest-side swapfile —
`limits.memory.swap` is a container-instance key and does nothing here.

Why it matters: without swap, a container's anonymous memory (its heap)
cannot be moved out of RAM. When it reaches its ceiling, the only memory the
kernel can reclaim is the container's page cache, which is usually small. The
kernel scans, finds too little to free, gives up and kills the process. With
swap, the same pressure makes things slower instead of killing them.

Workloads that spend most of their time waiting swap well: at any instant
most of their heap is cold, and faulting 100 MB back on NVMe takes about
2 s once.

**2. Confirm cgroup v2 with swap accounting**, which is what makes container
`memswap_limit` mean anything:

```bash
stat -fc %T /sys/fs/cgroup && docker info --format '{{.CgroupVersion}} {{.CgroupDriver}} {{range .Warnings}}{{println .}}{{end}}'
```

Expect `cgroup2fs`, version 2, driver `systemd`, and no swap-limit warning.

**3. Optional: correct the disk's rotational flag.** The guest sees
`/dev/sda` as rotational because virtio does not pass the hint through. If
the real backing is an SSD or NVMe, this makes the kernel needlessly
conservative about swap readahead:

```bash
echo 'w /sys/block/sda/queue/rotational - - - - 0' | sudo tee /etc/tmpfiles.d/rotational.conf && sudo systemd-tmpfiles --create
```

**4. Leave `vm.swappiness` at 60** and `vm.overcommit_memory` at 0. There is no
per-cgroup swappiness in cgroup v2 (`memory.swappiness` does not exist —
Docker's `mem_swappiness` is a silent no-op), so this is a VM-wide setting and
the default is right. Be careful with `vm.overcommit_memory=2` on the host:
if its `Committed_AS` already exceeds `CommitLimit`, allocations start
failing at once.

## Things that bite

**Setting `memswap_limit` equal to `mem_limit` disables swap entirely.** It
does not cap it — runc reads equal values as an explicit instruction and writes
`memory.swap.max = 0`. So `docker update --memory 3g --memory-swap 3g`, the
obvious way to widen a ceiling during an incident, silently removes the shock
absorber at the same moment. Always set `memswap_limit` **above** `mem_limit`.

**`docker update` does not survive a redeploy.** It writes `HostConfig` on
disk, so the value survives a container restart and even a VM stop/start — but
a deploy, `quarantine start` or `compose up --force-recreate` *recreates* the
container and it reverts to the compose file. A hand-widened ceiling is a
stopgap until the repo agrees with it.

**`free -h` double-counts the VMs on the host.** `buff/cache` includes `Shmem`,
and the VMs' memfd-backed RAM *is* shmem. Real reclaimable page cache is
`Cached − Shmem + Buffers`, often far less than the column shows.
`MemAvailable` is trustworthy: it correctly excludes shmem.

**A VM never gives memory back on its own.** memfd pages stay resident once
faulted, so a guest with plenty of internal `MemFree` still costs the host
its full `-m`. Plan for the whole `-m` of every VM as permanently resident.
The balloon is the only thing that returns it.

**Swapping VM RAM is a cliff, not a slope.** The guest kernel believes those
pages are DRAM and makes every scheduling and reclaim decision on that basis;
it cannot see the host-side fault, and freeing memory inside the guest does not
un-swap anything. It surfaces as unexplained multi-millisecond stalls with no
iowait and no steal to blame. Host swap often shares one filesystem with the
VM disk images and Docker's overlay2, so swap I/O contends directly with VM
disk I/O. **Budget none of the host's swap as usable VM RAM** — it buys a
degraded VM instead of a killed one, nothing more.

**`.State.OOMKilled` does not mean the container died.** It reflects a cgroup
OOM *event*, and stays `true` on a container that is still running happily. The
counters are the real record:

```bash
docker inspect -f '{{.Id}}' CONTAINER | xargs -I{} cat /sys/fs/cgroup/system.slice/docker-{}.scope/memory.events
```

`oom_kill` counts kills. A large `max` means the container is living *at* its
ceiling even when nothing is being killed — a sizing problem rather than a
runaway process.

**Do not size containers off `docker stats` or `memory.current`.** Both count
page cache the cgroup can reclaim under pressure. Worse, file-backed pages are
charged to whoever touched them first — `containerd.service`, which unpacked the
image — so `file_mapped` can read 0 in an app's cgroup while per-task
`rss_file` sums to hundreds of MiB. Size off `anon`.

## Open items

- **PR sandboxes take the compose defaults** of their app, with no per-PR
  scaling. Two open sandboxes plus the persistent instance triple that app's
  ceiling. Give the app smaller limits for sandboxes where the sandbox is
  brought up (`QuarantineAl/.github`'s `pr-sandbox-up.yml`).
- **Host containers and services often have no memory limit**, and neither
  `incus.service` nor `docker.service` has `MemoryMax` by default. Any one of
  them can consume the box, and the OOM killer will then pick QEMU over the
  offender. Capping them is worth more than the raw GiB it would reclaim.
- **Nothing in this repo provisions a VM.** There is no code that sizes
  them, configures guest swap, or sets sysctls. This document is the
  substitute for that automation.
