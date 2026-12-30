#include "root.strat.h"

struct invocation {
  strat_callback_int32_int32 callback;
  int32_t first;
  int32_t second;
  void *root;
};

static void invoke_first(struct invocation *call) {
  call->first = call->callback.call(call->callback.context, 19);
}

static void invoke_second(struct invocation *call) {
  call->second = call->callback.call(call->callback.context, 23);
}

#ifdef _WIN32
#include <windows.h>

static VOID WINAPI on_fiber(void *context) {
  struct invocation *call = context;
  invoke_first(call);
  SwitchToFiber(call->root);
}

static DWORD WINAPI run(void *context) {
  struct invocation *call = context;
  call->root = ConvertThreadToFiberEx(NULL, FIBER_FLAG_FLOAT_SWITCH);
  if (!call->root) return 1;
  void *fiber = CreateFiberEx(0, 0, FIBER_FLAG_FLOAT_SWITCH, on_fiber, call);
  if (!fiber) return 1;
  SwitchToFiber(fiber);
  DeleteFiber(fiber);
  invoke_second(call);
  return ConvertFiberToThread() ? 0 : 1;
}
#else
#include <pthread.h>

static void *run(void *context) {
  invoke_first(context);
  invoke_second(context);
  return NULL;
}
#endif

int32_t on_host_thread(strat_callback_int32_int32 callback) {
  struct invocation call = {.callback = callback};
#ifdef _WIN32
  HANDLE thread = CreateThread(NULL, 0, run, &call, 0, NULL);
  if (!thread) return -1;
  DWORD status = 1;
  BOOL ended = WaitForSingleObject(thread, INFINITE) == WAIT_OBJECT_0 && GetExitCodeThread(thread, &status);
  CloseHandle(thread);
  if (!ended || status != 0) return -1;
#else
  pthread_t thread;
  if (pthread_create(&thread, NULL, run, &call) != 0 || pthread_join(thread, NULL) != 0) return -1;
#endif
  return call.first + call.second;
}
