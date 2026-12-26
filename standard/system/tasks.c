#include "tasks.strat.h"

#include "descriptors.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stddef.h>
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

struct group {
  pthread_mutex_t lock;
  uint64_t words[];
};

struct wait_slot {
  pthread_mutex_t lock;
  uint64_t prepared;
};

static pthread_mutex_t wait_slots_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct wait_slot wait_slots[WAIT_SLOTS];
static uint64_t *pending_signals;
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

#define LOCK(name) \
  static pthread_mutex_t name##_mutex = PTHREAD_MUTEX_INITIALIZER; \
  bool lock_##name(void) { return pthread_mutex_lock(&name##_mutex) == 0; } \
  bool unlock_##name(void) { return pthread_mutex_unlock(&name##_mutex) == 0; }
#define CONDITION(name) \
  static pthread_cond_t name##_condition = PTHREAD_COND_INITIALIZER; \
  bool signal_##name(void) { return pthread_cond_signal(&name##_condition) == 0; } \
  bool await_##name(void) { return pthread_cond_wait(&name##_condition, &name##_mutex) == 0; }

LOCK(pool)
LOCK(monitor)
LOCK(main_thread)
LOCK(interrupter)
LOCK(timers)
LOCK(poller)
LOCK(signals)
CONDITION(pool)
CONDITION(monitor)
CONDITION(main_thread)

static uint64_t held_task;

void change_held_task(uint64_t task) { __atomic_store_n(&held_task, task, __ATOMIC_SEQ_CST); }

bool is_held_task(uint64_t task) { return __atomic_load_n(&held_task, __ATOMIC_SEQ_CST) == task; }

void rouse_held_task(uint64_t task) {
  if (is_held_task(task) && !(lock_main_thread() && signal_main_thread() && unlock_main_thread())) abort();
}

bool broadcast_pool(void) { return pthread_cond_broadcast(&pool_condition) == 0; }

static void prepare_wait_slot(struct wait_slot *slot) {
  if (pthread_mutex_lock(&wait_slots_mutex) != 0) abort();
  if (!slot->prepared) {
    if (pthread_mutex_init(&slot->lock, NULL) != 0) abort();
    __atomic_store_n(&slot->prepared, 1, __ATOMIC_RELEASE);
  }
  if (pthread_mutex_unlock(&wait_slots_mutex) != 0) abort();
}

bool lock_wait_slot(uint64_t index) {
  struct wait_slot *slot = &wait_slots[index % WAIT_SLOTS];
  if (!__atomic_load_n(&slot->prepared, __ATOMIC_ACQUIRE)) prepare_wait_slot(slot);
  return pthread_mutex_lock(&slot->lock) == 0;
}

bool unlock_wait_slot(uint64_t index) { return pthread_mutex_unlock(&wait_slots[index % WAIT_SLOTS].lock) == 0; }

static void create_caller_key(void) {
  if (pthread_key_create(&caller_key, NULL) != 0) abort();
}

uint64_t find_caller_words(uint64_t count) {
  if (pthread_once(&caller_once, create_caller_key) != 0) abort();
  uint64_t *words = pthread_getspecific(caller_key);
  if (words == NULL) {
    words = calloc(count, sizeof *words);
    if (words == NULL || pthread_setspecific(caller_key, words) != 0) abort();
  }
  return (uint64_t)(uintptr_t)words;
}

static struct group *find_group(uint64_t words) {
  return (struct group *)(uintptr_t)(words - offsetof(struct group, words));
}

bool lock_group(uint64_t group) { return pthread_mutex_lock(&find_group(group)->lock) == 0; }

bool unlock_group(uint64_t group) { return pthread_mutex_unlock(&find_group(group)->lock) == 0; }

uint64_t allocate_group(uint64_t word_count) {
  struct group *group = calloc(1, sizeof *group + word_count * sizeof *group->words);
  if (group == NULL) return 0;
  if (pthread_mutex_init(&group->lock, NULL) == 0) return (uint64_t)(uintptr_t)group->words;
  free(group);
  return 0;
}

void release_group(uint64_t address) {
  struct group *group = find_group(address);
  pthread_mutex_destroy(&group->lock);
  free(group);
}

uint64_t allocate_words(uint64_t count) { return (uint64_t)(uintptr_t)calloc(count, sizeof(uint64_t)); }

void release_words(uint64_t words) { free((void *)(uintptr_t)words); }

uint64_t current_thread(void) { return (uint64_t)(uintptr_t)pthread_self(); }

uint64_t find_fiber_owner(void) { return strat_runtime_fiber_owner(); }

void adopt_fiber(uint64_t fiber, uint64_t owner) { strat_runtime_fiber_adopt(fiber, owner); }

uint64_t adopt_running_fiber(uint64_t owner) { return strat_runtime_fiber_adopt_root(owner); }

bool resume_fiber(uint64_t fiber) { return strat_runtime_fiber_resume(fiber) != 0; }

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

static strat_callback_uint64_nothing holder;

void install_holder(strat_callback_uint64_nothing hold) { holder = hold; }

void call_holder(uint64_t task) { holder.call(holder.context, task); }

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
  __atomic_fetch_or(__atomic_load_n(&pending_signals, __ATOMIC_ACQUIRE), UINT64_C(1) << number, __ATOMIC_SEQ_CST);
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

uint64_t handle_signals(uint64_t wanted, uint64_t pending) {
  __atomic_store_n(&pending_signals, (uint64_t *)(uintptr_t)pending, __ATOMIC_RELEASE);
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
