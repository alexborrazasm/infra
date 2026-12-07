# infra

An extendable base to set up AlmaLinux servers: a VPS today, the Proxmox VMs
later. **Ansible** configures the host (users, SSH, tools, Docker, Tailscale).
The **services** are plain `docker compose` stacks, deployed by hand.

## Layout

```
ansible/
  inventories/          one folder per environment (home, brico): hosts.yml, group_vars/, host_vars/<host>.yml
  playbooks/            site.yml runs everything; each piece also runs alone
  roles/                user, ssh, swap, common_tools, auto_updates, docker, tailscale, telegram, backup
  .env.example          secrets and site values read by Ansible (copy to .env, not committed)
  .env.brico.example    the same for the brico inventory (copy to .env.brico)
docker/                 compose stacks: caddy, headscale, mqtt, vaultwarden, adguard
scripts/                ca/ (a private CA for TLS) and backup/ (pull the backups to this machine)
```

## Inventories

Roles and playbooks are shared; each environment has its own inventory, admins and
secrets, so people and credentials of one never reach the other.

| inventory | hosts | run with |
|---|---|---|
| `inventories/home` | `cloud` | `./run.sh playbooks/site.yml` |
| `inventories/brico` | `bricocloud` (Brico Labs VPS, migrated from NixOS) | `./run.sh brico playbooks/site.yml` |

`ansible/run.sh [env]` picks the inventory (`home` if you leave it out), loads that environment's `.env` and runs
Ansible from the `ansible/` folder; `home` reads `.env`, any other reads `.env.<env>`.
Tools: `playbook` (default), `galaxy`, `inventory`, `adhoc`; `playbooks/` can be left out
(`./run.sh brico site.yml`).

## Extending it

- **A new host:** add it under a group in `ansible/inventories/<env>/hosts.yml` and give
  it `ansible/inventories/<env>/host_vars/<name>.yml` (at least `ansible_host`).
  Per-host switches live there too, e.g. `tailscale_exit_node: true`.
- **A new piece of setup:** a role in `ansible/roles/`, a playbook in
  `ansible/playbooks/`, and one line importing it from `site.yml`.
- **A new service:** a folder in `docker/` with its `compose.yaml`, deployed by
  hand (see below). Ansible stops at "Docker is ready".

## IPs, Tailscale and the first run

The inventory addresses hosts by their **Tailscale name** (`ansible_host: cloud`,
resolved by MagicDNS to a `100.64.x.x` address). That only works **after** the
host has joined the tailnet, and public SSH (22) is closed in the provider
firewall once it has.

So on a fresh server there is no Tailscale yet, and the first runs go to the
**public IP** instead, with port 22 open in the provider firewall for a while:

```bash
sudo dnf install ansible-core    # once; the wrapper below needs it on the PATH
cd ansible
./run.sh home galaxy collection install ansible.posix
cp .env.example .env            # set TS_LOGIN_SERVER

# 1. once, as the image's user (root with password, or e.g. almalinux with your key).
#    Creates your admin users, the hostname and swap. --update also upgrades every
#    package, reboots if needed and removes the old kernels: fresh images ship an
#    older kernel series whose kernel-modules-extra is gone from the repos, which
#    makes `kernel-modules-extra-matched` (role auto_updates) fail to resolve.
./run.sh playbooks/bootstrap.yml --update -u root -k -e ansible_host=<public-ip>
ssh alex@<public-ip>            # check that key login and sudo work

# Ansible connects as your local user, which is one of the admins (alex). If
#    yours has another name, add -u <admin-name>.
# 2. everything else: SSH hardening (closes root and passwords), tools,
#    updates, Docker, Tailscale (installed, not joined yet).
./run.sh home playbooks/site.yml --check --diff -e ansible_host=<public-ip>
./run.sh home playbooks/site.yml -e ansible_host=<public-ip>
```

Joining the tailnet needs Headscale running, and Headscale is one of the
services on this very server, so it comes after step 2:

```bash
# 3. deploy Headscale by hand (see "Services"), set TS_AUTHKEY in ansible/.env, then:
./run.sh home playbooks/tailscale.yml -e ansible_host=<public-ip>
```

Once the node is on the tailnet, close port 22 in the provider firewall. From
then on drop the `-e ansible_host=...`: the inventory name works, as long as
Tailscale is running on **your** machine.

```bash
./run.sh home playbooks/site.yml --check --diff
./run.sh home playbooks/site.yml
```

If the tailnet is down you can't reach the server: keep the provider's web
console at hand, or open 22 again for a moment.

## Users

Admins are people with an account, sudo and an `AllowUsers` entry in sshd; nobody
else can SSH in. Two things in `ansible/inventories/<env>/group_vars/all.yml` describe them:

```yaml
# Everyone who is an admin anywhere. Keys live here once.
admins:
  alex:
    ssh_keys: ["ssh-ed25519 AAAA... alex@laptop"]
  maria:
    ssh_keys: ["ssh-ed25519 AAAA... maria@laptop"]

# Who can enter which machines: inventory group -> names. `all` is every host.
admin_access:
  all: [alex]
  vps: []                # the group that exists today; nobody extra for now
  # prod: [maria]        # the usual ones, once they exist in hosts.yml
  # test: [maria, pedro]
```

`admin_access` is for the typical split of machines into groups and who can enter each
(prod, test, internal tools...): a person who works on production is named under
`prod`, one who only touches test under `test`, and nobody gets accounts on machines
they have no business on.

A host gets the names of `all` plus those of every group it belongs to in
`hosts.yml` (`vps` today; `prod`, `test`... as you add them). To give someone access to a group of
machines, name them under that group; to take it away, remove the name.

| for a host, an admin is... | when | what happens |
|---|---|---|
| **present** | named for it (`all` or one of its groups) | account, SSH keys, sudo, allowed in sshd |
| **locked** | in `admins` but not named for it | an existing account is kept but made unusable: sessions killed, password locked, account expired, keys and sudo removed, out of `AllowUsers`. If it never existed, nothing happens |
| **locked** (suspended) | `state: locked` in `admins` | same as above, but even where `admin_access` still names them: a quick way to suspend someone everywhere without touching the lists |
| **absent** | `state: absent` in `admins` | on every host: sessions killed, account deleted. The home folder stays unless `remove_home: true` (irreversible) |

So revoking access is editing one list, and it only locks: setting the name back
restores it from the keys in `admins`. Deleting a person for good is a second,
explicit step, and the entry stays in `admins` as the record:

```yaml
admins:
  pedro:
    state: absent
    remove_home: true
```

Day to day:

```bash
cd ansible
./run.sh home playbooks/admins.yml                  # who can enter which host (no SSH)
./run.sh home playbooks/users.yml --limit vps --check --diff
./run.sh home playbooks/users.yml --limit vps
```

`users.yml` applies only users and sshd, to the hosts you `--limit`; `site.yml` does
it too, with everything else. The run stops, changing nothing, if `admin_access`
names someone who is not in `admins`, if a host would have no admin at all, or if it
would lock or remove the user Ansible is connected as (connect as another admin
first). When someone knew a shared secret (a Headscale API key, a host's restic
password), rotate it too.

## Secrets for Ansible

`ansible/.env` is not committed; `./run.sh` loads it (`.env.<env>` for any inventory but `home`), so there is
nothing to `source`. Copy `ansible/.env.example` and fill in:

- `TS_LOGIN_SERVER`: public URL of Headscale.
- `TS_AUTHKEY`: pre-auth key, only to join a new node.
- `RESTIC_PASSWORD_CLOUD`, etc.: restic repository password of each host. Which
  variable a host uses is set in its `host_vars` (`backup_password_env`); there is
  no shared default. Keep a copy elsewhere.
- `REST_PASSWORD_<REMOTE>_<HOST>` (e.g. `REST_PASSWORD_NAS_CLOUD`): password of
  each host on each rest-server it copies backups to (letters, digits and
  `. _ ~ -` only: it goes inside a URL).
- `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`: bot for notifications (optional).

## Backups

Every night (05:00, set per host with `backup_time` in `host_vars/<host>.yml`) a
systemd timer runs `docker-backup`: it stops every stack under `/srv/docker`,
copies the data to a local restic repository (`/srv/backup/restic`), starts the
stacks again and prunes old snapshots. Stopping the containers keeps databases
consistent without per-service dumps, so a new service needs nothing extra.

```bash
sudo systemctl start docker-backup.service   # backup now (stops the stacks, like the nightly one)
sudo docker-restore snapshots
sudo docker-restore restore latest /srv/docker/vaultwarden   # into /srv/backup/restore/<date>
```

Notifications go through a Telegram bot (`TELEGRAM_BOT_TOKEN` and
`TELEGRAM_CHAT_ID` in `ansible/.env`). A failed backup always notifies, quoting
the last error line, and so does a disk over `backup_disk_warn_percent` (80).
Verbose mode, enabled per host with `backup_notify_verbose: true` in
`host_vars/<host>.yml`, sends "Backup Started" and edits that same message into
the result. Without the credentials nothing is sent.

Restores never overwrite live data: copy back what you need. The repository
password is the `.env` variable named by `backup_password_env` in the host's
`host_vars`: keep a copy in your password manager. Without it nothing can be
restored.

### Copies to a rest-server

The local repository is on the same disk, so it covers mistakes and bad updates,
not losing the server. For that, after the local backup each snapshot is copied
(`restic copy`) to every restic [rest-server](https://github.com/restic/rest-server)
listed in `backup_remotes` (in `group_vars/all.yml` for all hosts or in a host's
`host_vars`):

```yaml
backup_remotes:
  - name: nas                        # lowercase letters, digits, -
    server: http://nas:8000          # no path; with accept_dns off, name it in tailscale_hosts
```

The rest-server should run with `--append-only --private-repos`: a compromised
host can add backups but not delete them, and each host only sees `/<its name>/`.
On the rest-server create the user (`htpasswd`, the inventory name unless the
remote sets `user:`) with the password from `REST_PASSWORD_<REMOTE>_<HOST>`.
Old snapshots there are pruned on the server side; the local repository is the
one that applies the retention. The repository on the remote is created by
Ansible on the first run, with the same chunking as the local one.

#### Adding another backup user

Each host that copies to the rest-server has its own user and its own repository
(`--private-repos`: it only reaches `/<user>/`). The user is the inventory name
unless the remote sets `user:`. In the rest-server container's shell (the TrueNAS
console), the image ships two helpers:

```sh
create_user <host>        # asks for the password twice
kill -HUP 1               # reload .htpasswd, no restart
```

The container runs as the uid in its `user:` (it must be the one that owns the
repositories, e.g. `3000:3000` on the NAS). It cannot create `/data/<host>/` if the data
folder belongs to root (which an SFTP jail needs: do not `chown` it), and the first copy
fails with `mkdir /data/<host>: permission denied` (HTTP 500). So create the host's
folder once, in the NAS shell, owned by that uid:

```bash
mkdir /mnt/ssd/restic/<host> && chown <uid>:<uid> /mnt/ssd/restic/<host> && chmod 770 /mnt/ssd/restic/<host>
```

Make the password with `openssl rand -hex 24` on your machine (letters and digits
only: it goes inside a URL) and note it as `REST_PASSWORD_<REMOTE>_<HOST>` in the
client's `ansible/.env`. Then add `backup_remotes` to the host's `host_vars` and run
`./run.sh <env> backup.yml --limit <host>`: Ansible creates the repository.

To remove a user: `delete_user <host>` and `kill -HUP 1`; its backups stay on disk
(`/data/<host>/`). The list is `/data/.htpasswd`. If the `HUP` does nothing, restart
the app.

The remotes share the repository password, and each copy that works sends its
own Telegram message in verbose mode. A remote that fails does not stop the
others, and it is retried (`backup_copy_attempts`); the run ends in an error and
a failure message that names it. `docker-restore remote snapshots` and
`docker-restore remote nas restore latest` read from a remote when this disk is
gone. The URL (with the password) is in `/etc/restic/remote-<name>.env`, root only.

### Pulling the copies to your PC

`scripts/backup/pull.sh` keeps a copy of the backups on this machine: for each host it
copies the new snapshots from the backup server (`restic copy` over SFTP, with the account
that is jailed to the backups) into `scripts/backup/repos/<host>` (git-ignored) and checks
it. Nothing is deleted unless you ask. The rest-server is append-only, so pruning it goes
through this script too: it is the only place the repository password is typed.

```bash
scripts/backup/pull.sh                    # every host with backup_password_env in its host_vars
scripts/backup/pull.sh cloud other-host   # or only the ones you name
scripts/backup/pull.sh --prune-dry-run    # also show what the retention would remove
scripts/backup/pull.sh --prune            # also apply it, on the server and here
```

The server, the key and the destination are set in the environment (`SERVER`, `SSH_KEY`,
`DEST`; see `--help`). The password of each host is the variable its `host_vars` names in
`backup_password_env`: the script takes it from the environment, else from `ansible/.env`
(only that line, nothing is run or printed), else it asks.
Do not prune around the nightly backup (05:00): pruning locks the repository.

### Updates

`dnf-automatic` installs security updates but never reboots. Every night (22:00,
`auto_updates_reboot_notice_time`) the host asks `dnf needs-restarting -r` and, if a
reboot is pending (a new kernel, glibc, systemd...), says so on Telegram, so you reboot
when it suits you. The role also installs `kernel-modules-extra-matched`: Docker needs a
module from it, and without it an unattended kernel update could leave Docker unable to
start after the next reboot.

## Services (`docker/`)

Each stack is deployed by hand on the server, under `/srv/docker/<service>/`,
as the `docker` user (`sd` is the alias for `sudo su - docker`):

```bash
docker compose up -d
```

- **The configs in the repo are examples**, with placeholder domains and IPs
  (`example.com`, `203.0.113.10`). Copy each one, drop `.example` from the name
  and put your real values in. The real files are not committed:
  - `caddy/caddyfile/Caddyfile`: example sites, committed as is. Your real one
    (with your domains) lives only on the server.
  - `caddy/.caddy.env.example` and `vaultwarden/.vaultwarden.env.example`.
  - `headscale/back/config/config.example.yaml` (Headscale) and
    `headscale/front/config/config.example.yaml` (Headplane).
- Real config and secrets (`.env` files, data, certificates) are not committed.
  The folders are kept with `.gitkeep`.
- Update with `docker compose pull && docker compose up -d`. Avoid `down` on
  Headscale: it briefly cuts the tailnet.
- `rest-server/` receives the backup copies of the other hosts (see Backups).
- Helper scripts live next to each compose (`caddy-reload.sh`, `mqtt-passwd.sh`,
  `gen-admin-token.sh`, `headscale-apikey.sh`).
