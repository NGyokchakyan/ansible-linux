# ansible-linux

[![lint](https://github.com/NGyokchakyan/ansible-linux/actions/workflows/lint.yml/badge.svg)](https://github.com/NGyokchakyan/ansible-linux/actions/workflows/lint.yml)

**English** | [Русский](README.ru.md)

Ansible roles that take a fresh **Ubuntu/Debian** or **Rocky Linux / RHEL 9–10**
server to a hardened, ready-to-use state. One role per concern, one playbook per
role, and an interactive launcher (`run.sh`) that asks only what it needs.

- **Hardened by default** – key-only SSH, `DROP`-policy iptables for IPv4 and
  IPv6, optional port knocking, kernel/network sysctl hardening, SELinux
  enforcing on Rocky/RHEL.
- **Safe to re-run** – firewall changes roll back automatically if they cut the
  connection; a rerun does not upgrade the OS, jump a database to a new major,
  or drop an existing Redis password.
- **Both distro families** from the same tasks – no hardcoded versions or
  codenames.

---

## Contents

- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Before the first run](#before-the-first-run)
- [Roles](#roles)
- [What `run.sh` asks](#what-runsh-asks)
- [Port knocking](#port-knocking)
- [Firewall](#firewall)
- [SSH hardening](#ssh-hardening)
- [Safety on existing servers](#safety-on-existing-servers)
- [Persistent settings](#persistent-settings)
- [Secrets](#secrets)
- [Distribution notes](#distribution-notes)
- [Role notes](#role-notes)
- [Tested on](#tested-on)
- [Layout](#layout)

---

## Requirements

**Control machine** (where you run Ansible):

- `ansible-core` 2.14 or newer
- collections from `requirements.yml` (`community.general`, `ansible.posix`)
  ```bash
  ansible-galaxy collection install -r requirements.yml
  ```
- `bash`, `python3`, `ssh`; `sshpass` only if you log in with a password

**Target hosts:** Ubuntu 22.04 / 24.04, Debian, Rocky Linux 9 / 10, RHEL 9 / 10,
reachable over SSH as `root` or a user with `sudo`.

## Quick start

```bash
git clone git@github.com:NGyokchakyan/ansible-linux.git
cd ansible-linux
./run.sh
```

`run.sh` asks for the host, how to log in, and which roles to run. Pick roles by
number or name, several at once:

```
Enter your choice (default: os_configure): 1 6 7 9
Will run: os_configure nginx php mariadb
```

One role runs its own playbook; several run through `site.yml` in a fixed order
(`os_configure` always first, so the firewall is in place before anything else).

Without the launcher:

```bash
ansible-playbook os_configure.yml -i "1.2.3.4," -e "ansible_user=root"
ansible-playbook site.yml -i "1.2.3.4," -e "install_nginx=true install_php=true"
```

## Before the first run

Two files ship **empty on purpose** – fill them in locally and do not commit
them:

| File | What to put there |
|---|---|
| `os_configure/templates/authorized_keys.j2` | Public key(s) for `root`, one per line. When it has keys, `os_configure` **replaces** root's `authorized_keys` with exactly these – include the key you connect with. Left empty, root's keys on the host are not touched. |
| `hosts` | Optional static inventory. `run.sh` and the examples pass hosts with `-i "1.2.3.4,"`, so it can stay empty. |

**Change `knock_sequence`** in `os_configure/defaults/main.yml` before enabling
port knocking – the default is public in this repository.

## Roles

| # | Role | What it does |
|---|---|---|
| 1 | `os_configure` | Root SSH keys, hardened sshd, base packages, the whole iptables/ip6tables ruleset (with optional port knocking), sysctl tuning and hardening, limits, SELinux enforcing (Rocky/RHEL), journald limits, timestamped bash history, weekly fstrim |
| 2 | `openvpn` | OpenVPN server, PKI, client/revoke scripts, optional login+password auth |
| 3 | `openvpn_client` | OpenVPN client package |
| 4 | `ssh_notify` | Telegram or Mattermost alert on every SSH login (or root only) |
| 5 | `docker` | Docker CE from download.docker.com; keeps its chains in the boot ruleset |
| 6 | `nginx` | nginx mainline from nginx.org with a tuned `nginx.conf` (TLS 1.2/1.3, Cloudflare real IP, gzip). Opt-in: vhost, Let's Encrypt via certbot, `/opt/certs` + symlinks |
| 7 | `php` | PHP 8.4 (ondrej PPA / Remi module), `php.ini`, FPM pool with `disable_functions` for web requests only |
| 8 | `mysql` | MySQL 8.4, listening on `127.0.0.1` only (3306 and X Protocol 33060) |
| 9 | `mariadb` | MariaDB on `127.0.0.1` (or socket only), utf8mb4, slow log, non-interactive secure-installation |
| 10 | `postgres` | PostgreSQL, latest major from the official PGDG repo |
| 11 | `redis` | Redis (on EL10 from Remi – AppStream there ships only Valkey), bind/port/password, optional memory limit + LRU |
| 12 | `auto_updates` | unattended-upgrades / dnf-automatic, security updates only |
| 13 | `fail2ban` | Bans repeated SSH auth failures via iptables |
| 14 | `k3s` | k3s (server or agent) + helm + k9s, `~/.kube/config` ready |
| 15 | `server_scan` | Read-only snapshot of a host → HTML report on your machine |

`mysql` and `mariadb` are mutually exclusive – each refuses to run if the other
is installed.

**`os_configure` owns the firewall.** No other role writes iptables rules.
`docker` only saves the live tables back to the boot file, because dockerd adds
its own chains at start.

## What `run.sh` asks

Common to every run: target host(s), login method (password or SSH key), user
name, and whether the host is already behind port knocking.

With a key, it also asks for the key path and passphrase. A passphrase unlocks
the key into a throwaway `ssh-agent` for that run only (killed on exit); it is
never put on a command line. A wrong passphrase fails within 15 seconds instead
of hanging.

Per role:

| Role | Questions |
|---|---|
| `os_configure` | Who may reach 80/443 (Cloudflare only / everyone / nobody), OpenVPN rules, port knocking, its sequence and bypass list |
| `nginx` | Vhost domain (Enter = none), Let's Encrypt e-mail (Enter = no certbot), create `/opt/certs` + symlinks (y/N) |
| `openvpn` | Server public address, VPN network, port, certificates only or certificates + login/password |
| `ssh_notify` | Telegram token + chat id or Mattermost webhook; every login or root only |

Selecting `openvpn` turns on the OpenVPN firewall rules automatically, with the
same network and port, so the daemon and the firewall always agree.

## Port knocking

Off by default. With `ssh_port_knocking: true`, port 22 is closed until the
client hits three ports in order, each within `knock_window` seconds (15) of the
previous one. The last knock opens SSH for that address for
`knock_access_time` seconds (15); the session stays up after that.

```bash
./knock.sh host.example.com root           # knock, then open an SSH session
./knock.sh --knock-only host.example.com   # knock only, e.g. before ansible-playbook
KNOCK_SEQUENCE="1111 2222 3333" ./knock.sh host.example.com
```

- **Your own IP is not whitelisted.** The bypass list is exactly what you enter
  (`allowed_ssh_v4` / `allowed_ssh_v6`). The play survives its own firewall
  change without it: `ansible.cfg` keeps one SSH master connection for the whole
  run, opened before the firewall changes and kept alive by the
  `ESTABLISHED,RELATED` rule. After the run, every new login knocks first.
- **IPv4 and IPv6 are both covered** – the same knocking rules are rendered into
  `ip6tables`.
- `run.sh` can knock for you before connecting (all hosts in parallel), and then
  keeps knocking enabled in the ruleset it deploys.
- The sequence must be three distinct ports, not `ssh_port`, and **not in
  ascending order** (an ordinary port scan would complete it). The role checks
  this.
- Want a way in that does not depend on the sequence? Put a jump host or office
  range in `allowed_ssh_v4` / `allowed_ssh_v6`.
- `knock_keep_current_client: true` brings back permanent whitelisting of the
  address the play connected from.

Knocks are plain TCP SYNs and can be replayed by anyone who sees your traffic.
Port knocking hides SSH from mass scans; it does not replace key-only auth.

## Firewall

`os_configure` renders the full ruleset: `INPUT` and `FORWARD` default to
`DROP`, loopback and established connections are allowed, then SSH, then
80/443, then ICMP.

| Variable | Default | Effect |
|---|---|---|
| `iptables_allow_cloudflare` | `true` | Only Cloudflare ranges (`os_configure/vars/main.yml`) reach 80/443 |
| `iptables_allow_http_any` | `false` | 80/443 open to everyone; overrides the line above |
| `iptables_openvpn_rules` | `install_openvpn` | VPN NAT, VPN port, `tun+` input, forwarding |
| `iptables_allow_icmp` | `true` | Answer pings |

- Rules are applied with `community.general.iptables_state`, which **rolls back
  by itself** if the new ruleset cuts Ansible's connection.
- Every run checks the **live** policy of iptables and ip6tables, not just the
  saved file, and reloads whichever is not actually `DROP` – a run that died
  half-way cannot leave a family open.
- Both rulesets are enabled at boot (`iptables.service` / `netfilter-persistent`).
- The Cloudflare list is shared with nginx's `set_real_ip_from`, so the firewall
  and the real-IP config never disagree.

## SSH hardening

`os_configure` writes the whole `sshd_config` and validates it with `sshd -t`
before applying.

Always on: public-key auth only (`AuthenticationMethods publickey`), no
passwords or keyboard-interactive, root by key only, `LoginGraceTime 30`,
`MaxStartups 10:30:60`, `LogLevel VERBOSE` (logs the key fingerprint of every
login), `UseDNS no`, no tunnels, no user environment.

| Variable | Default | Effect |
|---|---|---|
| `ssh_port` | `22` | SSH port (labelled for SELinux automatically on Rocky/RHEL) |
| `ssh_max_auth_tries` | `4` | Failed attempts per connection |
| `ssh_client_alive_interval` | `300` | Seconds between keepalives to an idle client |
| `ssh_client_alive_count_max` | `2` | Missed keepalives before disconnect |
| `ssh_allow_tcp_forwarding` | `false` | `ssh -L/-R` – set `true` if you reach a database through an SSH tunnel |
| `ssh_allow_agent_forwarding` | `false` | `ssh -A` |
| `ssh_x11_forwarding` | `false` | X11 forwarding |

Other hardening in `os_configure` (`sysctl_hardening: true`): no ICMP redirects
or source routing (IPv4 and IPv6), `kptr_restrict=2`, `dmesg_restrict=1`,
`suid_dumpable=0`. On Rocky/RHEL, SELinux is switched to enforcing – unless AVC
denials were logged since boot, in which case it stays permissive with a
warning (`selinux_enforce: false` disables this).

## Safety on existing servers

| Behaviour | Default | Change with |
|---|---|---|
| Full OS upgrade (`dnf '*' latest` / `apt dist-upgrade`) | off – it restarts services and pulls new majors | `os_upgrade: true` |
| PostgreSQL major (both families) | kept if one is installed; newest PGDG on a fresh host. A pin that differs from the installed major stops the run | `postgres_major_pin: "18"`, `postgres_allow_major_change: true` |
| Redis password | only ever set, never removed; a non-localhost `redis_bind` with no password stops the run | `redis_requirepass` |
| Package versions | installed once, not upgraded on rerun (`state: present`) | `os_upgrade` / `auto_updates` |
| k3s admin kubeconfig | `0600`, root only | `k3s_kubeconfig_mode` |
| SSH host keys | recorded on first connect, a changed key fails the run (`StrictHostKeyChecking=accept-new` in `ansible.cfg`) | – |
| Repo packages (Remi, PGDG) | GPG key checked against a pinned fingerprint, then imported; packages signature-checked | – |

## Persistent settings

`run.sh` answers apply to one run. For settings a host should keep, use group
or host vars:

```yaml
# group_vars/web.yml
ssh_port_knocking: true
knock_sequence: [41027, 18355, 52990]   # your own, not the default
allowed_ssh_v4:
  - 203.0.113.7/32
domain: example.org
certbot_email: admin@example.org
redis_maxmemory: 1gb
```

## Secrets

`ssh_notify`'s token or webhook URL is written by `run.sh` to a `0600` temp file
and passed as `-e @file` (deleted on exit) – never as `-e key=value`, because
`run.sh` prints the command before running it. Running `ssh_notify.yml`
directly, do the same or keep them in an `ansible-vault` encrypted `group_vars`
file. Never put real passwords in `defaults/`.

## Distribution notes

Each role has a `RedHat` and a `Debian` block. Versions and codenames are never
hardcoded: RedHat repo URLs use `ansible_distribution_major_version`, apt repos
use `ansible_distribution_release`.

| | Ubuntu / Debian | Rocky / RHEL 9–10 |
|---|---|---|
| Extra repos | ondrej PPA, nginx.org, download.docker.com (`ubuntu` or `debian`), PGDG | EPEL + CRB, Remi, nginx.org, download.docker.com, PGDG |
| Firewall packages | `iptables`, `iptables-persistent` | `iptables-nft`, `iptables-nft-services` |
| Ruleset files | `/etc/iptables/rules.v4`, `rules.v6` | `/etc/sysconfig/iptables`, `ip6tables` |
| Disabled firewall | `ufw` | `firewalld` (stopped, disabled, masked) |
| PHP 8.4 | `php8.4-*`, service `php8.4-fpm` | Remi module `php:remi-8.4`, `php-*`, service `php-fpm` |
| MySQL 8.4 | `mysql-server`, service `mysql` | EL9: module `mysql:8.4`; EL10: `mysql8.4-server`. Service `mysqld` |
| Redis | `redis-server` | EL9: AppStream `redis`; EL10: Remi module `redis:remi-8.12` |

Rocky/RHEL extras handled by the roles: SELinux labels for a custom SSH or VPN
port, nginx's pid/log/cache files and certificate directories (`cert_t` for
`/opt/certs` and `/etc/letsencrypt`), `httpd_can_network_connect` for the nginx
proxy vhost.

## Role notes

- **nginx** – Only nginx itself is unconditional. The vhost
  (`conf.d/<domain>.conf`, proxies to `localhost:8000`), certbot and
  `/opt/certs` are created only when asked for (`domain`, `certbot_email`,
  `nginx_certs_dir`).
- **php** – `exec`, `shell_exec`, `system`, `passthru`, `popen`, `pcntl_exec` are
  disabled for web requests in the FPM pool; the CLI (WP-CLI, artisan, cron)
  keeps them. Change with `php_fpm_disable_functions` (`""` = nothing disabled).
- **mariadb** – `mariadb_skip_networking: true` for socket only (Docker
  containers then cannot reach it). Root keeps unix-socket auth – no password
  to store.
- **redis** – An empty `redis_requirepass` leaves the current password alone.
  Without `redis_maxmemory` Redis has no memory limit. For a cache
  set e.g. `1gb` (with `allkeys-lru`); if the instance also holds sessions or
  queues, use a separate one.
- **fail2ban** – An `os_configure` firewall reload wipes fail2ban's chain until
  fail2ban restarts. Run `systemctl restart fail2ban` after an `os_configure`
  change if that gap matters.
- **k3s** – Opens nothing in the firewall. Reach the API (6443) over the OpenVPN
  tunnel, which `os_configure` allows in full when `iptables_openvpn_rules` is
  on. `~/.kube/config` is a symlink to `/etc/rancher/k3s/k3s.yaml` for the users
  in `k3s_kubeconfig_users` (default `root`). The kubeconfig is `0600` (it holds
  cluster-admin credentials); give other users their own RBAC-limited one.
- **server_scan** – A quick "what's on this box" snapshot (OS, resources,
  network, users, sudoers, services, Docker, cron, pending updates), not a
  forensic audit. The report goes to `reports/` on your machine; nothing is
  written to the scanned host.

## Tested on

| Target | Status |
|---|---|
| Rocky Linux 10 | Run against a live host: `os_configure`, `nginx`, `mysql`, `postgres`, `redis`, `k3s`, `server_scan` |
| Ubuntu 24.04 | `server_scan` run against a live host (the dash `pipefail` bug found there is fixed) |
| Every push (GitHub Actions) | `yamllint --strict`, ShellCheck, `ansible-playbook --syntax-check`, `ansible-lint` (production profile) |
| Everything else | Syntax check and template rendering only |

Expect to adjust a package name on a distro release that has not been run yet –
most likely PHP extensions or a module stream.

## Layout

```
.
├── ansible.cfg          # inventory = ./hosts, SSH ControlPersist, host keys accept-new
├── hosts                # static inventory (empty)
├── run.sh               # interactive launcher
├── knock.sh             # port-knocking client, bash only
├── site.yml             # several roles in one run, each gated by install_<role>
├── requirements.yml     # Ansible collections
├── .ansible-lint .yamllint .github/workflows/lint.yml   # CI
├── <role>.yml           # one playbook per role
└── <role>/              # defaults handlers meta tasks templates tests vars
```
