#!/usr/bin/env bash
# run_python_container.sh: run Python (also C and CUDA) in the local "sage" Docker container,
# either waiting for the result or as a background job.
#
#   run    SRC [TIMEOUT [NAME]]              run and wait (default 300 s)
#   submit SRC [LIMIT [NAME [queue|now]]]    start a background job, print its id (default 86400 s)
#   status [ID [WAIT]]                       one job (waiting up to WAIT s for it to end), or list all
#   fetch  ID [PATH]                         write a file of the run to stdout (default job.log)
#   cancel ID
#
# SRC: a .py file, a directory containing main.py, or "-" for a tar stream on stdin with
# main.py at its top. main.py runs with Sage's Python in its own directory,
# ~/sage-work/python/<ID> on the host; whatever it writes stays there.
# Jobs marked "queue" (the default) run one at a time; "now" starts at once.
#
# Exit: 0 ok, 1 the program failed / no such job or file, 124 timeout, 2 usage,
#       3 docker/container failure. run_python_ssh.sh passes the same codes on.
# Overrides: PY_CONTAINER (sage), PY_USER (sage), PY_WORKDIR (/home/sage/work/python).
set -u
container=${PY_CONTAINER:-sage}
user=${PY_USER:-sage}
base=${PY_WORKDIR:-/home/sage/work/python}

usage() { sed -n '5,9p' "$0" | sed 's/^# *//' >&2; exit 2; }
isnum() { [[ $1 =~ ^[0-9]+$ ]]; }
isid()  { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; }
inside() { docker exec -i -u "$user" "$container" bash -c "$@"; }

# Write SRC to stdout as a tar stream.
pack() {
    if [[ $1 == - ]]; then cat
    elif [[ -d $1 && -f $1/main.py ]]; then tar -C "$1" -cf - .
    elif [[ -f $1 ]]; then tar -C "$(dirname "$1")" --transform 's,.*,main.py,' -cf - "$(basename "$1")"
    else echo "no such script, or directory without main.py: $1" >&2; return 2
    fi
}

# Unpack stdin into a new directory $base/<stamp>-<name>; print its id.
unpack='
    base=$1; id=$2; n=1
    mkdir -p "$base" || exit 3
    until mkdir "$base/$id" 2>/dev/null; do n=$((n+1)); id=$2-$n; [ $n -lt 100 ] || exit 3; done
    cd "$base/$id" && tar --no-same-owner -xf - && [ -f main.py ] || exit 3
    echo "$id"'

# The job itself. .alive stays locked while this shell lives, so a job that died with the
# container can be told from one that is running. .queue is held by one queued job at a time.
supervise='
    cd "$1/$2" || exit 3
    limit=$3; mode=$4
    exec 9>.alive; flock 9
    echo $$ > .supervisor
    if [ "$mode" = queue ]; then exec 8>../.queue; flock 8 9>&-; fi
    date +%s > .started
    PYTHONUNBUFFERED=1 MPLBACKEND=Agg nice -n 10 timeout -k 30 "$limit" \
        sage -python main.py > job.log 2>&1 < /dev/null 8>&- 9>&- &
    echo $! > .pid
    wait $!; rc=$?
    date +%s > .ended
    echo $rc > .rc'

helpers='
    state() {   # $1 = job directory
        if [ -f "$1/.direct" ]; then echo "direct run (not a job; its output was returned at the time)"
        elif [ -f "$1/.cancelled" ]; then echo cancelled
        elif [ -f "$1/.rc" ]; then
            rc=$(cat "$1/.rc")
            case $rc in 0) echo finished;; 124) echo "timed out";;
                137) echo "failed (killed: out of memory?)";; *) echo "failed (exit $rc)";; esac
        elif [ ! -f "$1/.alive" ]; then echo starting
        elif flock -n "$1/.alive" true; then
            if [ -f "$1/.rc" ]; then state "$1"; else echo "lost (container restarted?)"; fi
        elif [ -f "$1/.started" ]; then echo running
        else echo queued; fi
    }
    elapsed() {
        [ -f "$1/.started" ] || { echo -; return; }
        if [ -f "$1/.ended" ]; then e=$(cat "$1/.ended")
        else case $(state "$1") in running) e=$(date +%s);; *) echo "?"; return;; esac; fi
        s=$((e - $(cat "$1/.started"))); printf "%d:%02d:%02d\n" $((s/3600)) $((s/60%60)) $((s%60))
    }
    files() { (cd "$1" && find . -type f ! -name ".*" ! -path "*/__pycache__/*" -printf "%s %P\n" |
               sort -k2 | awk "NR<=100{printf \"%12d  %s\n\", \$1, substr(\$0, index(\$0,\" \")+1)}
                               END{if(NR>100) print \"  ... \" NR-100 \" more\"}"); }'

cmd=${1:-}; [[ -n $cmd ]] || usage; shift
case $cmd in run|submit|status|fetch|cancel) ;; *) usage ;; esac

if [[ $(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null) != true ]]; then
    echo "container '$container' is not running" >&2; exit 3
fi

case $cmd in
run|submit)
    src=${1:-}; [[ -n $src ]] || usage
    if [[ $cmd == run ]]; then limit=${2:-300}; else limit=${2:-86400}; fi
    name=${3:-$(basename "${src%.py}")}; mode=${4:-queue}
    isnum "$limit" || usage
    [[ $mode == queue || $mode == now ]] || usage
    name=${name//[^A-Za-z0-9_-]/_}; name=${name:0:50}; [[ $src == - && -z ${3:-} ]] && name=run
    [[ $src == - || -f $src || -f $src/main.py ]] || { echo "no main.py: $src" >&2; exit 2; }
    id=$(pack "$src" | inside "$unpack" _ "$base" "$(date +%Y%m%d-%H%M%S)-$name") ||
        { echo "could not copy the files into the container" >&2; exit 3; }
    if [[ $cmd == submit ]]; then
        docker exec -d -u "$user" "$container" bash -c "$supervise" _ "$base" "$id" "$limit" "$mode" || exit 3
        echo "$id"; exit 0
    fi
    echo "id: $id"
    inside 'cd "$1/$2" && touch .direct && PYTHONUNBUFFERED=1 MPLBACKEND=Agg \
        exec timeout -k 10 "$3" sage -python main.py < /dev/null 2>&1' _ "$base" "$id" "$limit"
    rc=$?
    case $rc in
        0|1|124) exit $rc ;;
        137) echo "[killed: out of memory, or did not stop at the time limit]"; exit 1 ;;
        *)   echo "[exit status $rc]"; exit 1 ;;
    esac ;;
status)
    id=${1:-}; wait=${2:-0}
    isnum "$wait" || usage
    if [[ -z $id ]]; then
        inside "$helpers"'
            cd "$1" 2>/dev/null || { echo "no jobs"; exit 0; }
            ls -d */.alive 2>/dev/null | sort -r | head -30 | while read -r f; do
                d=${f%/.alive}; printf "%-52s %-10s %s\n" "$d" "$(elapsed "$d")" "$(state "$d")"; done | grep . || echo "no jobs"
            du -sh . | sed "s/\t.*/ in all runs/"' _ "$base"
        exit
    fi
    isid "$id" || usage
    inside "$helpers"'
        cd "$1/$2" 2>/dev/null || { echo "no such run: $2"; exit 1; }
        end=$(( $(date +%s) + $3 ))
        while :; do s=$(state .); case $s in starting|queued|running) ;; *) break;; esac
            [ $(date +%s) -lt $end ] || break; sleep 2; done
        echo "state: $s"; echo "elapsed: $(elapsed .)"
        echo "files:"; files .
        if [ -f job.log ]; then echo "--- last lines of job.log"; tail -c 8000 job.log | tail -n 40; fi' _ "$base" "$id" "$wait"
    ;;
fetch)
    id=${1:-}; path=${2:-job.log}
    isid "$id" || usage
    [[ $path != /* && /$path/ != */../* ]] || { echo "path must be inside the run" >&2; exit 2; }
    inside 'cd "$1/$2" 2>/dev/null && [ -f "$3" ] || { echo "no such file: $2/$3" >&2; exit 1; }
            cat -- "$3"' _ "$base" "$id" "$path"
    ;;
cancel)
    id=${1:-}; isid "$id" || usage
    inside "$helpers"'
        cd "$1/$2" 2>/dev/null || { echo "no such job: $2"; exit 1; }
        s=$(state .)
        case $s in
            queued)  touch .cancelled; kill "$(cat .supervisor)" ;;
            running) touch .cancelled; kill "$(cat .pid)" ;;
            *) echo "not running: $s"; exit 1 ;;
        esac
        echo "cancelled (was $s)"' _ "$base" "$id"
    ;;
esac
rc=$?
case $rc in 0|1|2|124) exit $rc ;; *) exit 3 ;; esac
