# Число потоков сборки. Подключается через source.
# shellcheck shell=bash
# Больше 12 не берём: сборка GCC и Qt занимает до 1 ГБ памяти на поток. Своё число: FORGE_JOBS=8 ci/check.sh.
if [ -z "${FORGE_JOBS:-}" ]; then
    FORGE_JOBS=$(nproc)
    [ "$FORGE_JOBS" -le 12 ] || FORGE_JOBS=12
fi
export FORGE_JOBS
