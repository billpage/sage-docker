#!/usr/bin/env bash
# run_python_ssh.sh: run_python_container.sh on STRIX, from another LAN machine, over ssh.
# Same commands, arguments and exit codes (run, submit, status, fetch, cancel); SRC is a
# local file or directory, sent as a tar stream. A failed ssh gives 3.
# Overrides: PY_SSH_HOST (wspage@192.168.4.73), PY_SSH_PORT (22),
#            PY_REMOTE_RUNNER (~/maple-connector/run_python_container.sh).
set -u
host=${PY_SSH_HOST:-wspage@192.168.4.73}
port=${PY_SSH_PORT:-22}
runner=${PY_REMOTE_RUNNER:-'~/maple-connector/run_python_container.sh'}

remote() {
    ssh -4 -T -p "$port" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=30 \
        "$host" "$runner $(printf '%q ' "$@")"
}
finish() { case $1 in 0|1|2|3|124) exit "$1" ;; *) exit 3 ;; esac; }   # 255 = ssh failed

cmd=${1:-}; src=${2:-}
case $cmd in
    run|submit)
        [[ -n $src ]] || { echo "usage: $0 $cmd SRC [LIMIT [NAME]]" >&2; exit 2; }
        if [[ $cmd == run ]]; then limit=${3:-300}; else limit=${3:-86400}; fi
        name=${4:-$(basename "${src%.py}")}
        if [[ $src == - ]]; then remote "$cmd" - "$limit" "${4:-run}" "${5:-queue}"
        elif [[ -d $src && -f $src/main.py ]]; then
            tar -C "$src" -cf - . | remote "$cmd" - "$limit" "$name" "${5:-queue}"
        elif [[ -f $src ]]; then
            tar -C "$(dirname "$src")" --transform 's,.*,main.py,' -cf - "$(basename "$src")" |
                remote "$cmd" - "$limit" "$name" "${5:-queue}"
        else echo "no such script, or directory without main.py: $src" >&2; exit 2
        fi
        finish $? ;;
    status|fetch|cancel) remote "$@" < /dev/null; finish $? ;;
    *) echo "usage: $0 run|submit|status|fetch|cancel ... (see run_python_container.sh)" >&2; exit 2 ;;
esac
