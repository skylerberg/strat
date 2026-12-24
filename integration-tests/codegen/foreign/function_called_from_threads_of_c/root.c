#include "root.strat.h"

#include <pthread.h>
#include <stddef.h>

enum { THREADS = 8 };

struct call {
  strat_callback_int32_int32 measure;
  int32_t argument, result;
};

static void *run_call(void *argument) {
  struct call *call = argument;
  call->result = call->measure.call(call->measure.context, call->argument);
  return NULL;
}

int32_t sum_on_threads(strat_callback_int32_int32 measure) {
  pthread_t threads[THREADS];
  struct call calls[THREADS];
  int32_t sum = 0;
  for (int32_t index = 0; index < THREADS; index++) {
    calls[index] = (struct call){ .measure = measure, .argument = index };
    if (pthread_create(&threads[index], NULL, run_call, &calls[index]) != 0) return -1;
  }
  for (int32_t index = 0; index < THREADS; index++) {
    if (pthread_join(threads[index], NULL) != 0) return -1;
    sum += calls[index].result;
  }
  return sum;
}
