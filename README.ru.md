# ansible-linux

[![lint](https://github.com/NGyokchakyan/ansible-linux/actions/workflows/lint.yml/badge.svg)](https://github.com/NGyokchakyan/ansible-linux/actions/workflows/lint.yml)

[English](README.md) | **Русский**

Ansible-роли, которые приводят свежий сервер на **Ubuntu/Debian** или
**Rocky Linux / RHEL 9–10** в защищённое и готовое к работе состояние. Одна роль
на одну задачу, один плейбук на роль и интерактивный запускатор (`run.sh`),
который спрашивает только то, что нужно.

- **Защита по умолчанию**: SSH только по ключам, iptables с политикой `DROP` для
  IPv4 и IPv6, port knocking по желанию, sysctl-харденинг ядра и сети, SELinux
  enforcing на Rocky/RHEL.
- **Можно запускать повторно**: изменения файрвола сами откатываются, если
  обрывают соединение; повторный прогон не обновляет ОС, не переводит базу на
  новую major-версию и не снимает уже стоящий пароль Redis.
- **Обе семьи дистрибутивов** в одних и тех же задачах, без захардкоженных
  версий и кодовых имён.

---

## Содержание

- [Требования](#требования)
- [Быстрый старт](#быстрый-старт)
- [Перед первым запуском](#перед-первым-запуском)
- [Роли](#роли)
- [Что спрашивает `run.sh`](#что-спрашивает-runsh)
- [Port knocking](#port-knocking)
- [Файрвол](#файрвол)
- [Защита SSH](#защита-ssh)
- [Безопасность на работающих серверах](#безопасность-на-работающих-серверах)
- [Постоянные настройки](#постоянные-настройки)
- [Секреты](#секреты)
- [Особенности дистрибутивов](#особенности-дистрибутивов)
- [Заметки по ролям](#заметки-по-ролям)
- [Где проверено](#где-проверено)
- [Структура](#структура)

---

## Требования

**Управляющая машина** (где запускается Ansible):

- `ansible-core` 2.14 или новее
- коллекции из `requirements.yml` (`community.general`, `ansible.posix`)
  ```bash
  ansible-galaxy collection install -r requirements.yml
  ```
- `bash`, `python3`, `ssh`; `sshpass` нужен, только если входите по паролю

**Целевые серверы:** Ubuntu 22.04 / 24.04, Debian, Rocky Linux 9 / 10,
RHEL 9 / 10, доступные по SSH под `root` или пользователем с `sudo`.

## Быстрый старт

```bash
git clone git@github.com:NGyokchakyan/ansible-linux.git
cd ansible-linux
./run.sh
```

`run.sh` спрашивает хост, способ входа и какие роли запустить. Роли выбираются
номерами или именами, можно несколько сразу:

```
Enter your choice (default: os_configure): 1 6 7 9
Will run: os_configure nginx php mariadb
```

Одна роль запускается своим плейбуком, несколько идут через `site.yml` в
фиксированном порядке (`os_configure` всегда первым, чтобы файрвол был на месте
раньше всего остального).

Без запускатора:

```bash
ansible-playbook os_configure.yml -i "1.2.3.4," -e "ansible_user=root"
ansible-playbook site.yml -i "1.2.3.4," -e "install_nginx=true install_php=true"
```

## Перед первым запуском

Два файла **специально лежат пустыми**. Заполните их у себя и не коммитьте:

| Файл | Что туда положить |
|---|---|
| `os_configure/templates/authorized_keys.j2` | Публичные ключи для `root`, по одному на строку. Если ключи есть, `os_configure` **заменяет** `authorized_keys` root ровно ими, так что добавьте ключ, которым подключаетесь. Если файл пустой, ключи root на сервере не трогаются. |
| `hosts` | Необязательный статический inventory. `run.sh` и примеры передают хосты через `-i "1.2.3.4,"`, так что файл может оставаться пустым. |

**Смените `knock_sequence`** в `os_configure/defaults/main.yml`, прежде чем
включать port knocking: значение по умолчанию опубликовано в этом репозитории.

## Роли

| № | Роль | Что делает |
|---|---|---|
| 1 | `os_configure` | SSH-ключи root, защищённый sshd, базовые пакеты, весь набор правил iptables/ip6tables (с port knocking по желанию), тюнинг и харденинг sysctl, лимиты, SELinux enforcing (Rocky/RHEL), лимиты journald, история bash с временем, еженедельный fstrim |
| 2 | `openvpn` | Сервер OpenVPN, PKI, скрипты выдачи и отзыва клиентов, авторизация по логину и паролю по желанию |
| 3 | `openvpn_client` | Пакет клиента OpenVPN |
| 4 | `ssh_notify` | Уведомление в Telegram или Mattermost о каждом входе по SSH (или только root) |
| 5 | `docker` | Docker CE с download.docker.com; его цепочки сохраняются в правилах загрузки |
| 6 | `nginx` | nginx mainline с nginx.org с настроенным `nginx.conf` (TLS 1.2/1.3, настоящий IP за Cloudflare, gzip). По запросу: vhost, Let's Encrypt через certbot, `/opt/certs` + симлинки |
| 7 | `php` | PHP 8.4 (ondrej PPA / модуль Remi), `php.ini`, FPM-пул с `disable_functions` только для веб-запросов |
| 8 | `mysql` | MySQL 8.4, слушает только `127.0.0.1` (3306 и X Protocol 33060) |
| 9 | `mariadb` | MariaDB на `127.0.0.1` (или только сокет), utf8mb4, slow log, неинтерактивный secure-installation |
| 10 | `postgres` | PostgreSQL, последняя мажорная версия из официального репо PGDG |
| 11 | `redis` | Redis (на EL10 из Remi: в AppStream там только Valkey), bind/порт/пароль, лимит памяти и LRU по желанию |
| 12 | `auto_updates` | unattended-upgrades / dnf-automatic, только обновления безопасности |
| 13 | `fail2ban` | Банит повторные неудачные входы по SSH через iptables |
| 14 | `k3s` | k3s (server или agent) + helm + k9s, готовый `~/.kube/config` |
| 15 | `server_scan` | Снимок состояния сервера только на чтение → HTML-отчёт на вашей машине |

`mysql` и `mariadb` взаимоисключающие: каждая откажется работать, если стоит
другая.

**Файрволом владеет `os_configure`.** Остальные роли правил iptables не пишут.
`docker` только сохраняет живые таблицы в файл загрузки, потому что dockerd при
старте добавляет свои цепочки.

## Что спрашивает `run.sh`

В каждом запуске: хост(ы), способ входа (пароль или SSH-ключ), имя пользователя
и стоит ли уже на хосте port knocking.

При входе по ключу ещё спрашивает путь к ключу и passphrase. Passphrase
разблокирует ключ во временном `ssh-agent` только на этот запуск (агент
убивается на выходе) и никогда не попадает в командную строку. Неверная
passphrase отклоняется за 15 секунд, без зависания.

По ролям:

| Роль | Вопросы |
|---|---|
| `os_configure` | Кто ходит на 80/443 (только Cloudflare / все / никто), правила OpenVPN, port knocking, последовательность и список обхода |
| `nginx` | Домен для vhost (Enter = без vhost), e-mail для Let's Encrypt (Enter = без certbot), создать `/opt/certs` + симлинки (y/N) |
| `openvpn` | Публичный адрес сервера, сеть VPN, порт, только сертификаты или сертификаты + логин/пароль |
| `ssh_notify` | Токен Telegram + chat id или webhook Mattermost; все входы или только root |

Если выбрать `openvpn`, правила файрвола для OpenVPN включаются автоматически с
той же сетью и портом, так что демон и файрвол всегда согласованы.

## Port knocking

По умолчанию выключен. При `ssh_port_knocking: true` порт 22 закрыт, пока
клиент не постучится в три порта по порядку, каждый в пределах `knock_window`
секунд (15) от предыдущего. Последний стук открывает SSH для этого адреса на
`knock_access_time` секунд (15); уже открытая сессия после этого не рвётся.

```bash
./knock.sh host.example.com root           # постучать и открыть SSH-сессию
./knock.sh --knock-only host.example.com   # только постучать, например перед ansible-playbook
KNOCK_SEQUENCE="1111 2222 3333" ./knock.sh host.example.com
```

- **Ваш IP в белый список не добавляется.** Список обхода ровно тот, что вы
  ввели (`allowed_ssh_v4` / `allowed_ssh_v6`). Прогон переживает собственную
  смену файрвола и без него: `ansible.cfg` держит одно мастер-соединение SSH на
  весь прогон. Оно открыто до смены файрвола, и правило `ESTABLISHED,RELATED`
  его не рвёт. После прогона каждый новый вход начинается со стука.
- **Закрыты и IPv4, и IPv6**: те же правила knocking пишутся в `ip6tables`.
- `run.sh` умеет постучать за вас перед подключением (ко всем хостам
  параллельно) и тогда сохраняет knocking в правилах, которые разворачивает.
- Последовательность: три разных порта, не `ssh_port` и **не по возрастанию**
  (иначе обычное сканирование портов пройдёт её случайно). Роль это проверяет.
- Нужен вход, не зависящий от последовательности? Добавьте jump-хост или
  офисную сеть в `allowed_ssh_v4` / `allowed_ssh_v6`.
- `knock_keep_current_client: true` возвращает старое поведение: адрес, с
  которого шёл прогон, навсегда добавляется в белый список.

Стуки — это обычные TCP SYN, их может повторить любой, кто видит ваш трафик.
Port knocking прячет SSH от массовых сканеров, но не заменяет вход только по
ключам.

## Файрвол

`os_configure` пишет полный набор правил: `INPUT` и `FORWARD` по умолчанию
`DROP`, разрешены loopback и установленные соединения, затем SSH, затем
80/443, затем ICMP.

| Переменная | По умолчанию | Что делает |
|---|---|---|
| `iptables_allow_cloudflare` | `true` | На 80/443 пускаются только диапазоны Cloudflare (`os_configure/vars/main.yml`) |
| `iptables_allow_http_any` | `false` | 80/443 открыты всем; перекрывает строку выше |
| `iptables_openvpn_rules` | `install_openvpn` | NAT для VPN, порт VPN, вход с `tun+`, форвардинг |
| `iptables_allow_icmp` | `true` | Отвечать на ping |

- Правила применяются через `community.general.iptables_state`, который **сам
  откатывает** изменения, если новые правила оборвали соединение Ansible.
- Каждый прогон проверяет **живую** policy iptables и ip6tables, а не только
  сохранённый файл, и перезагружает ту, где на деле не `DROP`. Оборвавшийся на
  середине прогон не может оставить одну из версий IP открытой.
- Оба набора правил включены в автозагрузку (`iptables.service` /
  `netfilter-persistent`).
- Список Cloudflare общий с `set_real_ip_from` в nginx, поэтому файрвол и
  настройка настоящего IP никогда не расходятся.

## Защита SSH

`os_configure` пишет `sshd_config` целиком и проверяет его через `sshd -t`
перед применением.

Включено всегда: вход только по публичному ключу
(`AuthenticationMethods publickey`), без паролей и keyboard-interactive, root
только по ключу, `LoginGraceTime 30`, `MaxStartups 10:30:60`, `LogLevel VERBOSE`
(в лог пишется отпечаток ключа при каждом входе), `UseDNS no`, без туннелей и
пользовательского окружения.

| Переменная | По умолчанию | Что делает |
|---|---|---|
| `ssh_port` | `22` | Порт SSH (на Rocky/RHEL метка SELinux ставится автоматически) |
| `ssh_max_auth_tries` | `4` | Неудачных попыток за одно соединение |
| `ssh_client_alive_interval` | `300` | Секунд между keepalive к неактивному клиенту |
| `ssh_client_alive_count_max` | `2` | Пропущенных keepalive до отключения |
| `ssh_allow_tcp_forwarding` | `false` | `ssh -L/-R`: включите, если ходите к базе через SSH-туннель |
| `ssh_allow_agent_forwarding` | `false` | `ssh -A` |
| `ssh_x11_forwarding` | `false` | Форвардинг X11 |

Ещё харденинг в `os_configure` (`sysctl_hardening: true`): без ICMP redirects и
source routing (IPv4 и IPv6), `kptr_restrict=2`, `dmesg_restrict=1`,
`suid_dumpable=0`. На Rocky/RHEL SELinux переводится в enforcing. Если с
момента загрузки в логе были AVC-denials, он остаётся permissive с
предупреждением (`selinux_enforce: false` отключает это).

## Безопасность на работающих серверах

| Поведение | По умолчанию | Как изменить |
|---|---|---|
| Полное обновление ОС (`dnf '*' latest` / `apt dist-upgrade`) | выключено: оно перезапускает сервисы и тянет новые major-версии | `os_upgrade: true` |
| Major-версия PostgreSQL (обе семьи) | если уже стоит, остаётся; на новом сервере — последняя из PGDG. Закреплённая версия, отличная от установленной, останавливает прогон | `postgres_major_pin: "18"`, `postgres_allow_major_change: true` |
| Пароль Redis | только устанавливается, никогда не снимается; `redis_bind` не на localhost без пароля останавливает прогон | `redis_requirepass` |
| Версии пакетов | ставятся один раз, повторный прогон их не обновляет (`state: present`) | `os_upgrade` / `auto_updates` |
| kubeconfig администратора k3s | `0600`, только root | `k3s_kubeconfig_mode` |
| Ключи хостов SSH | запоминаются при первом подключении, при подмене прогон падает (`StrictHostKeyChecking=accept-new` в `ansible.cfg`) | – |
| Пакеты-репозитории (Remi, PGDG) | GPG-ключ сверяется с зашитым отпечатком и импортируется; подпись пакетов проверяется | – |

## Постоянные настройки

Ответы `run.sh` действуют на один запуск. Для настроек, которые хост должен
сохранять, используйте group vars или host vars:

```yaml
# group_vars/web.yml
ssh_port_knocking: true
knock_sequence: [41027, 18355, 52990]   # своя, не из значений по умолчанию
allowed_ssh_v4:
  - 203.0.113.7/32
domain: example.org
certbot_email: admin@example.org
redis_maxmemory: 1gb
```

## Секреты

Токен или webhook для `ssh_notify` `run.sh` пишет во временный файл с правами
`0600` и передаёт как `-e @file` (файл удаляется на выходе), а не как
`-e key=value`: `run.sh` печатает команду перед запуском. Если запускаете
`ssh_notify.yml` напрямую, делайте так же или храните их в зашифрованном
`ansible-vault` файле `group_vars`. Никогда не кладите настоящие пароли в
`defaults/`.

## Особенности дистрибутивов

У каждой роли блок для `RedHat` и блок для `Debian`. Версии и кодовые имена
нигде не захардкожены: адреса репо RedHat строятся из
`ansible_distribution_major_version`, репо apt — из
`ansible_distribution_release`.

| | Ubuntu / Debian | Rocky / RHEL 9–10 |
|---|---|---|
| Доп. репозитории | ondrej PPA, nginx.org, download.docker.com (`ubuntu` или `debian`), PGDG | EPEL + CRB, Remi, nginx.org, download.docker.com, PGDG |
| Пакеты файрвола | `iptables`, `iptables-persistent` | `iptables-nft`, `iptables-nft-services` |
| Файлы правил | `/etc/iptables/rules.v4`, `rules.v6` | `/etc/sysconfig/iptables`, `ip6tables` |
| Отключаемый файрвол | `ufw` | `firewalld` (остановлен, выключен, замаскирован) |
| PHP 8.4 | `php8.4-*`, служба `php8.4-fpm` | модуль Remi `php:remi-8.4`, `php-*`, служба `php-fpm` |
| MySQL 8.4 | `mysql-server`, служба `mysql` | EL9: модуль `mysql:8.4`; EL10: `mysql8.4-server`. Служба `mysqld` |
| Redis | `redis-server` | EL9: `redis` из AppStream; EL10: модуль Remi `redis:remi-8.12` |

Что роли дополнительно делают на Rocky/RHEL: метки SELinux для нестандартного
порта SSH или VPN, для pid-, log- и cache-файлов nginx и для каталогов
сертификатов (`cert_t` для `/opt/certs` и `/etc/letsencrypt`),
`httpd_can_network_connect` для proxy-vhost nginx.

## Заметки по ролям

- **nginx**: всегда ставится только сам nginx. Vhost (`conf.d/<домен>.conf`,
  проксирует на `localhost:8000`), certbot и `/opt/certs` создаются только по
  запросу (`domain`, `certbot_email`, `nginx_certs_dir`).
- **php**: `exec`, `shell_exec`, `system`, `passthru`, `popen`, `pcntl_exec`
  отключены для веб-запросов в FPM-пуле; в CLI (WP-CLI, artisan, cron) они
  работают. Меняется через `php_fpm_disable_functions` (`""` = ничего не
  отключать).
- **mariadb**: `mariadb_skip_networking: true` — только сокет (тогда
  Docker-контейнеры до базы не достучатся). Root остаётся с unix-socket
  авторизацией, пароль хранить не нужно.
- **redis**: пустой `redis_requirepass` не трогает текущий пароль. Без
  `redis_maxmemory` у Redis нет лимита памяти. Для кеша задайте,
  например, `1gb` (с `allkeys-lru`); если в том же экземпляре сессии или
  очереди, используйте отдельный.
- **fail2ban**: перезагрузка файрвола из `os_configure` стирает цепочку
  fail2ban до его рестарта. Если этот промежуток важен, после изменений в
  `os_configure` выполните `systemctl restart fail2ban`.
- **k3s**: в файрволе ничего не открывает. Ходите к API (6443) через туннель
  OpenVPN: `os_configure` пропускает его целиком, когда включён
  `iptables_openvpn_rules`. `~/.kube/config` — симлинк на
  `/etc/rancher/k3s/k3s.yaml` для пользователей из `k3s_kubeconfig_users`
  (по умолчанию `root`). У kubeconfig права `0600` (в нём права администратора
  кластера); другим пользователям выдавайте свой kubeconfig с ограничениями RBAC.
- **server_scan**: быстрый снимок «что стоит на сервере» (ОС, ресурсы, сеть,
  пользователи, sudoers, службы, Docker, cron, ожидающие обновления), а не
  криминалистический аудит. Отчёт ложится в `reports/` на вашей машине; на
  сканируемый сервер ничего не пишется.

## Где проверено

| Система | Статус |
|---|---|
| Rocky Linux 10 | Запускалось на живом сервере: `os_configure`, `nginx`, `mysql`, `postgres`, `redis`, `k3s`, `server_scan` |
| Ubuntu 24.04 | `server_scan` запускался на живом сервере (найденный там баг с `pipefail` в dash исправлен) |
| Каждый push (GitHub Actions) | `yamllint --strict`, ShellCheck, `ansible-playbook --syntax-check`, `ansible-lint` (профиль production) |
| Всё остальное | Только проверка синтаксиса и рендер шаблонов |

На выпуске дистрибутива, где роли ещё не запускались, возможно, придётся
поправить имя пакета, скорее всего расширения PHP или поток модуля.

## Структура

```
.
├── ansible.cfg          # inventory = ./hosts, SSH ControlPersist, ключи хостов accept-new
├── hosts                # статический inventory (пустой)
├── run.sh               # интерактивный запускатор
├── knock.sh             # клиент port knocking, только bash
├── site.yml             # несколько ролей за один прогон, каждая включается install_<роль>
├── requirements.yml     # коллекции Ansible
├── .ansible-lint .yamllint .github/workflows/lint.yml   # CI
├── <роль>.yml           # по одному плейбуку на роль
└── <роль>/              # defaults handlers meta tasks templates tests vars
```
