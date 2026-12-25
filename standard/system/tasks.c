#include "tasks.strat.h"

#include "descriptors.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/event.h>
#else
#include <sys/epoll.h>
#include <sys/timerfd.h>
#endif

uint64_t strat_runtime_fiber_owner(void);
void strat_runtime_fiber_adopt(uint64_t fiber, uint64_t owner);
int32_t strat_runtime_fiber_resume(uint64_t fiber);
void strat_runtime_fiber_suspend(void);
void strat_runtime_enter_thread(void);
int32_t strat_runtime_is_testing(void);
uint64_t strat_runtime_fiber_adopt_root(uint64_t owner);
void strat_runtime_install_hooks(const void *hooks);

enum { WAIT_SLOTS = 1024, EVENTS = 64, TIMER_EVENT = 1, SIGNAL_EVENT = 2, READABLE = 1, WRITABLE = 2 };

struct storage {
  void *buffer;
  uint64_t length, capacity;
};

struct links {
  uint64_t next, incoming;
};

struct task {
  uint64_t fiber, group, next, cancellable, thread, blocking_depth, timer_position, state, parked_slot, awaited_key;
  struct links siblings, waiters;
};

struct group {
  pthread_mutex_t lock;
  uint64_t cancelled, ended, parent, tasks, children, joiner, stopped;
  struct links siblings, interrupted;
};

struct caller {
  uint64_t since, next, listed;
};

struct wait_slot {
  pthread_mutex_t lock;
  uint64_t wakes, first, last, prepared;
};

static pthread_mutex_t pool_mutex = PTHREAD_MUTEX_INITIALIZER, monitor_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t interrupter_mutex = PTHREAD_MUTEX_INITIALIZER, timer_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t poller_mutex = PTHREAD_MUTEX_INITIALIZER, signals_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t pool_condition = PTHREAD_COND_INITIALIZER, monitor_condition = PTHREAD_COND_INITIALIZER;
static uint64_t started_pool, workers = 1, threads = 1, active = 1, blocked, first, last, runnable;
static uint64_t started_monitor, asleep = 1, callers, clock_tick = 1;
static uint64_t interrupted_groups, pending_interrupt, started_poller, started_signals, handled_signals;
static uint64_t pending_signals;
static struct storage timer_heap;
static pthread_mutex_t wait_slots_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct wait_slot wait_slots[WAIT_SLOTS];
static pthread_once_t caller_once = PTHREAD_ONCE_INIT;
static pthread_key_t caller_key;
static sigset_t signal_set;
static struct event {
  uint64_t key, readiness;
} ready_events[EVENTS];
static int signal_reader = -1, signal_writer = -1, poller = -1;
#ifndef __APPLE__
static int timer = -1;
#endif

#define GLOBAL(name, variable) \
  uint64_t name(void) { return (uint64_t)(uintptr_t)&variable; }
#define FIELD(name, record, field) \
  uint64_t name(uint64_t base) { return (uint64_t)(uintptr_t)&((struct record *)(uintptr_t)base)->field; }

GLOBAL(pool_lock, pool_mutex)
GLOBAL(pool_wake, pool_condition)
GLOBAL(pool_started, started_pool)
GLOBAL(pool_workers, workers)
GLOBAL(thread_count, threads)
GLOBAL(active_count, active)
GLOBAL(blocked_count, blocked)
GLOBAL(first_ready, first)
GLOBAL(last_ready, last)
GLOBAL(has_ready, runnable)
GLOBAL(monitor_lock, monitor_mutex)
GLOBAL(monitor_wake, monitor_condition)
GLOBAL(monitor_started, started_monitor)
GLOBAL(monitor_asleep, asleep)
GLOBAL(tick_count, clock_tick)
GLOBAL(first_caller, callers)
GLOBAL(interrupter_lock, interrupter_mutex)
GLOBAL(interrupter_groups, interrupted_groups)
GLOBAL(interrupt_pending, pending_interrupt)
GLOBAL(timer_lock, timer_mutex)
GLOBAL(timer_storage, timer_heap)
GLOBAL(poller_lock, poller_mutex)
GLOBAL(poller_started, started_poller)
GLOBAL(signals_lock, signals_mutex)
GLOBAL(signals_started, started_signals)
GLOBAL(signals_handled, handled_signals)
GLOBAL(signals_pending, pending_signals)

FIELD(task_group, task, group)
FIELD(task_next, task, next)
FIELD(task_cancellable, task, cancellable)
FIELD(task_thread, task, thread)
FIELD(task_blocking_depth, task, blocking_depth)
FIELD(task_timer_position, task, timer_position)
FIELD(task_state, task, state)
FIELD(task_parked_slot, task, parked_slot)
FIELD(task_awaited_key, task, awaited_key)
FIELD(task_siblings, task, siblings)
FIELD(task_waiters, task, waiters)
FIELD(group_lock, group, lock)
FIELD(group_cancelled, group, cancelled)
FIELD(group_ended, group, ended)
FIELD(group_parent, group, parent)
FIELD(group_tasks, group, tasks)
FIELD(group_children, group, children)
FIELD(group_joiner, group, joiner)
FIELD(group_stopped, group, stopped)
FIELD(group_siblings, group, siblings)
FIELD(group_interrupted, group, interrupted)
FIELD(link_next, links, next)
FIELD(link_incoming, links, incoming)
FIELD(caller_since, caller, since)
FIELD(caller_next, caller, next)
FIELD(caller_listed, caller, listed)
FIELD(wait_slot_lock, wait_slot, lock)
FIELD(wait_slot_wakes, wait_slot, wakes)
FIELD(wait_slot_first, wait_slot, first)
FIELD(wait_slot_last, wait_slot, last)

static void prepare_wait_slot(struct wait_slot *slot) {
  if (pthread_mutex_lock(&wait_slots_mutex) != 0) abort();
  if (!slot->prepared) {
    if (pthread_mutex_init(&slot->lock, NULL) != 0) abort();
    __atomic_store_n(&slot->prepared, 1, __ATOMIC_RELEASE);
  }
  if (pthread_mutex_unlock(&wait_slots_mutex) != 0) abort();
}

uint64_t select_wait_slot(uint64_t hash) {
  struct wait_slot *slot = &wait_slots[hash % WAIT_SLOTS];
  if (!__atomic_load_n(&slot->prepared, __ATOMIC_ACQUIRE)) prepare_wait_slot(slot);
  return (uint64_t)(uintptr_t)slot;
}

static void create_caller_key(void) {
  if (pthread_key_create(&caller_key, NULL) != 0) abort();
}

uint64_t current_caller(void) {
  if (pthread_once(&caller_once, create_caller_key) != 0) abort();
  struct caller *caller = pthread_getspecific(caller_key);
  if (caller == NULL) {
    caller = calloc(1, sizeof *caller);
    if (caller == NULL || pthread_setspecific(caller_key, caller) != 0) abort();
  }
  return (uint64_t)(uintptr_t)caller;
}

uint64_t load(uint64_t address) { return __atomic_load_n((uint64_t *)(uintptr_t)address, __ATOMIC_SEQ_CST); }

uint64_t exchange(uint64_t address, uint64_t desired) {
  return __atomic_exchange_n((uint64_t *)(uintptr_t)address, desired, __ATOMIC_SEQ_CST);
}

bool replace(uint64_t address, uint64_t expected, uint64_t desired) {
  return __atomic_compare_exchange_n((uint64_t *)(uintptr_t)address, &expected, desired, false, __ATOMIC_SEQ_CST,
                                     __ATOMIC_SEQ_CST);
}

bool lock_mutex(uint64_t mutex) { return pthread_mutex_lock((pthread_mutex_t *)(uintptr_t)mutex) == 0; }

bool unlock_mutex(uint64_t mutex) { return pthread_mutex_unlock((pthread_mutex_t *)(uintptr_t)mutex) == 0; }

bool signal_condition(uint64_t condition) { return pthread_cond_signal((pthread_cond_t *)(uintptr_t)condition) == 0; }

bool broadcast_condition(uint64_t condition) {
  return pthread_cond_broadcast((pthread_cond_t *)(uintptr_t)condition) == 0;
}

bool wait_on_condition(uint64_t condition, uint64_t mutex) {
  return pthread_cond_wait((pthread_cond_t *)(uintptr_t)condition, (pthread_mutex_t *)(uintptr_t)mutex) == 0;
}

uint64_t allocate_group(void) {
  struct group *group = calloc(1, sizeof *group);
  if (group == NULL) return 0;
  if (pthread_mutex_init(&group->lock, NULL) == 0) return (uint64_t)(uintptr_t)group;
  free(group);
  return 0;
}

void release_group(uint64_t address) {
  struct group *group = (struct group *)(uintptr_t)address;
  pthread_mutex_destroy(&group->lock);
  free(group);
}

uint64_t allocate_task(uint64_t fiber, uint64_t group) {
  struct task *task = calloc(1, sizeof *task);
  if (task == NULL) return 0;
  task->fiber = fiber;
  task->group = group;
  strat_runtime_fiber_adopt(fiber, (uint64_t)(uintptr_t)task);
  return (uint64_t)(uintptr_t)task;
}

uint64_t allocate_root(uint64_t group) {
  struct task *task = calloc(1, sizeof *task);
  if (task == NULL) return 0;
  task->group = group;
  task->thread = (uint64_t)(uintptr_t)pthread_self();
  return (uint64_t)(uintptr_t)task;
}

bool adopt_running_fiber(uint64_t address) {
  struct task *task = (struct task *)(uintptr_t)address;
  task->fiber = strat_runtime_fiber_adopt_root(address);
  return task->fiber != 0;
}

void release_task(uint64_t address) { free((struct task *)(uintptr_t)address); }

uint64_t current_task(void) { return strat_runtime_fiber_owner(); }

bool resume_task(uint64_t address) {
  struct task *task = (struct task *)(uintptr_t)address;
  __atomic_store_n(&task->thread, (uint64_t)(uintptr_t)pthread_self(), __ATOMIC_SEQ_CST);
  if (strat_runtime_fiber_resume(task->fiber)) return true;
  free(task);
  return false;
}

void suspend_task(void) { strat_runtime_fiber_suspend(); }

void install_hooks(strat_callback_nothing finish, strat_callback_nothing begin, strat_callback_nothing end,
                   strat_callback_uint64_bool_nothing finish_root) {
  const struct {
    strat_callback_nothing finish, begin, end;
    strat_callback_uint64_bool_nothing finish_root;
  } hooks = { finish, begin, end, finish_root };
  strat_runtime_install_hooks(&hooks);
}

bool is_testing(void) { return strat_runtime_is_testing() != 0; }

static strat_callback_nothing worker_body, monitor_body, poller_body;
static strat_callback_int32_uint64_bool_uint64_bool_uint64_int32 waiter;
static int has_callbacks;
static pthread_mutex_t callbacks_mutex = PTHREAD_MUTEX_INITIALIZER;

void install_callbacks(strat_callback_nothing worker, strat_callback_nothing monitor, strat_callback_nothing event_poller,
                       strat_callback_int32_uint64_bool_uint64_bool_uint64_int32 descriptor_waiter) {
  if (pthread_mutex_lock(&callbacks_mutex) != 0) abort();
  if (!has_callbacks) {
    worker_body = worker;
    monitor_body = monitor;
    poller_body = event_poller;
    waiter = descriptor_waiter;
    has_callbacks = 1;
  }
  if (pthread_mutex_unlock(&callbacks_mutex) != 0) abort();
}

int32_t call_descriptor_waiter(int32_t descriptor, uint64_t key, bool writing, uint64_t ticket, bool has_limit,
                               uint64_t limit) {
  return waiter.call(waiter.context, descriptor, key, writing, ticket, has_limit, limit);
}

static void *run_thread(void *argument) {
  const strat_callback_nothing *body = argument;
  sigset_t masked;
  sigfillset(&masked);
  static const int received[] = { SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGURG };
  for (size_t index = 0; index < sizeof received / sizeof *received; index++) sigdelset(&masked, received[index]);
  pthread_sigmask(SIG_SETMASK, &masked, NULL);
  strat_runtime_enter_thread();
  body->call(body->context);
  return NULL;
}

static bool start_thread(strat_callback_nothing *body) {
  pthread_t thread;
  return pthread_create(&thread, NULL, run_thread, body) == 0 && pthread_detach(thread) == 0;
}

bool start_worker(void) { return start_thread(&worker_body); }

bool start_monitor(void) { return start_thread(&monitor_body); }

bool start_poller(void) { return start_thread(&poller_body); }

void interrupt_thread(uint64_t thread) { pthread_kill((pthread_t)(uintptr_t)thread, SIGURG); }

static void ignore_interrupt(int number) { (void)number; }

bool handle_interrupts(void) {
  struct sigaction action = { .sa_handler = ignore_interrupt };
  sigemptyset(&action.sa_mask);
  return sigaction(SIGURG, &action, NULL) == 0;
}

void pause_thread(int64_t nanoseconds) {
  if (nanoseconds <= 0) return;
  struct timespec duration = {
    .tv_sec = nanoseconds / INT64_C(1000000000),
    .tv_nsec = nanoseconds % INT64_C(1000000000),
  };
  nanosleep(&duration, NULL);
}

void yield_thread(void) { sched_yield(); }

uint64_t count_usable_processors(void) {
#ifdef __linux__
  cpu_set_t usable;
  if (sched_getaffinity(0, sizeof usable, &usable) == 0) return (uint64_t)CPU_COUNT(&usable);
#endif
  long online = sysconf(_SC_NPROCESSORS_ONLN);
  return online > 0 ? (uint64_t)online : 1;
}

#ifdef __APPLE__

static bool change_events(uintptr_t identifier, int16_t filter, uint16_t flags, uint32_t filter_flags, int64_t data,
                          uint64_t key) {
  struct kevent change;
  EV_SET(&change, identifier, filter, flags, filter_flags, data, (void *)(uintptr_t)key);
  return kevent(poller, &change, 1, NULL, 0, NULL) == 0;
}

bool open_poller(void) {
  poller = kqueue();
  return poller >= 0 && fcntl(poller, F_SETFD, FD_CLOEXEC) == 0;
}

bool watch_descriptor(int32_t descriptor, uint64_t key, bool is_writing) {
  return change_events((uintptr_t)descriptor, is_writing ? EVFILT_WRITE : EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, key);
}

static bool watch_signals(void) {
  return change_events((uintptr_t)signal_reader, EVFILT_READ, EV_ADD, 0, 0, SIGNAL_EVENT);
}

bool set_timer(uint64_t deadline, uint64_t now) {
  uint64_t remaining = deadline > now ? deadline - now : 1;
  int64_t delay = remaining > (uint64_t)INT64_MAX ? INT64_MAX : (int64_t)remaining;
  return change_events(TIMER_EVENT, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_NSECONDS, delay, TIMER_EVENT);
}

int32_t await_events(uint64_t *event_count) {
  struct kevent received[EVENTS];
  int count = kevent(poller, NULL, 0, received, EVENTS, NULL);
  if (count < 0) return errno;
  for (int index = 0; index < count; index++) {
    ready_events[index] = (struct event){
      .key = (uint64_t)(uintptr_t)received[index].udata,
      .readiness = received[index].filter == EVFILT_WRITE ? WRITABLE : READABLE,
    };
  }
  *event_count = (uint64_t)count;
  return 0;
}

#else

static bool change_events(int operation, int descriptor, uint32_t interests, uint64_t key) {
  struct epoll_event event = { .events = interests, .data.u64 = key };
  return epoll_ctl(poller, operation, descriptor, &event) == 0;
}

bool open_poller(void) {
  poller = epoll_create1(EPOLL_CLOEXEC);
  if (poller < 0) return false;
  timer = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
  if (timer >= 0 && change_events(EPOLL_CTL_ADD, timer, EPOLLIN | EPOLLET, TIMER_EVENT)) return true;
  if (timer >= 0) close(timer);
  close(poller);
  timer = -1;
  poller = -1;
  return false;
}

bool watch_descriptor(int32_t descriptor, uint64_t key, bool is_writing) {
  (void)is_writing;
  uint32_t interests = EPOLLIN | EPOLLOUT | EPOLLRDHUP | EPOLLET;
  if (change_events(EPOLL_CTL_ADD, descriptor, interests, key)) return true;
  if (errno != EEXIST) return false;
  bool is_shared = key >> 63 != 0;
  return is_shared || change_events(EPOLL_CTL_MOD, descriptor, interests, key);
}

static bool watch_signals(void) { return change_events(EPOLL_CTL_ADD, signal_reader, EPOLLIN, SIGNAL_EVENT); }

bool set_timer(uint64_t deadline, uint64_t now) {
  (void)now;
  if (deadline == 0) deadline = 1;
  struct itimerspec expiry = {
    .it_value = { .tv_sec = (time_t)(deadline / 1000000000), .tv_nsec = (long)(deadline % 1000000000) },
  };
  return timerfd_settime(timer, TFD_TIMER_ABSTIME, &expiry, NULL) == 0;
}

int32_t await_events(uint64_t *event_count) {
  struct epoll_event received[EVENTS];
  int count = epoll_wait(poller, received, EVENTS, -1);
  if (count < 0) return errno;
  for (int index = 0; index < count; index++) {
    uint32_t ready = received[index].events;
    bool is_closed = (ready & (EPOLLHUP | EPOLLERR)) != 0;
    bool is_readable = is_closed || (ready & (EPOLLIN | EPOLLRDHUP)) != 0;
    bool is_writable = is_closed || (ready & EPOLLOUT) != 0;
    ready_events[index] = (struct event){
      .key = received[index].data.u64,
      .readiness = (is_readable ? READABLE : 0) | (is_writable ? WRITABLE : 0),
    };
  }
  *event_count = (uint64_t)count;
  return 0;
}

#endif

uint64_t read_event_key(uint64_t index) { return ready_events[index].key; }

uint64_t read_event_readiness(uint64_t index) { return ready_events[index].readiness; }

static void record_signal(int number) {
  int saved = errno;
  __atomic_fetch_or(&pending_signals, UINT64_C(1) << number, __ATOMIC_SEQ_CST);
  ssize_t written = write(signal_writer, "", 1);
  (void)written;
  errno = saved;
}

bool open_signal_pipe(void) {
  int ends[2];
  if (open_private_pipe(ends) != 0) return false;
  sigemptyset(&signal_set);
  for (int index = 0; index < 2; index++) {
    int flags = fcntl(ends[index], F_GETFL);
    if (flags < 0 || fcntl(ends[index], F_SETFL, flags | O_NONBLOCK) != 0) {
      close(ends[0]);
      close(ends[1]);
      return false;
    }
  }
  signal_reader = ends[0];
  signal_writer = ends[1];
  if (watch_signals()) return true;
  close(signal_reader);
  close(signal_writer);
  signal_reader = -1;
  signal_writer = -1;
  return false;
}

uint64_t handle_signals(uint64_t wanted) {
  struct sigaction action = { .sa_handler = record_signal, .sa_flags = SA_RESTART };
  sigfillset(&action.sa_mask);
  uint64_t installed = 0;
  for (int number = 1; number < 64; number++) {
    uint64_t bit = UINT64_C(1) << number;
    if ((wanted & bit) == 0 || sigaction(number, &action, NULL) != 0) continue;
    sigaddset(&signal_set, number);
    installed |= bit;
  }
  return installed;
}

void notify_poller(void) {
  ssize_t written = write(signal_writer, "", 1);
  (void)written;
}

void drain_signal_pipe(void) {
  char bytes[64];
  while (read(signal_reader, bytes, sizeof bytes) > 0) {}
}

void unblock_signals(void) { pthread_sigmask(SIG_UNBLOCK, &signal_set, NULL); }
