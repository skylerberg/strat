# Holding the main thread

`main_thread.hold` is implemented. The compile-time check in the last
section is deferred.

## The need

A task runs on a fiber, and a fiber can continue on another thread after
each suspension. Some libraries require one certain thread. On macOS the
events of an application, `NSWindow` and `NSView` belong to the main thread.
SDL and GLFW pass that requirement on. An OpenGL context is current for one
thread on every system.

## The guarantee

```text
main_thread.hold(fn() {
  open_window()
  while is_window_open() {
    draw()
    time.sleep(frame)
  }
})
```

- The work runs on the thread that started `main`, from its first statement
  to its last, also after each suspension.
- No other task runs on that thread before the work returns. An autorelease
  pool that the work opens is therefore closed in order.
- One task holds the thread at a time. Another task that asks waits, also
  when it is cancelled.
- A hold inside a hold of the same task runs its work at once.
- The branches of a `concurrent` block inside the work are ordinary tasks.
  They run on other threads while the holder waits for them.

A program that opens an AppKit window inside a hold was tried by hand on
macOS 27 on arm64, and it worked. No test covers it.

A task can ask at any time. The thread first finishes what it runs: another
task until that task suspends, or a foreign function until it returns.

A branch that asks while its parent holds the thread waits for the parent,
and the parent waits for the branch. This is a deadlock.
`tasks.SeededTasks` reports it. The scheduler of a running program does not,
as with two tasks that wait for each other's channel.

## The mechanism

The main thread runs tasks until the root task ends. The end is a request in
a word of the root group, which the loop tests in each round. A task that
wants the thread writes its own address into that word and suspends. The
main thread leaves its loop, resumes the task, and stays with it.

The main thread resumes the task only once its state is `parked`. The request
is visible before the task has suspended, and until then the task still runs on
the thread that it asks from. Without this wait, two threads would run one task
on one stack. No test covers the rule: the window is a few steps wide, and the
native tests pass without the wait. An exhaustive model with sequential
consistency found the error. It runs a root task that joins, two tasks that ask
at once, and a waker, on two and three threads. It covers the hand-over, a held
wait with and without cancellation, the way out, and the end of the root.

When the holder suspends, the main thread keeps the holder's state at
`parking` and sleeps on a condition of its own. The state means that a wake
need not enqueue the task, because the thread that suspended it will resume
it. The holder therefore never enters the queue of ready tasks, and its wake
does not wait behind them.

### The number of running tasks

The main thread counts as blocked during a hold, so the pool runs as many other
tasks as it has workers, and the holder runs beside them. With `STRAT_WORKERS=1`,
one other task runs beside the holder.

A foreign function that blocks the holder for long counts the thread a second
time, as it does for every task. One more task runs until the function returns.
The limit of blocked threads is therefore one higher than the number of
threads.

The count begins with the request, not with the hold. A task makes its request
once no other task holds the thread. Until the main thread has finished what it
runs, the program may therefore run one task more than it has workers.

## The cost

A program that never holds the thread executes the same instructions as
before when it enqueues, takes, suspends or resumes a task, and when it
wakes a parked one. Two places differ:

- A wake that finds its task still suspending compares the task with the one
  that holds the thread. Before, it did nothing.
- The end of the program compares the root's request with one constant.

The loop that serves a holder is installed by the first hold, so a program
without one does not contain it.

## Deferred: a check at compile time

The goal is that the checker refuses a call that needs the main thread from
a task that may run elsewhere. Today such a call compiles:

```text
fn draw_all(scenes: List[Scene]) can main_thread.Hold, tasks.Run, system.foreign_io, run_forever {
  main_thread.hold(fn() {
    concurrent for scene in scenes {
      draw_window(scene)
    }
  })
}
```

Each iteration is a task of its own, so `draw_window` runs on a worker. AppKit
then stops the program or corrupts its state. A library can only compare the
thread and panic.

Two designs would refuse the call.

### A marker capability that branches do not inherit

`hold` supplies a marker, here `main_thread.held`, to its work, and
`draw_window` declares it. The body of a `concurrent` branch may use every
capability of its function except such a marker.

- **Language:** a way to declare that a capability belongs to one task, and
  the rule for branches.
- **Checker:** the rule applies where a branch's uses are compared with the
  enclosing function's.
- **Core:** the declaration of a capability needs the property. That is a
  change of the frozen form.
- **Open:** capability parameters. `tasks.with_timeout` calls its callback in
  a branch, and the callback's capabilities are a parameter. An instantiation
  with the marker must be refused, so the signature has to say that the
  parameter reaches a branch.
- **Open:** a foreign function can declare only `system.foreign_io`, `panic`
  and `run_forever`. Either it may declare the marker, or a wrapper written in
  Strat declares it and can forget to.

### A foreign function that names its thread

`foreign main_thread fn draw_window(scene: Scene)` states the requirement
where the C function is declared. The compiler makes each call a hold of its
own, or a plain call where the task already holds the thread.

- **Language:** a form of foreign function beside `nonblocking`.
- **Core:** `ForeignBinding.form` gets a variant. That is a change of the
  frozen form.
- **Lowering:** the call suspends the task. The function then needs a
  capability of the scheduler, which a foreign function cannot declare today.
- **Open:** another task may use the thread between two calls. A sequence such
  as making a context current and drawing with it still needs `hold`.
- **Open:** the example above would compile and deadlock, because the parent
  holds the thread while it waits for the branch. This design makes a call on
  the wrong thread impossible, but it does not replace the first one.

### Why it waits

The check is deferred on purpose. Both designs change the language and Core,
and neither changes what `hold` does. Programs that use `hold` will show
whether calls from branches are a mistake that people make, and whether the
libraries need the first design's marker or are content with a panic. The
first design is the better starting point, since it refuses the example.
