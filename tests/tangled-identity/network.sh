set -euo pipefail

# Both privileged ports and the resolver configuration live in throwaway namespaces.
ip link set lo up
mkdir etc
cp /etc/{hosts,passwd,group} etc/
echo 'nameserver 127.0.0.1' > etc/resolv.conf
mount --bind etc /etc
cat > Corefile <<'EOF'
.:53 {
    bind 127.0.0.1
    hosts /dev/null {
        127.0.0.1 git.example.org index.git.example.org knot.example.org identity.example.com plc.example.com
        no_reverse
    }
}
EOF
cat > Caddyfile <<'EOF'
{
    admin off
    local_certs
    skip_install_trust
    auto_https disable_redirects
    default_bind 127.0.0.1
}
git.example.org {
    header Content-Security-Policy "img-src 'self' data: blob: https://index.git.example.org https://identity.example.com; connect-src 'self' https://index.git.example.org https://identity.example.com https://plc.example.com https://knot.example.org"
    reverse_proxy 127.0.0.1:18464
}
identity.example.com {
    reverse_proxy 127.0.0.1:3000
}
plc.example.com {
    reverse_proxy 127.0.0.1:2582
}
index.git.example.org {
    reverse_proxy 127.0.0.1:8090 {
        header_down Access-Control-Allow-Origin https://git.example.org
    }
}
knot.example.org {
    reverse_proxy 127.0.0.1:5555
}
EOF
export XDG_DATA_HOME="$PWD/certs" XDG_CONFIG_HOME="$PWD/config"
coredns -conf Corefile >dns.log 2>&1 & dns=$!
caddy run --config Caddyfile >tls.log 2>&1 & tls=$!
trap 'kill "$dns" "$tls" || true; wait' EXIT
export SSL_CERT_FILE="$XDG_DATA_HOME/caddy/pki/authorities/local/root.crt"
for i in {1..100}; do
  if ! kill -0 "$dns" "$tls"; then cat dns.log tls.log; exit 1; fi
  if test -s "$SSL_CERT_FILE"; then break; fi
  sleep 0.1
done
test -s "$SSL_CERT_FILE"
export NODE_EXTRA_CA_CERTS="$SSL_CERT_FILE" GIT_SSL_CAINFO="$SSL_CERT_FILE"
export HOME="$PWD/home"
mkdir -p "$HOME/.pki/nssdb" "$XDG_DATA_HOME/pki"
ln -s "$HOME/.pki/nssdb" "$XDG_DATA_HOME/pki/nssdb"
certutil -N --empty-password -d "sql:$HOME/.pki/nssdb"
certutil -A -d "sql:$HOME/.pki/nssdb" -n pilot -t 'C,,' -i "$SSL_CERT_FILE"

# PostgreSQL must run as a non-root user, even inside the test namespace.
unshare --map-user=1000 --map-group=1000 bash -es -- "$@" <<'EOF'
export PGDATA="$TMPDIR/postgres" PGHOST="$TMPDIR"
initdb -U plc --locale=C --encoding=UTF8 --auth=trust >/dev/null
pg_ctl -o "-k $PGHOST -h 127.0.0.1" -l "$TMPDIR/postgres.log" start
trap 'pg_ctl -m fast stop' EXIT
createdb -U plc plc
node "$@"
EOF
