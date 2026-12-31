#!/bin/sh
set -eu

archive=$1
case "$(uname -m)" in
  x86_64) target=linux-x86_64-musl ;;
  aarch64) target=linux-arm64-musl ;;
  *) exit 1 ;;
esac

checksum=$(sha256sum "$archive" | cut -d' ' -f1)
sh install.sh --prefix /opt/strat --archive "$archive" --sha256 "$checksum"
mkdir /tmp/static
for command in uname grep mkdir mktemp tar gzip sha256sum awk mv rm; do
  ln -s /bin/busybox.static "/tmp/static/$command"
done
PATH=/tmp/static /bin/busybox.static sh install.sh --prefix /tmp/minimal --archive "$archive" --sha256 "$checksum"
cmp /opt/strat/bin/strat /tmp/minimal/bin/strat
export PATH="/opt/strat/bin:$PATH"
test -s "/opt/strat/share/strat/standard.$target.native"
check_image() {
  readelf -l "$1" | grep -F "/lib/ld-musl-$(uname -m).so.1"
  if readelf --version-info "$1" | grep -q 'GLIBC_'; then
    echo "$1 imports a glibc version" >&2
    exit 1
  fi
}

check_image /opt/strat/bin/strat
install -m 755 "/archive/helpers-$target" /tmp/helpers
check_image /tmp/helpers
/tmp/helpers
export STRAT_CC=/nonexistent
STRAT_SOLVER=z3 strat check -C smoketest
strat test -C smoketest
strat run -C smoketest
strat build -C smoketest -o /tmp/smoke
check_image /tmp/smoke
/tmp/smoke

export STRAT_CC=clang
strat test --skip-proofs -C standard sqlite.tests.strat system/calls.tests.strat system/threads.tests.strat \
  system/events.tests.strat system/signals.tests.strat system/processes.tests.strat system/tasks.tests.strat \
  system/sockets.tests.strat system/network.tests.strat system/files.tests.strat system/clock.tests.strat
strat test --skip-proofs -C strat/backend/system_library
strat test --skip-proofs -C strat/pipeline --match "unbounded recursion" runtime_behavior.tests.strat
strat test --skip-proofs -C strat/kv_stores
strat run --release --skip-proofs -C integration-tests/codegen/foreign/mixed_stack_parameters_in_a_callback
strat run --release --skip-proofs -C integration-tests/codegen/foreign/variable_of_the_loader
strat run --release --skip-proofs integration-tests/codegen/concurrent/concurrent_sockets.strat
export STRAT_CC=/nonexistent
strat build --release --skip-proofs -C strat/driver -o /opt/strat/bin/rebuilt
check_image /opt/strat/bin/rebuilt
rebuilt build --release --skip-proofs integration-tests/codegen/wasi/arguments.strat -o /tmp/arguments
check_image /tmp/arguments
test "$(/tmp/arguments 'two words')" = "$(printf '/tmp/arguments\ntwo words')"
