# ansible-playbooks — состояние и план

## Сделано (2026-12-01, перенос из rocky-linux-10-production-guide.pdf / os-tun-rocky.sh)

Сравнили роли с гайдом и скриптом, перенесли только то, что лучше нашего.
Файрвол и SSH-механику (откат iptables, `sshd -t`, knocking) оставили свои — они сильнее.

- `os_configure`: sysctl-hardening (redirects, source route, kptr/dmesg, suid_dumpable),
  `dirty_*`, `max_map_count`, `ip_local_port_range` 10240+ (было 1024 — эфемерный порт мог
  занять 3306/6379), `overcommit_memory` опционально (по умолчанию не трогаем);
  sshd: LogLevel VERBOSE, LoginGraceTime, MaxStartups, запрет TCP/agent forwarding
  (`ssh_allow_tcp_forwarding` — включить, если нужны туннели к БД); SELinux → enforcing,
  но только если с загрузки нет AVC-denials; journald-лимиты; history.sh с histappend;
  fstrim.timer.
- `mariadb`: конфиг `99-ansible.cnf` + неинтерактивный secure-installation.
- `php`: `disable_functions` в FPM-пуле (CLI не затронут), +gd/soap/redis/igbinary/sodium.
- `redis`: на EL10 ставится настоящий Redis 8.x из Remi (`remi-modular`, поток `redis_remi_stream`, по умолчанию 8.12) — в AppStream EL10 только Valkey; опциональные maxmemory/LRU.
- Не взяли: nofile 262144 (не нужно без нагрузки), `fs.file-max`/`nr_open` из скрипта
  (на systemd скорее понижают), глобальный overcommit=1, Cloudflare-скрипт (у нас лучше —
  атомарно и переживает reboot), Redis из исходников (Remi-пакет обновляется через dnf, сборку пришлось бы обновлять руками).
- Не проверено на живом хосте — только syntax-check, рендер шаблонов, `sshd -t`.

## Сделано (2026-12-01, run.sh: путь к ключу + passphrase)

Баг-репорт: в режиме `key` при подключении к реальному хосту вышло
`ssh_askpass: exec(/usr/lib/ssh/ssh-askpass): No such file or directory` →
`Permission denied` — ключ (`~/.ssh/id_rsa`) оказался с passphrase, агент не
запущен, GUI-askpass на машине нет. По факту проблема была не в скрипте, а
в окружении (агент не настроен) — но раз уж обнаружилось, сделал так, чтобы
`run.sh` решал это сам:

- В режиме `key` теперь спрашивает **путь к приватному ключу** (Enter —
  дефолтные identity ssh, `~/.ssh/id_rsa`/`id_ed25519`/...) и **passphrase**
  (Enter — нет пароля, как раньше).
- Если passphrase указан — ключ расшифровывается в одноразовый `ssh-agent`
  только на этот запуск (убивается на выходе через `trap`), через
  `SSH_ASKPASS` — сама passphrase никогда не попадает в аргументы команды
  (не светится в `ps`/логах), не идёт через стандартный tty-промпт ssh.
- **Важный найденный баг при тестировании (не в продовом коде, в моей же
  первой реализации):** `ssh-add` с неверной passphrase через
  `SSH_ASKPASS_REQUIRE=force` не фейлится — зависает навечно, повторяя
  один и тот же (неверный) ответ askpass. Обёрнуто в `timeout 15` —
  неверный пароль падает за 15 сек с понятной ошибкой, а не висит скрипт.
  Проверено на одноразовом тестовом ключе (правильный/неправильный пароль),
  не на реальном ключе пользователя — passphrase так и не вводилась мной,
  весь ввод интерактивный.
- Путь к ключу (если указан) также передаётся в сам `ansible-playbook` как
  `--private-key`, не только в `ssh-add`.

## Что есть сейчас (роли)

| Роль | Что делает |
|---|---|
| `os_configure` | SSH-ключи, sshd, весь iptables (+ port knocking), sysctl, limits — владеет firewall |
| `nginx` | nginx mainline, vhost, certbot |
| `php` | PHP 8.4 + FPM |
| `mysql` | MySQL 8.4 server — выбрать его или `mariadb`, не оба |
| `mariadb` | MariaDB server — выбрать его или `mysql`, не оба |
| `postgres` | PostgreSQL, latest major из официального PGDG-репо, обе семьи |
| `redis` | Redis, минимально — install + bind/port/requirepass, остальное дефолты пакета |
| `openvpn` / `openvpn_client` | OpenVPN сервер (PKI, клиенты, опц. login+pass) / клиентский пакет |
| `docker` | Docker CE, сохраняет свои iptables-цепочки в boot-файл |
| `ssh_notify` | PAM-хук на sshd — уведомление в Telegram/Mattermost на каждый SSH-логин |
| `auto_updates` | unattended-upgrades / dnf-automatic — только security, сторонние репо (nginx.org/docker/PGDG/Remi/PPA) не трогает |
| `fail2ban` | бан за перебор SSH-пароля через iptables |
| `k3s` | k3s (server/agent) + helm + k9s вместе, KUBECONFIG прописан для интерактивного шелла |

Дистрибутивы: Ubuntu/Debian (любой, код не хардкодит codename) + Rocky/RHEL 9 и 10.
Запуск: `./run.sh` (интерактивно) или `ansible-playbook <role>.yml` / `site.yml` напрямую.

## Что сделано в этом заходе (2026-12-01)

**Критические баги (ломали работу или могли закрыть SSH-доступ):**
- `os_configure`: в `sshd_config.j2` не было директивы `Port` — при нестандартном `ssh_port` sshd слушал 22, а firewall открывал/knock'ал другой порт → потеря доступа. Исправлено.
- `openvpn`: `revokeClientCert.sh.j2` перезапускал хардкоженный `openvpn@server` вместо фактически выбранного юнита (`openvpn_unit`) — на Rocky/RHEL легаси-юнит замаскирован, скрипт падал после отзыва сертификата. Исправлено.
- `openvpn`: `manageVpnUser.sh.j2` делал `chown root:nogroup` — группы `nogroup` нет на RedHat-семье, падало при `vpn_auth_user_pass: true` на Rocky. Исправлено (теперь `{{ vpn_nobody_group }}`).

**Поддержка Rocky/RHEL 9 (была только 10):**
- `php`, `nginx`, `docker`: URL репозиториев (Remi, nginx.org, download.docker.com) были хардкожены на `/10/` — теперь `{{ ansible_distribution_major_version }}`.
- `mysql`: на el9 есть dnf-модульность (её нет на el10) — добавлено `dnf module enable mysql:8.4` перед установкой; пакет выбирается по major-версии.
- `meta/main.yml` всех ролей: EL `["9","10"]`.
- README обновлён (таблица дистрибутивов, дисклеймер «не проверено на живом хосте»).

**Ubuntu 24/26:** 24.04 уже полностью поддерживается. Код не хардкодит codename ни для nginx.org, ни для Docker apt-репо (`ansible_distribution_release`), ни для ondrej PPA — так что 26.04 заработает сам, как только апстримы (nginx.org / download.docker.com / ondrej PPA) выпустят пакеты под её codename. Фиксировать в коде нечего, только проверить на день запуска.

Ничего не закоммичено — изменения лежат в рабочем дереве.

## Сделано дополнительно

- По просьбе: порядок запуска при выборе нескольких ролей изменён на `os_configure → openvpn → openvpn_client → ssh_notify → docker → nginx → php → mysql → mariadb → postgres → redis` .
- `run.sh`: невалидный ответ на бинарные вопросы (`[p/K]`, `[y/N]`, `[All/root]`) теперь переспрашивается, 3 неверных подряд — выход из скрипта (раньше тихо падало в дефолт).

## os_configure — доп. проверка и тюнинг (2026-12-01)

Все пункты ниже по просьбе «исправь все» — применены:

- **SELinux + нестандартный `ssh_port` на Rocky/RHEL.** SELinux не пускает sshd забиндиться на порт без метки `ssh_port_t`; `sshd -t` эту ошибку не ловит, сервис после restart просто не поднимается — потеря SSH. Добавлено `semanage port -a -t ssh_port_t` (как уже было у `openvpn` для своего порта), только когда `ssh_port != 22`.
- **Симметричный rollback на RedHat.** iptables-рестарт на RedHat был плоским `service: restarted` без защитной сетки — на Debian `community.general.iptables_state` умеет сам откатиться при потере связи. Теперь RedHat работает так же (+ отдельно `enabled: yes` для загрузки при старте, раз сам modul не трогает systemd).
- **Единый источник Cloudflare-диапазонов.** `nginx.conf.j2` раньше хардкодил свой список (`set_real_ip_from`), чуть отличавшийся от `os_configure/vars/main.yml` (один смёрженный `/12` вместо `/13`+`/14`). Теперь `nginx` подгружает тот же файл (`include_vars: os_configure/vars/main.yml`, работает и в `site.yml`, и при самостоятельном запуске `nginx.yml`), шаблон рендерит список циклом.
- **sshd-хардening.** Добавлены `MaxAuthTries` (4), `ClientAliveInterval`/`ClientAliveCountMax` (300/2) — обрывают зависшие/брутфорс-сессии; `X11Forwarding` теперь `no` по умолчанию (headless-сервер), управляется `ssh_x11_forwarding`.
- **SYN-флуд.** `net.ipv4.tcp_syncookies = 1` добавлен в sysctl-шаблон (`sysctl_tcp_syncookies`).

## Остальные пункты аудита — тоже закрыты (2026-12-01)

- **#5 nginx/certbot.** Гейтилось на «vhost-файла ещё нет», а не на «сертификата ещё нет» — второй прогон с впервые указанным `certbot_email` никогда не получал сертификат. Теперь отдельная проверка `stat: /etc/letsencrypt/live/<domain>/fullchain.pem`.
- **#6 php/nginx-user.** `www.conf.j2` хардкодил `user/group nginx` — падало, если `php.yml` запущен без `nginx`. Вынесено в переменные `php_fpm_pool_user`/`php_fpm_pool_group` (дефолт `nginx`, как и раньше) + явный `assert` с понятным сообщением вместо глухой ошибки php-fpm при старте.
- **#7 os_configure+docker.** После пересборки docker-цепочек (из-за flush firewall) теперь сразу `iptables_state: state: saved` в boot-файл — раньше это ждало следующего отдельного прогона роли `docker`.
- **#9 openvpn/changed_when.** `populate initial vpn users` помечен `changed_when: true` явно (комментарий почему: пересчитывается соль каждый раз).
- **#10 пароль в argv.** И в ansible-таске, и внутри `manageVpnUser.sh.j2` пароль больше не передаётся как CLI-аргумент (виден в `ps`/`/proc/<pid>/cmdline`) — через `environment:`/`openssl passwd -stdin`. Позиционный `$3` оставлен для ручного запуска админом.
- **#12 `.ovpn`-клиент.** `user nobody`/`group nogroup` хардкодились — ломает клиента на RHEL/Rocky (там группа `nobody`, не `nogroup`) и на всём, что не Linux. Теперь выключено по умолчанию (`vpn_client_drop_privileges: false`), включается явно с `vpn_client_nobody_group`, если весь парк клиентов — известная ОС.

## Сделано в этом заходе (2026-12-01, после первого прохода)

- `run.sh`: убран захардкоженный дефолт-юзер, auth-промпт стал `[p/K]` (p=PAT, k=key), дефолт юзера теперь `root`.
- `mariadb` — новая роль, альтернатива `mysql`. Обе роли проверяют друг друга через `package_facts` и отказываются ставиться, если другая уже на хосте (3306 + `/var/lib/mysql` конфликтуют).
- `postgres` — новая роль. PGDG-репо на обе семьи: Debian получает unversioned `postgresql` (сам тащит актуальный major), RedHat — `repoquery` на самый новый `postgresqlNN-server` (**не проверено на живом хосте** — синтаксис repoquery под dnf4/dnf5 не гонялся вживую).
- `redis` — новая роль. Минимальное вмешательство (как у mysql/mariadb): ставит пакет, трогает только bind/port/requirepass в уже существующем конфиге, остальное — дефолты пакета. **Риск:** если дистрибутив уже переехал с `redis`/`redis-server` на форк Valkey — имя пакета/сервиса не угадывается автоматически, правится через `redis_package_*`/`redis_service_*`.
- `ssh_notify` — новая роль. PAM-хук (`pam_exec` в `/etc/pam.d/sshd`, `session optional`, срабатывает на `open_session`) постит в Telegram (bot token + chat id) или Mattermost (incoming webhook) — что заполнено, то и используется, можно оба. Секрет никогда не попадает в `-e key=value` командной строки: `run.sh` пишет его во временный файл 0600 и передаёт `-e @file`, иначе он бы светился в "Executing command" на экране. Для постоянного хоста — через `group_vars` (см. README «Persistent settings»), не вводить каждый раз.
- `site.yml`/README/`run.sh`-меню (пункты 10-13) обновлены под новые роли.

Ничего не закоммичено — всё в рабочем дереве.

## Сделано (2026-12-01, auto_updates + fail2ban)

- **`auto_updates`.** Debian: `unattended-upgrades`, только security-origin дистрибутива (сторонние репо этого репо — nginx.org/docker/PGDG/Remi/ondrej PPA — не трогает, версии там под контролем Ansible, не апдейтятся сами). Rocky/RHEL: `dnf-automatic`, `upgrade_type=security`. Автореболут **выключен по умолчанию** (`auto_updates_reboot: false`) — у хостов есть аптайм-чувствительные сервисы (VPN/web/БД); включается явно, на RedHat реализован отдельным systemd-таймером (`needs-restarting -r`), на Debian — штатной опцией unattended-upgrades.
- **`fail2ban`.** Джейл на sshd (учитывает `fail2ban_ssh_port`, т.к. `port = ssh` в fail2ban всегда означает 22 через `/etc/services`, sshd_config не читает). `bantime.increment` — растущий бан для рецидивистов. **Важно:** баны живут прямо в iptables; `os_configure` при своём рестарте полностью пересобирает таблицу и живые баны вместе с цепочкой fail2ban этим стирает — до собственного restart/перезагрузки fail2ban (он сам восстанавливает баны из своей БД при старте). Если это критично — `systemctl restart fail2ban` после правок `os_configure`.
- Добавлены в меню `run.sh` под 14/15, в `site.yml` — в конец цепочки (без зависимостей, порядок не важен).

## Сделано (2026-12-01, k3s)

- **`k3s`.** Одна роль — ставит k3s (`server` или `agent`, через официальный install-скрипт, OS-агностичный, SELinux на Rocky разруливает сам), сразу за ним — `helm` (official get-helm-3) и `k9s` (последний релиз с GitHub, архитектура определяется автоматически). `KUBECONFIG=/etc/rancher/k3s/k3s.yaml` прописывается в `/etc/profile.d/` — `kubectl`/`helm`/`k9s` работают сразу после SSH-логина без танцев с `--kubeconfig`.
- **Firewall не трогает.** 6443/10250 никуда не открываются — расчёт на то, что до API долетаешь через `openvpn`-туннель (`tun+` уже ACCEPT в `os_configure`, если `iptables_openvpn_rules=true`). Если нужен кластер из нескольких публичных нод — это отдельный разговор (межнодовые порты flannel/etcd), сейчас не реализовано.
- В меню `run.sh` — пункт 16. В `site.yml`/execution order — сразу после `docker` (логическая группа "runtime", не связано зависимостью, просто там же по смыслу).

## Сделано (2026-12-01, server_scan)

- **`server_scan`.** Read-only снимок сервера → один HTML-файл. Собирает: OS/uptime/CPU/RAM/диск, сеть + listening ports (`ss -tulpn`), юзеры с login shell (таблица: имя/UID/home/shell), лишние UID 0 (флагуется красным бейджем), количество ключей в `authorized_keys` на юзера, sudoers (`/etc/sudoers`+`/etc/sudoers.d/`), запущенные сервисы, docker-контейнеры (если docker есть), crontabs всех юзеров, эффективный sshd-конфиг (`PermitRootLogin`/`PasswordAuthentication`/`Port`), количество доступных обновлений.
- **Не security-аудит.** Это инвентарь/снапшот, не поиск компрометации (без проверки целостности пакетов, SUID, удалённых exe-процессов и т.п.) — за этим у тебя уже есть `server-audit` в Claude Code отдельно, не стал путать два инструмента.
- **Файл рендерится на управляющей машине** (`delegate_to: localhost`), не на сканируемом сервере — на хосте ничего не остаётся. Путь по умолчанию `reports/<host>-<дата>.html` рядом с плейбуками (`server_scan_output_dir` — переопределяемо). `reports/` добавлен в `.gitignore`.
- Прогнал локально (`-i "localhost,"`) end-to-end — реально рендерит корректный HTML с таблицами/бейджами, не просто синтаксис-чек.
- Пункт меню 17 в `run.sh`; в `site.yml` — последним в цепочке (чтобы снимок отражал итоговое состояние после всех остальных ролей, если гонять через `site.yml`).

## Backlog — что дальше

Из прошлого списка (postgres/redis/auto_updates/fail2ban/k3s) готово. Осталось: **WordPress** — жду деталей (что и как), и что скажешь ещё.

### `wordpress`
- Зависит от `nginx`+`php`+`mysql` — явная зависимость в `meta` или просто документируется (как сейчас у `php`→`nginx`)?
- Откуда "скачать сразу": последний релиз с wordpress.org (curl+tar), или git-репозиторий темы/плагинов?
- БД: создаёт свою через `mysql`-роль (новый юзер/база) или подключается к существующей?
- `wp-config.php` — секреты (DB-пароль, salts) через ansible-vault?
- Домен/vhost — через существующую переменную `domain` в `nginx`, или отдельная?

### Что ещё
Скажи, что добавляем дальше (список ролей/сервисов) — заведу тем же списком, с вопросами по каждой, и будем делать по одной.
