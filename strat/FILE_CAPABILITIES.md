# File capabilities

## Decision proposed for review

An open file carries authority to operate on its open file description.
The caller supplies authority to resolve a path. A later `provide` can
change the filesystem for a new path lookup. It cannot redirect a read,
write, seek, lock, metadata query or close on an existing file.

```text
test "a file outlives the opening scope" can panic {
  let path = files.Path.new("/log")
  var disk = files.MemoryFiles.new()
  var file = provide files.Write from mut disk {
    files.open_write(path, mode: files.WriteMode.Replace).expect("open log")
  }
  mut file.write_all("entry".bytes()).expect("write log")
  own file.close().expect("close log")
  assert disk.text(path) == Some("entry")
}
```

Today the checker requires `streams.Handles` at the write. Supplying a
second disk satisfies the checker. If both disks have issued the same
handle number, the second disk accepts the write. The
[collision test](../integration-tests/known-defects/codegen/runs/open_file_retains_its_disk.strat)
observes both inodes independently.

## Representation

A file owns the handle and retains its issuing provider. A native file
owns a descriptor. A memory file retains shared ownership of the open
file table and inode store. A simulated file retains its world, including
its clock, scheduler and fault queue. The identity of an open file
description is the pair of provider instance and local handle.

A file must survive the last reference to the filesystem outside the
file. The provider must release its reference to a closed description
even when the last path has been unlinked. A provider must never retain
a file that owns the provider.

A narrowing provider such as `FilesWithin` checks the path and forwards
the resulting file. It has no role in later handle operations.
`clone_to` reads the source through its issuing provider and authorizes
the destination through the current `files.Write`. A provider that
cannot clone across filesystems must reject the operation before it
looks up the source number in its own table.

## Language obligation

[Core effects](core/types.strat) describe the capabilities the caller
supplies. [Core providers](core/root.strat) bind a value to selected
methods inside a block. [MIR reception](mir/reception.strat) computes
the available providers from the function signature and enclosing
blocks. A returned file carries neither the enclosing block nor a loan
that could keep a mutable provider valid.

The missing distinction is between an effect supplied by a caller and
an effect bound to an owned value. A bound operation needs a checked
construction site, a retained implementation and an effect visible to
the prover. A closure can retain the implementation. Its current
function type still requires its caller to supply the effects.

The proposed change adds a bound effect to the function contract.
The checker verifies the grant when constructing the operation.
An escaping operation may retain only owned, storable captures.
The operation cannot capture a borrowed provider or a pointer to a
caller's capability table. Invocation obtains the implementation from
the value. Function coercion and generic substitution must preserve
the bound effect. A wrapper that calls a bound operation remains
effectful. The prover must reject both direct and indirect uses in
specifications. Termination and panic obligations remain explicit.

The native provider needs foreign I/O authority. A simulated world can
block or panic. A memory disk needs synchronized mutation. Granting
foreign I/O to all file callers, weakening the shared update intrinsic,
or treating the invocation as pure would violate these contracts.

## Acceptance criteria

- The [scope test](../integration-tests/known-defects/codegen/runs/open_file_needs_no_handle_provider.strat)
  and the collision test pass in the active suite.
- A reader observes truncation and growth through a second file. Rename
  and unlink preserve the open inode.
- A file opened in one world consumes that world's injected fault under
  another world's provider.
- A file opened under a path restriction cannot use its origin to
  authorize a clone destination.
- A callback cannot escape with a borrowed provider. A proof cannot
  observe file metadata through a wrapper or an indirect call.
- Native, memory and simulated files close on every exit path.
