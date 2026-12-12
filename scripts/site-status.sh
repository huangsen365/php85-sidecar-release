#!/usr/bin/env bash
# Read-only. Where a site's PHP runs on this host and how its 8.5 pool is doing: whether the old container has the
# site's .inc, the pool's status (accepted conn grows when requests reach 8.5) and the end of its error log.
# Without a site: the overview of this host, which image the sidecar runs and, for every site that has an 8.5 pool,
# whether its PHP runs on 8.5 or on php74 here. That is what to look at before an upgrade of the image or a rollback.
# usage: scripts/site-status.sh [site]
set -uo pipefail
. "$(dirname "$0")/lib.sh"
site=${1:-}
if [[ -z $site ]]; then
    need_old
    runs=$(docker inspect -f '{{if .State.Running}}{{.Config.Image}}{{end}}' "$SC" 2> /dev/null)
    if [[ -n $runs ]]; then echo "$(hostname): the sidecar $SC runs the image $runs; .env says IMAGE=${IMAGE:-}"
    else echo "$(hostname): the sidecar $SC is not running; .env says IMAGE=${IMAGE:-}"; fi
    [[ -z $runs || $runs == "${IMAGE:-}" ]] || echo "    the two differ: scripts/deploy.sh ${IMAGE:-<image>} starts the container with the image of .env"
    on85=" $(ox sh -c 'ls /etc/httpd/conf.d/php85-*.inc 2>/dev/null' | sed -E 's#.*/php85-(.*)\.inc#\1#' | tr '\n' ' ')"
    pools=$(sed -nE 's/^\[(.+)-php85\]\s*$/\1/p' "$POOL_DIR"/*.conf 2> /dev/null | sort -u)
    if [[ -z $pools && $on85 == " " ]]; then
        echo "no site has an 8.5 pool yet: every site is on php74 on this host"
    else
        echo "sites with an 8.5 pool, and where their PHP runs on this host (old container $OLD):"
        for s in $pools; do
            if [[ $on85 == *" $s "* ]]; then echo "    $s    PHP 8.5 (the sidecar)"; else echo "    $s    php74 (the pool is ready, the site is not switched here)"; fi
        done
        for s in $on85; do
            grep -qxF "$s" <<< "$pools" || echo "    $s    has a php85-$s.inc in $OLD but no 8.5 pool in $POOL_DIR: look at it (scripts/site-status.sh $s)"
        done
    fi
    echo "RESULT: OK"
    exit 0
fi
check_site "$site"
need_old; need_sidecar
if ox test -e "/etc/httpd/conf.d/php85-$site.inc"; then echo "$(hostname): $site is switched to PHP 8.5 on this host"
else echo "$(hostname): $site is on php74 on this host (no php85-$site.inc in $OLD)"; fi
pool=$(grep -lF "[$site-php85]" "$POOL_DIR"/*.conf 2> /dev/null | head -1)
[[ -n $pool ]] || die "no 8.5 pool [$site-php85] in $POOL_DIR"
port=$(sed -nE 's/^\s*listen\s*=\s*(85[0-9]{2})\s*$/\1/p' "$pool" | head -1)
st=$(docker exec -e REQUEST_METHOD=GET -e SCRIPT_NAME=/fpm-status -e SCRIPT_FILENAME=/fpm-status "$SC" \
    cgi-fcgi -bind -connect "127.0.0.1:$port" < /dev/null 2>&1 | grep -E '^(pool|start since|accepted conn|listen queue|active processes|max children reached|slow requests):')
[[ -n $st ]] || die "the pool on port $port does not answer its status page (is it loaded? scripts/pool-add.sh $site)"
sed 's/^/    /' <<< "$st"
echo "    (accepted conn counts this query too, and each smoke test and switch: it rises by 1 per check even with no"
echo "     visitor. Requests reach 8.5 when it rises by more than your own checks.)"
log=$LOG_DIR/$site-error.log
if [[ -s $log ]]; then echo "== last lines of $log"; tail -n 10 "$log" | cut -c1-300
else echo "== $log: empty or not there (no PHP errors logged)"; fi
echo "RESULT: OK"
