# Live images

A live image is a program that a host process maps, runs, and patches. The
host process is not implemented. This document records its protocol and the
platform behavior that the protocol relies on.

## Addresses

A patch holds absolute addresses, so a live image runs at the addresses that
the linker chose. `list_live_spaces` returns these spaces. The host can itself
be an executable that this backend rendered. On Mach-O and on arm64 ELF the live spaces
are disjoint from every address of such a host. On x86-64 they are disjoint from a host
that ends below `0x6000_0000`.

| Format | Live spaces | Constraint |
|---|---|---|
| Mach-O | `0x100_0000_0000` to `0x100_4800_0000` | The kernel reserves or occupies lower ranges |
| ELF, x86-64 | `0x6000_0000` to `0x7FFF_0000` | `Absolute32` and `Relative32` require addresses below 2 GiB |
| ELF, arm64 | `0x8000_0000` to `0xC800_0000` | A page-relative address reaches 4 GiB |

A host that cannot map a space at its address must stop. It cannot relocate
the image, because an update does not list its absolute words.

## Update format

`encode_update` writes a sequence of little-endian 64-bit words. Zero bytes pad
each byte string to a multiple of 8.

| Part | Contents |
|---|---|
| Header | The magic `STRUPDAT`, the generation, the number of patches, the number of imports |
| Patch | Address, length, bytes |
| Import | Slot address, the lengths of the library, name, and version, then the three strings |

An empty library means the system C library. An empty version means that the
import is unversioned. The generation names the state of the image that the
update changes. The host rejects an update whose generation differs from the
generation of its image, and increments its generation after it applies one.

## Order of application

The host applies an update in this order while the program runs:

1. Write the code.
2. Synchronize the instruction caches.
3. Resolve each import with `dlopen` and `dlsym`, or `dlvsym` for a versioned
   import, and write its slot.
4. Write the data.
5. Store each call slot with one atomic, release-ordered store of 8 bytes.

A thread therefore calls either the old function or the complete new one. This
holds only if new code occupies addresses that no thread can execute. The
linker must place a changed function at a fresh address, and it can reuse the
old address only after every thread has left the old function. An update does
not yet distinguish call slots from other data. The host needs that
distinction for step 5.

## macOS on arm64

- Map the code space with `MAP_JIT` and read, write, and execute protection.
- `MAP_JIT` with `MAP_FIXED` fails with `EINVAL`. Pass the address as a hint
  and check that `mmap` returns it.
- Map the data spaces with `MAP_FIXED`, without `MAP_JIT`.
- Write code between `pthread_jit_write_protect_np(0)` and
  `pthread_jit_write_protect_np(1)`. The call changes only the calling thread,
  so the other threads continue to execute.
- Call `sys_icache_invalidate` for each written range.
- A host with an ad-hoc signature needs no entitlement. A host with the
  hardened runtime needs `com.apple.security.cs.allow-jit`.

## Linux

- Create the code space with `memfd_create` and map it twice: read and write at
  any address, and read and execute at the address of the space.
- Map each fixed address with `MAP_FIXED_NOREPLACE`. It fails with `EEXIST`
  when the range is occupied.
- Write code through the first mapping. The protection of the second mapping
  never changes, so the other threads continue to execute.
- After each write, call `__builtin___clear_cache` on the executable range and
  then `membarrier` with `MEMBARRIER_CMD_PRIVATE_EXPEDITED_SYNC_CORE`. The
  process registers for that command once, when it starts.

## Evidence

C programs measured this behavior in December 2026.

| Claim | macOS 27.3, arm64 | Linux 7.0, x86-64 |
|---|---|---|
| Every live space maps at its address | 5 of 5 runs | 8 of 8 runs, in a host at a fixed address |
| A second thread calls through a slot while the host publishes 99 functions, and every call returns a valid result | One run of 100,000 calls | One run of 100,000 calls |
| Code overwritten in place executes after synchronization, on the writing thread | Yes | Yes |

On macOS, `mmap` returned the hinted address for `0x70_0000_0000`,
`0x100_0000_0000`, `0x200_0000_0000`, and `0x4000_0000_0000` in 6 of 6 runs. It
never did for `0x3_0000_0000`, `0x4_0000_0000`, or `0x8_0000_0000`. It moved a
hint of `0x20_0000_0000` to `0x70_0000_0000`, and `MAP_FIXED` in that range
failed with `EACCES`.

These claims are untested:

- Everything on arm64 Linux.
- Resolution of imports with `dlsym` and `dlvsym`.
- The entitlement of a host with the hardened runtime.
- A host that decodes and applies the output of `encode_update`.
