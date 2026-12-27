# Run by keepalived: is this entry able to serve?
#   check.sh local   dnsmasq and haproxy of this pod answer
#   check.sh ats     haproxy reaches at least one Traffic Server
# Real answers, because the kernel accepts connections for a hung process too.
http() {
  exec 3<>/dev/tcp/127.0.0.1/8404 || return 1
  printf 'GET %s HTTP/1.0\r\n\r\n' "$1" >&3
  read -r _ code _ <&3
  [ "$code" = 200 ]
}

# TXT version.bind in class CHAOS, which dnsmasq answers itself
dns() {
  exec 4<>/dev/tcp/127.0.0.1/53 || return 1
  printf '\0\36\0\1\1\0\0\1\0\0\0\0\0\0\7version\4bind\0\0\20\0\3' >&4
  [ "$(head -c 4 <&4 | wc -c)" = 4 ]
}

# For the liveness probe of keepalived: it still starts its checks
: > /run/heartbeat

case "$1" in
  local) http /alive && dns ;;
  ats) http /ats ;;
esac
