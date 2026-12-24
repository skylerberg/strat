#define _GNU_SOURCE
#include "owners.strat.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

enum { OWNERS = 6, THREADS = 1024, RECORD = 1008, BALANCE = 40 };

static int64_t held[OWNERS];
static int64_t *balances[THREADS];
static int thread_count;
static pthread_mutex_t threads_mutex = PTHREAD_MUTEX_INITIALIZER;

static void *sample(void *path) {
  FILE *output = fopen(path, "w");
  struct timespec start, now, pause = { .tv_nsec = 100000000 };
  clock_gettime(CLOCK_MONOTONIC, &start);
  while (output != NULL) {
    long size = 0, resident = 0;
    FILE *status = fopen("/proc/self/statm", "r");
    if (status != NULL) {
      if (fscanf(status, "%ld %ld", &size, &resident) != 2) resident = 0;
      fclose(status);
    }
    clock_gettime(CLOCK_MONOTONIC, &now);
    int known = __atomic_load_n(&thread_count, __ATOMIC_ACQUIRE);
    int64_t total = 0;
    for (int index = 0; index < known; index++) total += __atomic_load_n(balances[index], __ATOMIC_RELAXED);
    fprintf(output, "%.1f %ld %d %ld", (now.tv_sec - start.tv_sec) + (now.tv_nsec - start.tv_nsec) / 1e9,
            resident * 4096, known, (long)total);
    for (int owner = 0; owner < OWNERS; owner++) fprintf(output, " %ld", (long)__atomic_load_n(&held[owner], __ATOMIC_RELAXED));
    fputc('\n', output);
    fflush(output);
    nanosleep(&pause, NULL);
  }
  return NULL;
}

static void start_sampling(void) {
  char *path = getenv("OWNERS");
  pthread_t thread;
  if (path != NULL && pthread_create(&thread, NULL, sample, path) == 0) pthread_detach(thread);
}

static pthread_once_t sampling = PTHREAD_ONCE_INIT;

int64_t read_balance(void) {
  pthread_once(&sampling, start_sampling);
  char *thread;
  __asm__("mov %%fs:0, %0" : "=r"(thread));
  int64_t *balance = (int64_t *)(thread - RECORD + BALANCE);
  int known = __atomic_load_n(&thread_count, __ATOMIC_ACQUIRE);
  for (int index = 0; index < known; index++) if (balances[index] == balance) return *balance;
  pthread_mutex_lock(&threads_mutex);
  if (thread_count < THREADS) {
    balances[thread_count] = balance;
    __atomic_store_n(&thread_count, thread_count + 1, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&threads_mutex);
  return *balance;
}

int64_t record_owner(int32_t owner, int64_t change) {
  return __atomic_add_fetch(&held[owner], change, __ATOMIC_RELAXED);
}
