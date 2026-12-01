#!/usr/bin/env bash
#
# Knocks the port sequence on a host provisioned with ssh_port_knocking=true,
# then opens an SSH session to it.
#
#   ./knock.sh HOST [USER]          # knock, then ssh USER@HOST
#   ./knock.sh --knock-only HOST    # knock and exit (e.g. before ansible-playbook)
#
# The sequence must match knock_sequence in server/defaults/main.yml.
# Override per run with KNOCK_SEQUENCE / SSH_PORT, e.g.
#   KNOCK_SEQUENCE="1111 2222 3333" ./knock.sh server.example.com

set -uo pipefail

KNOCK_SEQUENCE=${KNOCK_SEQUENCE:-"24814 23858 38287"}
SSH_PORT=${SSH_PORT:-22}
KNOCK_DELAY=${KNOCK_DELAY:-0.3}
KNOCK_TIMEOUT=${KNOCK_TIMEOUT:-1}

KNOCK_ONLY=false
IP_OPT=

usage() {
  cat >&2 <<USAGE
Usage: $0 [--knock-only] [-4|-6] HOST [USER]

  --knock-only   knock and exit without opening SSH
  -4 / -6        force IPv4 / IPv6 (knock and ssh must use the same family)

Environment: KNOCK_SEQUENCE="p1 p2 p3"  SSH_PORT=22  KNOCK_DELAY=0.3  KNOCK_TIMEOUT=1
USAGE
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --knock-only) KNOCK_ONLY=true; shift ;;
    -4|-6)        IP_OPT=$1; shift ;;
    -h|--help)    usage ;;
    --)           shift; break ;;
    -*)           echo "Unknown option: $1" >&2; usage ;;
    *)            break ;;
  esac
done

HOST=${1:-}
USER_NAME=${2:-root}
[[ -n "$HOST" ]] || usage

read -ra PORTS <<< "$KNOCK_SEQUENCE"
if [[ ${#PORTS[@]} -ne 3 ]]; then
  echo "KNOCK_SEQUENCE must list exactly 3 ports, got: $KNOCK_SEQUENCE" >&2
  exit 1
fi

# Resolve once, so every knock and the SSH session hit the same address - the
# knock state is per source/destination address, so a host with both an A and
# an AAAA record must not be knocked over one family and reached over the other.
resolve() {
  local family=any
  case $IP_OPT in
    -4) family=inet ;;
    -6) family=inet6 ;;
  esac
  if command -v getent >/dev/null 2>&1; then
    case $family in
      inet)  getent ahostsv4 "$HOST" 2>/dev/null | awk 'NR==1{print $1}' ;;
      inet6) getent ahostsv6 "$HOST" 2>/dev/null | awk 'NR==1{print $1}' ;;
      *)     getent ahosts   "$HOST" 2>/dev/null | awk 'NR==1{print $1}' ;;
    esac
  fi
}

TARGET=$(resolve)
if [[ -z "$TARGET" ]]; then
  TARGET=$HOST
  echo "Warning: could not resolve $HOST, knocking the name as given." >&2
fi

# The firewall DROPs the knock ports, so a connect never completes - timing out
# is the expected outcome and the SYN alone is what advances the sequence. We
# just need to give up quickly, by whatever means this machine offers
# (macOS has no `timeout`; coreutils installs it as `gtimeout`).
if command -v timeout >/dev/null 2>&1; then
  knock_port() { timeout "$KNOCK_TIMEOUT" bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }
elif command -v gtimeout >/dev/null 2>&1; then
  knock_port() { gtimeout "$KNOCK_TIMEOUT" bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }
elif command -v nc >/dev/null 2>&1; then
  knock_port() { nc -z -w "$KNOCK_TIMEOUT" "$1" "$2" >/dev/null 2>&1; }
else
  knock_port() {
    bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null &
    local pid=$!
    sleep "$KNOCK_TIMEOUT"
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
  }
fi

echo "Knocking ${PORTS[*]} on $TARGET ..."
for port in "${PORTS[@]}"; do
  knock_port "$TARGET" "$port"
  sleep "$KNOCK_DELAY"
done

if [[ "$KNOCK_ONLY" == "true" ]]; then
  echo "Knock sent. Port $SSH_PORT on $TARGET is open for the configured window."
  exit 0
fi

echo "Connecting as $USER_NAME@$TARGET ..."
# $IP_OPT is a single bare flag or empty - intentionally unquoted
# shellcheck disable=SC2086
exec ssh $IP_OPT -p "$SSH_PORT" "$USER_NAME@$TARGET"
