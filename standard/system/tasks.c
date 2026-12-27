#include "tasks.strat.h"

#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>

void strat_runtime_install_hooks(const void *hooks);

static uint64_t *pending_signals;
static sigset_t signal_set;
static int signal_reader = -1, signal_writer = -1;

void install_hooks(strat_callback_nothing finish, strat_callback_nothing begin, strat_callback_nothing end,
                   strat_callback_uint64_bool_nothing finish_root) {
  const struct {
    strat_callback_nothing finish, begin, end;
    strat_callback_uint64_bool_nothing finish_root;
  } hooks = { finish, begin, end, finish_root };
  strat_runtime_install_hooks(&hooks);
}

static strat_callback_nothing threads[3];

void install_threads(strat_callback_nothing worker, strat_callback_nothing monitor, strat_callback_nothing event_poller) {
  threads[0] = worker;
  threads[1] = monitor;
  threads[2] = event_poller;
}

bool start_thread(uint64_t role) {
  strat_callback_nothing body = threads[role];
  pthread_t thread;
  return pthread_create(&thread, NULL, (void *(*)(void *))body.call, body.context) == 0 && pthread_detach(thread) == 0;
}

static void ignore_interrupt(int number) { (void)number; }

bool handle_interrupts(void) {
  struct sigaction action = { .sa_handler = ignore_interrupt };
  sigemptyset(&action.sa_mask);
  return sigaction(SIGURG, &action, NULL) == 0;
}

static void record_signal(int number) {
  int saved = errno;
  __atomic_fetch_or(__atomic_load_n(&pending_signals, __ATOMIC_ACQUIRE), UINT64_C(1) << number, __ATOMIC_SEQ_CST);
  ssize_t written = write(signal_writer, "", 1);
  (void)written;
  errno = saved;
}

void install_signal_pipe(int32_t reader, int32_t writer) {
  sigemptyset(&signal_set);
  signal_reader = reader;
  signal_writer = writer;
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
