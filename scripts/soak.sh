#!/bin/zsh
# Sample a single existing process. Never launch BarFlow or alter its settings.
set -euo pipefail
export LC_ALL=C TZ=UTC
zmodload zsh/datetime
zmodload zsh/mathfunc

die() { print -ru2 -- "$*"; exit 1; }
usage='Usage: scripts/soak.sh [--duration 24h|30m|10s] [--watched] [--pid PID] [--output FILE]'
duration=24h
limit=0.1
pid=''
output="build/soak-$(date -u +%Y%m%dT%H%M%SZ).csv"
while (( $# )); do
    case "$1" in
        --watched) limit=0.5 ;;
        -h|--help) print -r -- "$usage"; exit 0 ;;
        --duration|--pid|--output)
            (( $# >= 2 )) && [[ -n "$2" && "$2" != --* ]] || die "$usage"
            case "$1" in
                --duration) duration=$2 ;;
                --pid) pid=$2 ;;
                --output) output=$2 ;;
            esac
            shift ;;
        *) die "$usage" ;;
    esac
    shift
done
[[ "$duration" == <1->[smh] ]] || die "$usage"
case "$duration" in
    *s) seconds=${duration%s} ;;
    *m) seconds=$(( ${duration%m} * 60 )) ;;
    *h) seconds=$(( ${duration%h} * 3600 )) ;;
esac
if [[ -z "$pid" ]]; then
    pid=$(pgrep -x -u "$UID" BarFlow) || die 'No running BarFlow found.'
fi
[[ "$pid" == <1-> ]] || die 'Specify one running process with --pid PID.'

# Use accumulated CPU time to resolve changes below top's 0.1% display precision.
read_process() {
    local row
    row=$(ps -p "$pid" -o rss= -o time= -o lstart=) || die "Cannot read PID $pid. The soak is incomplete."
    read -r rss cpu started <<< "$row"
    [[ "$rss" == <-> && -n "$started" ]] || die "Invalid ps output for PID $pid."
}

read_process
identity=$started
previous_cpu=$cpu
initial_rss=$rss
mkdir -p "${output:h}"
setopt noclobber
print -r -- 'timestamp_utc,pid,elapsed_s,cpu_pct,rss_bytes,footprint_bytes,energy_impact,idle_wakeups' > "$output"
print -r -- "Sampling PID $pid for $duration into $output"

start=$EPOCHREALTIME
previous=$start
elapsed=0
while (( elapsed < seconds )); do
    # The first top reading establishes the baseline for POWER. Sample across the
    # whole minute, shortening the last interval for a partial minute or a dry test.
    remaining=$(( seconds - int(elapsed) ))
    interval=$(( remaining < 60 ? remaining : 60 ))
    readings=$(top -l 2 -s "$interval" -pid "$pid" -stats pid,mem,power,idlew) || die 'top failed. The soak is incomplete.'
    read_process
    [[ "$started" == "$identity" ]] || die "PID $pid was reused. The soak is incomplete."
    now=$EPOCHREALTIME
    elapsed=$(( now - start ))
    sample=$(awk -v pid="$pid" -v before="$previous_cpu" -v after="$cpu" -v dt="$(( now - previous ))" '
        function cpu_seconds(value, t, n) {
            if (value !~ /^([0-9]+:)?[0-9]+:[0-9]+([.][0-9]+)?$/) exit 1
            n = split(value, t, ":")
            return t[n] + 60*t[n-1] + (n == 3 ? 3600*t[1] : 0)
        }
        function bytes(value, unit) {
            sub(/[+-]$/, "", value)
            if (value !~ /^[0-9]+([.][0-9]+)?[BKMGT]$/) exit 1
            unit = substr(value, length(value))
            return (value + 0) * 1024 ^ (index("BKMGT", unit) - 1)
        }
        $1 ~ /^[0-9]+[*-]?$/ && $1 + 0 == pid {
            sub(/[+-]$/, "", $4)
            if (NF != 4 || $3 !~ /^[0-9]+([.][0-9]+)?$/ || $4 !~ /^[0-9]+$/) exit 1
            if (++rows == 1) { first = bytes($2); wakes = $4 }
            else { last = bytes($2); power = $3; wakes = $4 - wakes }
        }
        END {
            if (rows != 2 || dt <= 0 || wakes < 0) exit 1
            used = cpu_seconds(after) - cpu_seconds(before)
            if (used < 0) exit 1
            printf "%.0f %.0f %.6f %s %.0f", first, last, 100*used/dt, power, wakes
        }
    ' <<< "$readings") || die "Invalid or missing measurements for PID $pid. The soak is incomplete."
    read -r baseline footprint percent energy wakes <<< "$sample"
    if (( previous == start )); then initial_footprint=$baseline; fi
    printf '%s,%s,%.3f,%s,%s,%s,%s,%s\n' "$(date -u +%FT%TZ)" "$pid" "$elapsed" "$percent" \
        "$(( rss * 1024 ))" "$footprint" "$energy" "$wakes" >> "$output"
    previous=$now
    previous_cpu=$cpu
done

awk -F, -v limit="$limit" -v first="$initial_footprint" -v rss="$initial_rss" -v duration="$seconds" '
    BEGIN { peak = first; rssPeak = rss * 1024 }
    NR > 1 {
        dt = $3 - elapsed
        elapsed = $3
        cpu += dt * $4
        energy += dt * $7
        wakes += $8
        if ($5 > rssPeak) rssPeak = $5
        if ($6 > peak) peak = $6
    }
    END {
        if (elapsed <= 0) exit 1
        printf "%d samples over %.1f s\n", NR - 1, elapsed
        printf "%s mean CPU %.4f%% (budget < %.1f%% of one core)\n", (cpu/elapsed < limit ? "PASS" : "FAIL"), cpu/elapsed, limit
        printf "%s peak footprint %.2f MB (budget < 80 MB), peak RSS %.2f MB\n", (peak < 80000000 ? "PASS" : "FAIL"), peak/1e6, rssPeak/1e6
        growth = duration < 86400 ? "INCOMPLETE" : ($6 <= first ? "PASS" : "FAIL")
        printf "%s no growth over 24 h (footprint %+.2f MB, RSS %+.2f MB)\n", growth, ($6-first)/1e6, ($5-rss*1024)/1e6
        printf "Mean energy impact (top POWER) %.3f, idle wakeups %.4f/s (target near zero)\n", energy/elapsed, wakes/elapsed
    }
' < "$output"
