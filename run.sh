#!/usr/bin/env bash
#
# Interactive launcher. Same shape as the rest of this repo: pick a host, an
# authentication method and a playbook. Playbooks that own the firewall
# (os_configure, site) additionally ask what goes into the ruleset.

set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KNOCK_SCRIPT="$SCRIPT_DIR/knock.sh"

# Keep the offered default in sync with knock_sequence in os_configure
KNOCK_DEFAULT=$(sed -n 's/^knock_sequence:[[:space:]]*\[\(.*\)\]/\1/p' \
  "$SCRIPT_DIR/os_configure/defaults/main.yml" 2>/dev/null | tr -d ' ' | tr ',' ' ')
KNOCK_DEFAULT=${KNOCK_DEFAULT:-"24814 23858 38287"}

# Yes/no prompt. $1 = prompt text, $2 = default on empty input ("y" or "n").
# Anything other than y/yes/n/no (case-insensitive) is rejected and re-asked;
# three bad answers in a row exit the whole script rather than silently
# falling through to the default.
ask_yn() {
  local prompt="$1" default="${2:-n}" ans tries=0
  while true; do
    read -rp "$prompt" ans
    if [[ -z "$ans" ]]; then
      [[ "$default" == y ]] && REPLY_YN=true || REPLY_YN=false
      return
    fi
    case "${ans,,}" in
      y|yes) REPLY_YN=true;  return ;;
      n|no)  REPLY_YN=false; return ;;
    esac
    tries=$((tries + 1))
    if (( tries >= 3 )); then
      echo "Three invalid answers in a row - exiting." >&2
      exit 1
    fi
    echo "Please answer y or n."
  done
}

# Two-letter choice prompt, e.g. "PAT or key? [p/K]". $2/$3 = the two single
# letters, $4 = which one empty input picks. Matches only the first character
# of the answer (case-insensitive), so garbage that merely starts with the
# right letter still counts, but anything else is rejected and re-asked, with
# the same three-strikes exit as ask_yn.
ask_choice() {
  local prompt="$1" opt1="$2" opt2="$3" default="$4" ans first o1 o2 tries=0
  o1="${opt1,,}"; o1="${o1:0:1}"
  o2="${opt2,,}"; o2="${o2:0:1}"
  while true; do
    read -rp "$prompt" ans
    if [[ -z "$ans" ]]; then
      REPLY_CHOICE="$default"
      return
    fi
    first="${ans,,}"
    first="${first:0:1}"
    if [[ "$first" == "$o1" ]]; then REPLY_CHOICE="$opt1"; return; fi
    if [[ "$first" == "$o2" ]]; then REPLY_CHOICE="$opt2"; return; fi
    tries=$((tries + 1))
    if (( tries >= 3 )); then
      echo "Three invalid answers in a row - exiting." >&2
      exit 1
    fi
    echo "Please answer $opt1 or $opt2."
  done
}

SSH_NOTIFY_VARS_FILE=""
SSH_AGENT_PID=""
trap 'rm -f "${SSH_NOTIFY_VARS_FILE:-}"; [[ -n "${SSH_AGENT_PID:-}" ]] && kill "$SSH_AGENT_PID" 2>/dev/null' EXIT

read -rp "Enter the target host (comma separated): " INVENTORY
[[ -n "$INVENTORY" ]] || { echo "No host given."; exit 1; }

ask_choice "Authentication method - PAT or key? [p/K]: " p K K
AUTH_ARGS=()
[[ "$REPLY_CHOICE" == p ]] && AUTH_ARGS=(-k -K)

# key mode: which key, and its passphrase.
# Path empty -> ssh's own default identities (~/.ssh/id_rsa, id_ed25519, ...).
# Passphrase empty -> nothing to unlock (unencrypted key, or an agent
# already has it loaded). Passphrase given -> unlock it into a throwaway
# agent for this run only, via SSH_ASKPASS rather than typing it where ssh
# could echo it back - the agent is killed on exit (see trap above).
# `timeout` on ssh-add matters: a wrong passphrase makes it retry the same
# askpass answer forever rather than failing, without it this would hang.
if [[ "$REPLY_CHOICE" == K ]]; then
  read -rp "SSH private key path (Enter for the default identity): " SSH_KEY_PATH
  if [[ -n "$SSH_KEY_PATH" ]]; then
    SSH_KEY_PATH=${SSH_KEY_PATH/#\~/$HOME}
    if [[ ! -f "$SSH_KEY_PATH" ]]; then
      echo "Error: key not found: $SSH_KEY_PATH"
      exit 1
    fi
  fi

  read -rsp "SSH key passphrase (Enter if none): " SSH_KEY_PASSPHRASE
  echo
  if [[ -n "$SSH_KEY_PASSPHRASE" ]]; then
    eval "$(ssh-agent -s)" >/dev/null
    ASKPASS_SCRIPT=$(mktemp)
    chmod 700 "$ASKPASS_SCRIPT"
    { printf '#!/bin/sh\ncat <<'"'"'ASKPASS_EOF'"'"'\n%s\nASKPASS_EOF\n' "$SSH_KEY_PASSPHRASE"; } > "$ASKPASS_SCRIPT"
    if SSH_ASKPASS="$ASKPASS_SCRIPT" SSH_ASKPASS_REQUIRE=force timeout 15 ssh-add ${SSH_KEY_PATH:+"$SSH_KEY_PATH"} </dev/null >/dev/null 2>&1; then
      echo "Key unlocked for this run."
    else
      rm -f "$ASKPASS_SCRIPT"
      unset SSH_KEY_PASSPHRASE
      echo "Error: ssh-add failed or timed out - wrong passphrase, or key not found."
      exit 1
    fi
    rm -f "$ASKPASS_SCRIPT"
  fi
  unset SSH_KEY_PASSPHRASE
fi

read -rp "Enter user name (default: root): " USER_NAME
USER_NAME=${USER_NAME:-root}

# --- knock before connecting, for hosts already behind port knocking ---
PREKNOCK=false
ask_yn "Is the host already behind port knocking? Knock before connecting? [y/N]: " n
if [[ "$REPLY_YN" == true ]]; then
  if [[ ! -x "$KNOCK_SCRIPT" ]]; then
    echo "Error: $KNOCK_SCRIPT not found or not executable"
    exit 1
  fi
  PREKNOCK=true
  read -rp "Knock sequence [$KNOCK_DEFAULT]: " ANS
  KNOCK_SEQ=${ANS:-$KNOCK_DEFAULT}
fi

EXTRA_ARGS=()
FW_VARS=""
VPN_VARS=""
NGINX_VARS=""

# Asked only when the openvpn role is selected. vpn_network and vpn_port reach
# os_configure too, so the firewall rules and the daemon agree on them.
openvpn_questions() {
  echo ""
  echo "OpenVPN"
  local default_addr
  default_addr=$(curl -s --max-time 5 ifconfig.me 2>/dev/null || true)
  read -rp "Server public IP/hostname${default_addr:+ [$default_addr]}: " VPN_ADDR
  VPN_ADDR=${VPN_ADDR:-$default_addr}
  if [[ -z "$VPN_ADDR" ]]; then
    echo "Error: the server address is required - it is what clients connect to."
    exit 1
  fi
  read -rp "VPN network [10.10.0.0]: " VPN_NETWORK
  VPN_NETWORK=${VPN_NETWORK:-10.10.0.0}
  read -rp "VPN port [1194]: " VPN_PORT
  VPN_PORT=${VPN_PORT:-1194}

  local auth=false
  PS3="Authentication mode (1-2): "
  select VPN_AUTH in "certs" "certs + auth"; do
    case $VPN_AUTH in
      "certs")        auth=false; break ;;
      "certs + auth") auth=true;  break ;;
      *) echo "Please select 1 or 2" ;;
    esac
  done

  VPN_VARS="vpn_server_address=$VPN_ADDR vpn_network=$VPN_NETWORK vpn_port=$VPN_PORT vpn_auth_user_pass=$auth"
}

# Asked only when the nginx role is selected. Nginx itself is always set up;
# every part below is opt-in - Enter skips it.
nginx_questions() {
  echo ""
  echo "Nginx (Enter skips each part)"
  local domain="" email="" certs=""
  read -rp "Domain for a vhost (Enter = no vhost, no certbot): " domain
  if [[ -n "$domain" ]]; then
    read -rp "Email for Let's Encrypt (Enter = skip certbot): " email
  fi
  read -rp "Create /opt/certs + symlinks in /etc/nginx/certs? [y/N]: " certs
  NGINX_VARS="domain=$domain"
  [[ -n "$email" ]] && NGINX_VARS="$NGINX_VARS certbot_email=$email"
  [[ "$certs" =~ ^[Yy] ]] && NGINX_VARS="$NGINX_VARS nginx_certs_dir=true"
  return 0
}

# Asked only when the ssh_notify role is selected: which webhook, and who it
# fires for. The token/URL goes into a 0600 tmp vars-file, not a -e key=value
# on the command line - that line gets echoed back and would otherwise leak
# the secret to the terminal/scrollback.
ssh_notify_questions() {
  echo ""
  echo "SSH login notifications"
  local via token chat url scope=all
  PS3="Notify via (1-2): "
  select via in "Telegram" "Mattermost"; do
    case $via in
      "Telegram")
        read -rp "Telegram bot token: " token
        read -rp "Telegram chat id: " chat
        break ;;
      "Mattermost")
        read -rp "Mattermost incoming webhook URL: " url
        break ;;
      *) echo "Please select 1 or 2" ;;
    esac
  done
  ask_choice "Notify for every login, or root only? [All/root]: " All root All
  [[ "$REPLY_CHOICE" == root ]] && scope=root

  SSH_NOTIFY_VARS_FILE=$(mktemp)
  chmod 600 "$SSH_NOTIFY_VARS_FILE"
  python3 -c '
import json, sys
tg_token, tg_chat, mm_url, scope = sys.argv[1:5]
out = {"ssh_notify_scope": scope}
if mm_url:
    out["ssh_notify_mattermost_webhook_url"] = mm_url
if tg_token and tg_chat:
    out["ssh_notify_telegram_bot_token"] = tg_token
    out["ssh_notify_telegram_chat_id"] = tg_chat
json.dump(out, open(sys.argv[5], "w"))
' "${token:-}" "${chat:-}" "${url:-}" "$scope" "$SSH_NOTIFY_VARS_FILE"
}

# Asked only for the playbooks that write the ruleset.
firewall_questions() {
  echo ""
  echo "Firewall rules to render into the iptables ruleset"

  PS3="Who may reach 80/443 (1-3): "
  select HTTP_MODE in "Cloudflare ranges only" "everyone" "nobody"; do
    case $HTTP_MODE in
      "Cloudflare ranges only")
        FW_VARS="iptables_allow_cloudflare=true iptables_allow_http_any=false"; break ;;
      "everyone")
        FW_VARS="iptables_allow_http_any=true"; break ;;
      "nobody")
        FW_VARS="iptables_allow_cloudflare=false iptables_allow_http_any=false"; break ;;
      *) echo "Please select 1, 2 or 3" ;;
    esac
  done

  if [[ "$WANT_VPN_RULES" == "true" ]]; then
    echo "OpenVPN rules (NAT, VPN port, tun+ input, forwarding): on - openvpn is selected"
    FW_VARS="$FW_VARS iptables_openvpn_rules=true"
  else
    ask_yn "Add the OpenVPN firewall rules (NAT, VPN port, tun+, forwarding)? [y/N]: " n
    [[ "$REPLY_YN" == true ]] && FW_VARS="$FW_VARS iptables_openvpn_rules=true"
  fi

  # A host that is already knock-protected must stay that way: ssh_port_knocking
  # defaults to false, so a run that did not pass it would re-render the ruleset
  # with SSH wide open and the handler would apply it.
  local knock_on=false seq_prompt
  if [[ "$PREKNOCK" == "true" ]]; then
    knock_on=true
    seq_prompt="New knock sequence to configure [keep $KNOCK_SEQ]: "
  else
    ask_yn "Enable port knocking on the host? [y/N]: " n
    [[ "$REPLY_YN" == true ]] && knock_on=true
    seq_prompt="Knock sequence to configure [$KNOCK_DEFAULT]: "
  fi

  if [[ "$knock_on" == "true" ]]; then
    read -rp "$seq_prompt" ANS
    local new_seq=${ANS:-${KNOCK_SEQ:-$KNOCK_DEFAULT}}
    echo "Sources that reach SSH without knocking - your way back in if the"
    echo "sequence is wrong. Space-separated CIDRs, e.g. 203.0.113.7/32"
    echo "This replaces the list on the host, so re-enter any you want to keep."
    read -rp "Bypass sources (Enter for none): " BYPASS

    local json
    json=$(python3 -c '
import json, sys
out = {"ssh_port_knocking": True,
       "knock_sequence": [int(p) for p in sys.argv[1].split()]}
bypass = sys.argv[2].split()
if bypass:
    out["allowed_ssh_v4"] = bypass
print(json.dumps(out))' "$new_seq" "$BYPASS")
    EXTRA_ARGS+=(-e "$json")

    if [[ -z "$BYPASS" ]]; then
      echo ""
      echo "WARNING: no bypass source - your own IP is NOT whitelisted either."
      echo "         This run finishes over its open connection; after it every"
      echo "         SSH login must knock first: ./knock.sh HOST, or answer y to"
      echo "         'Knock before connecting?' on the next run.sh."
    fi
    if [[ "$new_seq" != "${KNOCK_SEQ:-}" && "$PREKNOCK" == "true" ]]; then
      echo ""
      echo "NOTE: sequence changes to '$new_seq'. Use that one next time."
    fi
  fi
}

# Maps a menu token - a number or a role name - to a role.
role_for() {
  case "$1" in
    1|os_configure)          echo os_configure ;;
    2|openvpn)               echo openvpn ;;
    3|openvpn_client|openvpn-client) echo openvpn_client ;;
    4|ssh_notify|ssh-notify) echo ssh_notify ;;
    5|docker)                echo docker ;;
    6|nginx)                 echo nginx ;;
    7|php)                   echo php ;;
    8|mysql)                 echo mysql ;;
    9|mariadb)               echo mariadb ;;
    10|postgres|postgresql)  echo postgres ;;
    11|redis)                echo redis ;;
    12|auto_updates|auto-updates) echo auto_updates ;;
    13|fail2ban)             echo fail2ban ;;
    14|k3s)                  echo k3s ;;
    15|server_scan|server-scan|scan) echo server_scan ;;
    *) return 1 ;;
  esac
}

SELECTED=()
while true; do
  echo ""
  echo "Choose what to run - numbers or names, several at once:"
  echo " 1) os_configure      base OS, sshd, firewall, sysctl"
  echo " 2) openvpn"
  echo " 3) openvpn_client"
  echo " 4) ssh_notify        Telegram/Mattermost alert on every SSH login"
  echo " 5) docker"
  echo " 6) nginx"
  echo " 7) php"
  echo " 8) mysql"
  echo " 9) mariadb           pick one of mysql/mariadb, not both"
  echo "10) postgres"
  echo "11) redis"
  echo "12) auto_updates      unattended-upgrades / dnf-automatic (security updates)"
  echo "13) fail2ban"
  echo "14) k3s               + helm + k9s alongside it"
  echo "15) server_scan       read-only scan -> HTML report on this machine"
  echo " 0) exit"
  echo ""
  echo "Examples:  1        just os_configure (the default)"
  echo "           1 2 5    os_configure + openvpn + docker"
  echo "           openvpn docker"
  read -rp "Enter your choice (default: os_configure): " -a CHOICES

  [[ ${#CHOICES[@]} -eq 0 ]] && CHOICES=(1)
  if [[ "${CHOICES[0]}" == "0" || "${CHOICES[0]}" == "exit" ]]; then
    echo "Exiting..."
    exit 0
  fi

  SELECTED=()
  bad=""
  for tok in "${CHOICES[@]}"; do
    if r=$(role_for "${tok,,}"); then
      # keep the order of the menu, and never list a role twice
      [[ " ${SELECTED[*]:-} " == *" $r "* ]] || SELECTED+=("$r")
    else
      bad="$bad $tok"
    fi
  done

  if [[ -n "$bad" ]]; then
    echo "Not a valid choice:$bad"
    echo "Use the numbers 1-17 or the role names, 0 to exit."
    continue
  fi
  break
done

# Re-order the selection into menu order: that is the order site.yml runs the
# roles in, so it is the order worth showing.
ORDERED=()
for r in os_configure openvpn openvpn_client ssh_notify docker k3s nginx php mysql mariadb postgres redis auto_updates fail2ban server_scan; do
  [[ " ${SELECTED[*]} " == *" $r "* ]] && ORDERED+=("$r")
done
SELECTED=("${ORDERED[@]}")

echo ""
echo "Will run: ${SELECTED[*]}"

WITH_OS_CONFIGURE=false
[[ " ${SELECTED[*]} " == *" os_configure "* ]] && WITH_OS_CONFIGURE=true

# openvpn needs its firewall rules, and those belong to os_configure.
WANT_VPN_RULES=false
[[ " ${SELECTED[*]} " == *" openvpn "* ]] && WANT_VPN_RULES=true

if [[ ${#SELECTED[@]} -eq 1 ]]; then
  # A single role: run its own playbook, nothing else.
  PLAYBOOK="${SELECTED[0]}.yml"
  if [[ "$WANT_VPN_RULES" == "true" ]]; then
    echo ""
    echo "NOTE: the VPN firewall rules live in os_configure. Run it with"
    echo "      iptables_openvpn_rules=true, or select os_configure too,"
    echo "      otherwise the VPN port stays closed."
  fi
else
  # Several roles, or os_configure among them: site.yml drives the whole set.
  PLAYBOOK="site.yml"
  INSTALL_VARS="install_os_configure=$WITH_OS_CONFIGURE"
  for r in openvpn openvpn_client ssh_notify docker k3s nginx php mysql mariadb postgres redis auto_updates fail2ban server_scan; do
    if [[ " ${SELECTED[*]} " == *" $r "* ]]; then
      INSTALL_VARS="$INSTALL_VARS install_$r=true"
    fi
  done
fi

if [[ "$WITH_OS_CONFIGURE" == "true" ]]; then
  firewall_questions
fi

[[ " ${SELECTED[*]} " == *" nginx "*      ]] && nginx_questions
[[ " ${SELECTED[*]} " == *" openvpn "*    ]] && openvpn_questions
[[ " ${SELECTED[*]} " == *" ssh_notify "* ]] && ssh_notify_questions

VAULT_ARGS=()

FORK_ARGS=()
if [[ "$PREKNOCK" == "true" ]]; then
  HOST_COUNT=$(tr ',' ' ' <<< "$INVENTORY" | wc -w)
  # Knock concurrently: a knock against a DROPping port takes ~4s to time out,
  # and done in sequence the first host's access window would expire before
  # Ansible ever reaches it.
  echo ""
  echo "Knocking $KNOCK_SEQ on $HOST_COUNT host(s)..."
  for h in $(tr ',' ' ' <<< "$INVENTORY"); do
    KNOCK_SEQUENCE="$KNOCK_SEQ" "$KNOCK_SCRIPT" --knock-only "$h" >/dev/null 2>&1 || true &
  done
  wait
  echo "Knock sent - starting the playbook now, the access window is short."
  # Ansible opens a host's first connection only when a fork is free; with the
  # default of 5 a later host's window could close while it waits.
  if (( HOST_COUNT > 5 )); then
    FORK_ARGS=(--forks "$HOST_COUNT")
  fi
fi

CMD=(ansible-playbook "$PLAYBOOK" -i "${INVENTORY}," -e "ansible_user=$USER_NAME")
[[ -n "$FW_VARS" ]] && CMD+=(-e "$FW_VARS")
[[ -n "${INSTALL_VARS:-}" ]] && CMD+=(-e "$INSTALL_VARS")
[[ -n "$NGINX_VARS" ]] && CMD+=(-e "$NGINX_VARS")
[[ -n "$VPN_VARS" ]] && CMD+=(-e "$VPN_VARS")
[[ -n "$SSH_NOTIFY_VARS_FILE" ]] && CMD+=(-e "@$SSH_NOTIFY_VARS_FILE")
[[ -n "${SSH_KEY_PATH:-}" ]] && CMD+=(--private-key "$SSH_KEY_PATH")
CMD+=("${EXTRA_ARGS[@]}" "${FORK_ARGS[@]}" "${AUTH_ARGS[@]}" "${VAULT_ARGS[@]}")

echo ""
echo "Executing command:"
echo "  ${CMD[*]}"
"${CMD[@]}"
