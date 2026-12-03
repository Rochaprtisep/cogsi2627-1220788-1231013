# CA3 - Configuration Management

## Part 1 - Provisionamento com Ansible (db, app e proxy)

Este relatório técnico descreve a análise, o desenho e a implementação dos requisitos da Parte 1 do CA3. O objetivo foi evoluir a Parte 2 do CA2, que provisionava três VMs (`db`, `app` e `proxy`) com scripts *shell*, e substituir esse provisionamento por **Ansible**. A arquitetura multi-VM do CA2 mantém-se: o H2 em modo servidor na `db`, a Bookstore em Spring Boot na `app` e o Nginx como *reverse proxy* na `proxy`, ligadas pela rede privada do VirtualBox. Para além do *deploy* dos três serviços, o Ansible passa também a configurar um grupo `developers` com o utilizador `devuser`, uma política de passwords com PAM, permissões restritas aos `developers` e *health checks* ao nível da aplicação.

Em conformidade com o formato de tutorial exigido, documentam-se abaixo os passos, comandos e opções adotadas, bem como os problemas encontrados e a forma como foram resolvidos. Todos os comandos do host foram executados em PowerShell, no Windows, a partir da pasta `CA3/part1`, exceto quando indicado.

### 1. Ambiente e Ferramentas

| Ferramenta | Versão | Papel |
|---|---|---|
| Windows (host) | Windows 11 26H2 | Sistema operativo da máquina física |
| Oracle VirtualBox | 7.2.18r175117 | Hipervisor (*provider*) que executa as VMs |
| Vagrant | 2.4.9 | Criação das VMs e arranque do Ansible na VM `ctrl` |
| bento/ubuntu-24.04 | 202510.26.0 | Imagem base (*box*) das quatro VMs, a mesma do CA2 |
| Ansible | pacote `ansible` do Ubuntu 24.04 (ansible-core 2.16) | Gestão de configuração, executado na VM `ctrl` |
| Coleções Ansible | `community.general`, `ansible.posix` | Módulos `ufw` e `acl` (incluídas no pacote `ansible`) |
| H2 Database | 2.3.232 | Motor de base de dados, em modo servidor na VM `db` |
| Nginx | versão do Ubuntu 24.04 | *Reverse proxy* na VM `proxy` |

Foi instalado o pacote `ansible` e não apenas o `ansible-core`, porque os módulos `community.general.ufw` e `ansible.posix.acl` vêm nas coleções que só o primeiro inclui. Instalá-los a partir dos repositórios do Ubuntu evita depender do `pip` e do acesso ao Ansible Galaxy durante o provisionamento.

### 2. Arquitetura

As três VMs do CA2 mantêm os mesmos nomes, IPs, recursos e regras de firewall. Foi acrescentada uma quarta VM, `ctrl`, que é o **nó de controlo** do Ansible.

| VM | Hostname / IP | Recursos | O que executa | Quem pode entrar |
|---|---|---|---|---|
| `db` | `db` / `192.168.56.11` | 1 CPU, 1 GB | H2 em modo servidor (TCP `9092`), conta de serviço `h2` | porta `9092` **só** a partir da `app`; SSH |
| `app` | `app` / `192.168.56.12` | 2 CPU, 2 GB | Bookstore (`8080`), conta de serviço `bookstore` | porta `8080` **só** a partir da `proxy`; SSH |
| `proxy` | `proxy` / `192.168.56.13` | 1 CPU, 512 MB | Nginx (`80`) | qualquer origem; o host entra por `localhost:8080` |
| `ctrl` | `ctrl` / `192.168.56.14` | 1 CPU, 1 GB | Ansible (nó de controlo) | SSH |

```mermaid
flowchart LR
  host["Host Windows<br/>browser"] -- "127.0.0.1:8080 -> :80" --> proxy["proxy<br/>192.168.56.13<br/>Nginx :80"]
  proxy -- "HTTP :8080" --> app["app<br/>192.168.56.12<br/>Bookstore :8080"]
  app -- "JDBC tcp :9092" --> db["db<br/>192.168.56.11<br/>H2 server :9092"]
  ctrl["ctrl<br/>192.168.56.14<br/>Ansible"] -. "SSH :22 (chave ansible)" .-> db
  ctrl -. "SSH :22" .-> app
  ctrl -. "SSH :22" .-> proxy
```

**Porquê uma VM `ctrl` e não o provisionador `ansible` do Vagrant a partir do host?** O host é Windows, e o Windows não é suportado como nó de controlo do Ansible. Havia duas opções: instalar o Ansible no WSL, o que obrigaria cada membro do grupo a configurar o WSL e a partilhar com ele as chaves e a pasta do projeto, ou correr o Ansible numa VM Linux criada pelo próprio Vagrant. Foi escolhida a segunda: o provisionador `ansible_local` corre o `ansible-playbook` **dentro** da `ctrl`, e esta liga-se às outras VMs por SSH pela rede privada. Assim, o único requisito no host continua a ser o VirtualBox e o Vagrant, como no CA2.

**Da *shell* para o Ansible.** Cada script do CA2 deu origem a um *role*:

| CA2 Part 2 (*shell*) | CA3 Part 1 (Ansible) |
|---|---|
| firewall no `db.sh` e no `app-setup.sh` | *role* `common` (pacotes base e `ufw` por grupo) |
| (não existia) | *role* `hardening` (`developers`, `devuser`, PAM) |
| `db.sh` | *role* `h2` |
| `app-setup.sh`, `app-build.sh`, `app-deploy.sh`, `wait-for-h2.sh` | *role* `bookstore` |
| `proxy.sh` | *role* `nginx` |
| ordem `db` → `app` → `proxy` dada pelo Vagrantfile | ordem das *plays* no `site.yml` |

Foram versionados apenas os ficheiros necessários para reproduzir o trabalho:

    CA3/
    ├── README.md                         # Este relatório
    └── part1/
        ├── .gitattributes                # Força LF nos .sh, .yml, .j2, .ini, .cfg e Vagrantfile
        ├── .gitignore                    # Exclui .vagrant/, keys/, secrets/, *.log e *.retry
        ├── Vagrantfile                   # Quatro VMs, chaves SSH e arranque do Ansible na ctrl
        ├── provision/
        │   └── ctrl.sh                   # Único script shell: instala o Ansible na ctrl
        └── ansible/
            ├── ansible.cfg               # Utilizador, chave, pipelining
            ├── hosts.ini                 # Inventário estático
            ├── site.yml                  # Playbook principal (5 plays)
            ├── group_vars/
            │   ├── all.yml               # IPs, versões, credenciais e interruptores
            │   ├── db_servers.yml        # Regra ufw da db
            │   ├── app_servers.yml       # Regra ufw da app
            │   └── proxy_servers.yml     # Regra ufw da proxy
            └── roles/
                ├── common/               # Pacotes base e ufw
                ├── hardening/            # developers, devuser, pwquality, pwhistory, faillock
                ├── h2/                   # H2 em modo servidor
                ├── bookstore/            # Clone, build, deploy e health checks da Bookstore
                └── nginx/                # Reverse proxy e health checks

As pastas `keys/` (chaves SSH privadas) e `secrets/` (passwords da base de dados e do `devuser`) são geradas no PC de cada membro na primeira execução e **nunca** são enviadas para o Git.

### 3. Vagrantfile: Quatro VMs e Chaves SSH

Excerto de `part1/Vagrantfile` (chaves e arranque do Ansible na `ctrl`):

```ruby
# authorized_keys of each managed VM = its own key + the Ansible key (binwrite: LF, not CRLF)
ANSIBLE_PUB = File.read(File.join(KEYS_DIR, "ansible_ed25519.pub")).strip
NODES.each_key do |name|
  own = File.read(File.join(KEYS_DIR, "#{name}_ed25519.pub")).strip
  File.binwrite(File.join(KEYS_DIR, "#{name}_authorized_keys"), "#{own}\n#{ANSIBLE_PUB}\n")
end
...
    # No project files on the managed VMs: Ansible pushes everything from ctrl
    node.vm.synced_folder ".", "/vagrant", disabled: true
...
  config.vm.define "ctrl" do |ctrl|
    # Not world-writable: otherwise Ansible ignores ansible.cfg in this folder
    ctrl.vm.synced_folder ".", "/vagrant", mount_options: ["dmode=755", "fmode=644"]
    ctrl.vm.provision "bootstrap", type: "shell", path: "provision/ctrl.sh"
    ctrl.vm.provision "ansible", type: "ansible_local" do |ansible|
      ansible.install            = false            # installed by provision/ctrl.sh
      ansible.provisioning_path  = "/vagrant/ansible"
      ansible.inventory_path     = "/vagrant/ansible/hosts.ini"
      ansible.playbook           = "site.yml"
      ansible.limit              = "all"            # ctrl manages the other VMs, not itself
      ansible.extra_vars = {
        clone_repo:  flag("CLONE_REPO"),
        build_apps:  flag("BUILD_APPS"),
        force_build: flag("FORCE_BUILD", "false"),
        start_apps:  flag("START_APPS"),
        ...
      }
    end
  end
```


**Opções adotadas:**

* **Ordem de definição = ordem de arranque.** As VMs `db`, `app` e `proxy` são criadas primeiro e só recebem a chave SSH. A `ctrl` é a última; quando arranca, as outras três já existem e o Ansible pode configurá-las todas de uma vez. A ordem entre serviços (`db` → `app` → `proxy`) deixou de depender do Vagrantfile e passou para o `site.yml` (secção 5).
* **Cinco pares de chaves Ed25519.** Tal como no CA2, cada VM tem a sua chave para o `vagrant ssh` (`keys/<vm>_ed25519`) e a chave insegura do Vagrant deixa de funcionar depois do primeiro arranque. Foi acrescentada uma sexta chave, `keys/ansible_ed25519`, usada **apenas** pelo Ansible na ligação `ctrl` → VMs. As chaves de acesso humano e de automação ficam separadas: revogar uma não afeta a outra.
* **`authorized_keys` com duas chaves.** O ficheiro de cada VM gerida tem a chave própria da VM e a chave do Ansible. É escrito com `File.binwrite`, para ficar com finais de linha LF mesmo quando o Vagrantfile corre no Windows.
* **Sem pasta sincronizada nas VMs geridas.** As VMs `db`, `app` e `proxy` têm o `/vagrant` desativado. Tudo o que lá chega (unit files, configurações, credenciais) é enviado pelo Ansible a partir da `ctrl`, como aconteceria em servidores reais. Na `ctrl`, a pasta é montada com `dmode=755,fmode=644`: por omissão o `vboxsf` monta tudo com permissões `777`, e o Ansible **ignora** um `ansible.cfg` que esteja numa pasta com escrita para todos (por segurança).
* **Variáveis de ambiente do host passadas como `extra_vars`.** Mantêm-se os interruptores do CA2 (`CLONE_REPO`, `BUILD_APPS`, `START_APPS`, `REPO_URL`, `REPO_BRANCH`) e foi acrescentado `FORCE_BUILD` (secção 9.2).

O único script *shell* que sobra é o `provision/ctrl.sh`, que instala o Ansible e o `python3-passlib` a partir dos pacotes do Ubuntu (só se ainda não estiverem instalados) e copia a chave do Ansible para `~/.ssh`. O `python3-passlib` é usado pelo filtro `password_hash` (criação do `devuser`, secção 6.1), para não depender do módulo `crypt` do Python, obsoleto a partir do Python 3.12. A chave do Ansible é copiada para `~/.ssh` com modo `0600` porque, na pasta sincronizada, tem `0644`, e o `ssh` recusa usar uma chave privada legível por outros utilizadores.

### 4. Inventário e Configuração do Ansible

#### 4.1 `hosts.ini` (inventário estático)

```ini
# Static inventory: the three CA2 VMs on the VirtualBox private network.
# Group names end in _servers so they never clash with the host names (db, app, proxy).
[db_servers]
db    ansible_host=192.168.56.11

[app_servers]
app   ansible_host=192.168.56.12

[proxy_servers]
proxy ansible_host=192.168.56.13

# VMs that get the developers group, devuser and the PAM password policy
[hardened:children]
db_servers
app_servers
```

**Porquê um inventário estático e não o inventário automático do Vagrant?** O Vagrant gera um inventário em `.vagrant/provisioners/ansible/inventory/`, mas com os IPs e as portas do *port forwarding* de SSH no host (`127.0.0.1:2222`, `2200`, ...), que mudam quando há colisões e que a `ctrl` não consegue usar. Como os IPs da rede privada são fixos, um inventário estático é mais simples, legível e igual em todos os PCs do grupo.

* **Grupos com sufixo `_servers`.** O Ansible avisa quando um grupo e um host têm o mesmo nome (`db` e `[db]`), porque as `group_vars/db.yml` e as `host_vars/db.yml` ficariam ambíguas. O sufixo elimina o problema.
* **Grupo `hardened`.** Agrupa a `app` e a `db`, as duas VMs que, segundo o enunciado, recebem o grupo `developers`, o `devuser` e a política PAM. A `proxy` fica de fora.
* **Fonte única dos IPs.** Os IPs só estão escritos no `hosts.ini`. O `group_vars/all.yml` lê-os com `hostvars`, por isso as regras do `ufw`, o URL JDBC e o *upstream* do Nginx são calculados a partir do inventário:

```yaml
db_ip:    "{{ hostvars['db'].ansible_host }}"
app_ip:   "{{ hostvars['app'].ansible_host }}"
proxy_ip: "{{ hostvars['proxy'].ansible_host }}"
```

#### 4.2 Verificação do inventário (`ansible-inventory`)

Antes de correr o *playbook*, foi confirmado que o inventário corresponde às VMs criadas pelo Vagrant:

```powershell
vagrant ssh ctrl -c "cd /vagrant/ansible && ansible-inventory --graph && ansible-inventory --list"
```

```text
@all:
  |--@ungrouped:
  |--@proxy_servers:
  |  |--proxy
  |--@hardened:
  |  |--@db_servers:
  |  |  |--db
  |  |--@app_servers:
  |  |  |--app
```

Excerto do `ansible-inventory --list` (as variáveis de `group_vars/all.yml` repetem-se em cada host e foram omitidas a partir da `db` e da `proxy`):

```json
{
    "_meta": {
        "hostvars": {
            "app": {
                "ansible_host": "192.168.56.12",
                "app_ip": "{{ hostvars['app'].ansible_host }}",
                "app_port": 8080,
                "build_apps": true,
                "clone_repo": true,
                "db_ip": "{{ hostvars['db'].ansible_host }}",
                "db_name": "bookstore",
                "db_password": "{{ lookup('ansible.builtin.password', playbook_dir + '/../secrets/db_password length=24 chars=ascii_letters,digits') }}",
                "db_user": "bookstore",
                "developers_group": "developers",
                "firewall_rules": [
                    {
                        "comment": "Bookstore from proxy VM",
                        "from": "{{ proxy_ip }}",
                        "port": "{{ app_port }}"
                    }
                ],
                "force_build": false,
                "h2_port": 9092,
                "h2_version": "2.3.232",
                "proxy_ip": "{{ hostvars['proxy'].ansible_host }}",
                "repo_branch": "main",
                "repo_url": "https://github.com/Rochaprtisep/cogsi2627-1220788-1231013.git",
                "start_apps": true
            },
            "db": {
                "ansible_host": "192.168.56.11",
                "firewall_rules": [
                    { "comment": "H2 from app VM", "from": "{{ app_ip }}", "port": "{{ h2_port }}" }
                ],
                "...": "..."
            },
            "proxy": {
                "ansible_host": "192.168.56.13",
                "firewall_rules": [
                    { "comment": "HTTP (host via port forwarding)", "from": "any", "port": "80" }
                ],
                "...": "..."
            }
        }
    },
    "all": { "children": ["ungrouped", "proxy_servers", "hardened"] },
    "app_servers":   { "hosts": ["app"] },
    "db_servers":    { "hosts": ["db"] },
    "hardened":      { "children": ["db_servers", "app_servers"] },
    "proxy_servers": { "hosts": ["proxy"] }
}
```

O output confirma o mapeamento lógico: cada host do inventário tem o `ansible_host` da VM correspondente no Vagrantfile, a `db` e a `app` estão no grupo `hardened`, e cada VM recebe apenas a sua regra de firewall. Repare-se que a `db_password` aparece como a **expressão** `lookup(...)` e não como o valor: a password só é calculada quando uma tarefa a usa, por isso nem o inventário a expõe.

A ligação SSH a partir da `ctrl` foi testada com o módulo `ping`:

```powershell
vagrant ssh ctrl -c "cd /vagrant/ansible && ansible all -m ping"
```

#### 4.3 `ansible.cfg`

```ini
[defaults]
inventory           = hosts.ini
remote_user         = vagrant
private_key_file    = ~/.ssh/ansible_ed25519
interpreter_python  = /usr/bin/python3
host_key_checking   = False
retry_files_enabled = False
forks               = 3

[ssh_connection]
pipelining = True
ssh_args   = -o ControlMaster=auto -o ControlPersist=60s -o UserKnownHostsFile=/dev/null
```

* **`private_key_file`** aponta para a chave do Ansible, e não para as chaves do `vagrant ssh`.
* **`interpreter_python`** fixo evita o aviso de *interpreter discovery* e garante o mesmo Python em todas as VMs.
* **`pipelining` e `ControlPersist`** reutilizam a mesma ligação SSH entre tarefas e evitam copiar um ficheiro temporário por cada módulo, o que torna cada execução bastante mais rápida.
* **`host_key_checking = False` e `UserKnownHostsFile=/dev/null`.** Num laboratório em que as VMs são destruídas e recriadas (`vagrant destroy`), as chaves de host mudam a cada recriação e a verificação faria falhar o Ansible. A rede é *host-only* e as VMs são conhecidas, por isso o risco é aceitável aqui. Num ambiente real, as chaves de host seriam recolhidas uma vez (`ssh-keyscan`) e verificadas.
* **`forks = 3`**: uma ligação paralela por VM gerida.

### 5. Playbook e Modularidade com Roles

`part1/ansible/site.yml`:

```yaml
# CA3: provisions the CA2 Part 2 VMs. Play order = dependency order (db -> app -> proxy).
- name: Baseline for every VM (packages and firewall)
  hosts: all
  become: true
  roles:
    - common

- name: Developers group, devuser and PAM password policy (app and db)
  hosts: hardened
  become: true
  roles:
    - hardening

- name: H2 database server
  hosts: db_servers
  become: true
  roles:
    - h2

- name: Bookstore application
  hosts: app_servers
  become: true
  roles:
    - bookstore

- name: Nginx reverse proxy
  hosts: proxy_servers
  become: true
  roles:
    - nginx
```

O enunciado exige, no mínimo, dividir as tarefas em ficheiros com `import_tasks`/`include_tasks`, e recomenda *roles*. Foram usadas as duas coisas: **cinco *roles*** e, dentro de cada um, um `tasks/main.yml` que só faz `import_tasks` de ficheiros pequenos, um por responsabilidade. Por exemplo, `roles/h2/tasks/main.yml`:

```yaml
- name: Java, service account, directories and H2 jar
  ansible.builtin.import_tasks: install.yml

- name: Database created once with the application credentials
  ansible.builtin.import_tasks: database.yml

- name: systemd service
  ansible.builtin.import_tasks: service.yml

- name: Health checks
  ansible.builtin.import_tasks: health.yml
  tags: [health]
```

| Role | Ficheiros de tarefas | Templates | Handlers |
|---|---|---|---|
| `common` | `packages.yml`, `firewall.yml` | - | - |
| `hardening` | `users.yml`, `pam_password.yml`, `pam_lockout.yml`, `verify.yml` | `pwquality.conf.j2`, `faillock.conf.j2`, 3 perfis `pam-auth-update` | `Apply PAM profiles` |
| `h2` | `install.yml`, `database.yml`, `service.yml`, `health.yml` | `h2.service.j2` | `Restart h2` |
| `bookstore` | `install.yml`, `build.yml`, `deploy.yml`, `health.yml` | `application.properties.j2`, `bookstore.env.j2`, `bookstore.service.j2`, `wait-for-h2.sh.j2` | `Restart bookstore` |
| `nginx` | `install.yml`, `config.yml`, `health.yml` | `bookstore.conf.j2` | `Check nginx configuration`, `Reload nginx` |

**Opções adotadas:**

* **`import_tasks` (estático) em vez de `include_tasks` (dinâmico).** Os ficheiros a incluir são sempre os mesmos, por isso podem ser resolvidos quando o *playbook* é lido. Com `import_tasks`, as *tags* e as condições aplicam-se a todas as tarefas importadas, e o `--list-tasks` mostra o *playbook* completo antes de executar. O `include_tasks` só seria necessário se o nome do ficheiro dependesse de uma variável calculada durante a execução.
* **Tag `health` em todos os *health checks*.** Permite voltar a verificar os três serviços sem alterar nada: `ansible-playbook site.yml --tags health` (secção 10.4).
* **Valores por omissão nos `defaults/` de cada *role*, valores partilhados em `group_vars/`.** Os caminhos, utilizadores e limites de cada serviço ficam no próprio *role* e podem ser alterados sem mexer nas tarefas. O que é partilhado entre VMs (IPs, porta do H2, nome da base de dados, credenciais) está em `group_vars/all.yml`.
* **Regras de firewall como dados.** O *role* `common` é igual nas três VMs; o que muda é a lista `firewall_rules` em `group_vars/<grupo>.yml`.

**Role `common`.** Instala os pacotes base (`curl`, `ufw`, `acl`) e configura o `ufw` com o módulo `community.general.ufw`. A política é a do CA2: tudo o que entra é recusado, exceto o SSH (de que o Vagrant **e agora o Ansible** dependem) e a porta de cada serviço, aberta apenas para a VM que a usa. Tal como no CA2, a regra do SSH é criada antes de ativar o `ufw`, para o Ansible não cortar a própria ligação.

### 6. Grupo `developers`, `devuser` e Política de Passwords (PAM)

O *role* `hardening` corre nas VMs `app` e `db` (grupo `hardened`). Os parâmetros da política estão em `roles/hardening/defaults/main.yml`:

```yaml
dev_user: devuser
# Initial password, generated once in CA3/part1/secrets/ (git-ignored)
dev_user_password: "{{ lookup('ansible.builtin.password', playbook_dir + '/../secrets/devuser_password length=16 chars=ascii_letters,digits') }}"

# Password policy (slides 9 and 10)
pam_minlen: 12          # minimum length
pam_minclass: 3         # at least 3 of the 4 classes (upper, lower, digit, symbol)
pam_remember: 5         # the last 5 passwords cannot be reused
pam_deny: 5             # failed attempts before locking
pam_unlock_time: 600    # locked for 10 minutes
pam_fail_interval: 900  # failures counted within 15 minutes
```

#### 6.1 Grupo e utilizador (`tasks/users.yml`)

```yaml
- name: Group developers
  ansible.builtin.group:
    name: "{{ developers_group }}"
    state: present

- name: User devuser, member of developers
  ansible.builtin.user:
    name: "{{ dev_user }}"
    groups: "{{ developers_group }}"
    append: true
    shell: /bin/bash
    create_home: true
    password: "{{ dev_user_password | password_hash('sha512') }}"
    update_password: on_create
  no_log: true
```

* **Password inicial gerada, não escrita no código.** O *lookup* `password` cria `secrets/devuser_password` na primeira execução (16 caracteres aleatórios) e reutiliza-a nas seguintes. A pasta `secrets/` está no `.gitignore`.
* **`update_password: on_create`.** O `password_hash` usa um *salt* aleatório, por isso o *hash* é diferente em cada execução. Sem esta opção, o Ansible mudaria a password em todas as execuções (falhando a idempotência) e apagaria qualquer password que o `devuser` tivesse definido entretanto.
* **`no_log: true`.** Sem esta opção, o output do Ansible mostraria o *hash* da password nos argumentos da tarefa (secção 8).

#### 6.2 Complexidade e histórico (`tasks/pam_password.yml`)

O ficheiro instala o `libpam-pwquality` (módulo PAM) e o `libpwquality-tools` (comando `pwscore`), e gera dois ficheiros a partir de *templates*. As regras de complexidade vão para uma pasta *drop-in*, para não alterar o `pwquality.conf` da distribuição.

`templates/pwquality.conf.j2` → `/etc/security/pwquality.conf.d/50-ca3.conf`:

```ini
# Managed by Ansible (CA3): password complexity for pam_pwquality
# All credits are 0, so minlen counts real characters only
minlen = {{ pam_minlen }}
dcredit = 0
ucredit = 0
lcredit = 0
ocredit = 0
# At least {{ pam_minclass }} of the 4 classes (upper, lower, digit, other), not all four
minclass = {{ pam_minclass }}
```

**Porquê `minclass = 3` com todos os *credits* a `0`?** O `pam_pwquality` tem duas formas de exigir classes de caracteres:

* ***credits* negativos** (`dcredit=-1`, `ucredit=-1`, ...) tornam **obrigatória** cada classe. Com as quatro a `-1`, seriam exigidas as quatro classes, que é precisamente o que o enunciado diz para **não** fazer;
* **`minclass = 3`** exige 3 classes **quaisquer** das 4, que é o pedido.

Os *credits* positivos (o antigo `pam_cracklib` usava `1` por omissão) dariam um "bónus" de comprimento por cada dígito ou símbolo, permitindo passwords com menos de 12 caracteres. Fixá-los explicitamente a `0` garante que `minlen = 12` significa 12 caracteres reais, em qualquer versão.

`templates/ca3-pwhistory.j2` → `/usr/share/pam-configs/ca3-pwhistory`:

```text
Name: CA3 - password history with pam_pwhistory (last {{ pam_remember }})
Default: yes
Priority: 512
Password-Type: Primary
Password:
	requisite	pam_pwhistory.so remember={{ pam_remember }} use_authtok
Password-Initial:
	requisite	pam_pwhistory.so remember={{ pam_remember }}
```

O `pam_pwhistory` guarda os *hashes* das últimas 5 passwords de cada utilizador em `/etc/security/opasswd` e recusa uma password nova igual a qualquer delas. A prioridade `512` coloca-o **depois** do `pam_pwquality` (prioridade `1024` no perfil do Ubuntu) e **antes** do `pam_unix` (`256`). O `use_authtok` faz com que use a password já pedida e validada pelo `pam_pwquality`, em vez de a pedir outra vez.

#### 6.3 Bloqueio da conta (`tasks/pam_lockout.yml`)

`templates/faillock.conf.j2` → `/etc/security/faillock.conf`:

```ini
# Managed by Ansible (CA3): account lockout for pam_faillock
deny = {{ pam_deny }}
unlock_time = {{ pam_unlock_time }}
fail_interval = {{ pam_fail_interval }}
audit
```

O `pam_faillock` precisa de estar em **três** sítios da pilha PAM, por isso há dois perfis:

`templates/ca3-faillock-notify.j2` (prioridade `1024`, antes do `pam_unix`):

```text
Name: CA3 - refuse locked accounts and reset the counter (pam_faillock preauth/account)
Default: yes
Priority: 1024
Auth-Type: Primary
Auth:
	requisite	pam_faillock.so preauth
Auth-Initial:
	requisite	pam_faillock.so preauth
Account-Type: Primary
Account:
	required	pam_faillock.so
Account-Initial:
	required	pam_faillock.so
```

`templates/ca3-faillock.j2` (prioridade `0`, depois do `pam_unix`):

```text
Name: CA3 - lock the account after {{ pam_deny }} failed logins (pam_faillock authfail)
Default: yes
Priority: 0
Auth-Type: Primary
Auth:
	[default=die]	pam_faillock.so authfail
```

| Posição na pilha | Linha | Função |
|---|---|---|
| `auth`, antes do `pam_unix` | `requisite pam_faillock.so preauth` | Se a conta estiver bloqueada, recusa logo, sem sequer verificar a password |
| `auth`, depois do `pam_unix` | `[default=die] pam_faillock.so authfail` | Só é alcançada quando o `pam_unix` falha; regista a falha e, à 5.ª em 15 minutos, bloqueia a conta |
| `account` | `required pam_faillock.so` | Depois de uma autenticação bem-sucedida, limpa o registo de falhas |

O bloqueio dura `unlock_time = 600` segundos (10 minutos). O `fail_interval = 900` define a janela em que as falhas são contadas: 5 falhas espalhadas por uma semana não bloqueiam a conta. As falhas são guardadas em `/var/run/faillock/<utilizador>` e podem ser consultadas e limpas com o comando `faillock`. Por omissão, o `root` nunca é bloqueado (não foi ativado o `even_deny_root`), para que não seja possível bloquear a administração da máquina com tentativas de login falhadas.

#### 6.4 Aplicação dos perfis (*handler*)

```yaml
- name: Apply PAM profiles
  ansible.builtin.command:
    cmd: pam-auth-update --package --enable pwquality ca3-pwhistory ca3-faillock ca3-faillock-notify
  environment:
    DEBIAN_FRONTEND: noninteractive
  changed_when: true
```

**Porquê perfis do `pam-auth-update` e não editar `/etc/pam.d/common-*` diretamente?** No Debian e no Ubuntu, os ficheiros `/etc/pam.d/common-auth`, `common-account` e `common-password` são **gerados** pelo `pam-auth-update` a partir dos perfis em `/usr/share/pam-configs/`. Uma edição manual (ou com `lineinfile`) seria sobrescrita na próxima atualização de um pacote PAM, ou faria o `pam-auth-update` deixar de gerir os ficheiros. Com perfis próprios, a configuração é integrada pela ferramenta da distribuição, na posição definida pela prioridade, e sobrevive às atualizações. O comando só corre como *handler*, ou seja, apenas quando um dos perfis mudou.

#### 6.5 Verificação automática (`tasks/verify.yml`)

O *playbook* não se limita a escrever ficheiros: confirma com um `grep` (e `failed_when`) que as três linhas estão de facto nas pilhas PAM geradas, e usa o `pwscore` (que aplica as mesmas regras do `pam_pwquality`) para testar a política:

| Password | Comprimento | Classes | Esperado |
|---|---|---|---|
| `Rb4!x9` | 6 | 4 | recusada (curta, apesar de ter as 4 classes) |
| `ribeiradouro42` | 14 | 2 (minúsculas, dígitos) | recusada |
| `RIBEIRADOURO` | 12 | 1 (maiúsculas) | recusada |
| `Ribeira42Douro` | 14 | 3 (maiúsculas, minúsculas, dígitos) | **aceite**, sem símbolos |

O último caso prova que a política exige 3 das 4 classes e não as 4.

#### 6.6 Testes manuais

**Complexidade e histórico.** A password inicial do `devuser` está em `secrets/devuser_password`. Os testes devem ser feitos **como `devuser`** e não como `root`: para o `root`, o `pam_pwquality` e o `pam_pwhistory` apenas avisam (não estão configurados com `enforce_for_root`).

```powershell
vagrant ssh app
```
```bash
su - devuser          # password de secrets/devuser_password
passwd                # 1) password curta  2) só 2 classes  3) uma das últimas 5
```

**Bloqueio após 5 tentativas.** Na mesma VM, como `vagrant`:

```bash
su - devuser          # repetir 5 vezes, com uma password ERRADA
sudo faillock --user devuser
su - devuser          # com a password CERTA: continua a ser recusada
sudo faillock --user devuser --reset   # desbloqueio manual (ou esperar 10 minutos)
```

#### 6.7 Módulos, ficheiros e diferenças entre distribuições

| Requisito | Módulo PAM | Ficheiro de configuração (Ubuntu 24.04) | Ativado em |
|---|---|---|---|
| Mínimo 12 caracteres, 3 de 4 classes | `pam_pwquality.so` | `/etc/security/pwquality.conf.d/50-ca3.conf` | `common-password` (perfil `pwquality` do pacote) |
| Não reutilizar as últimas 5 | `pam_pwhistory.so` | opções no perfil; histórico em `/etc/security/opasswd` | `common-password` (perfil `ca3-pwhistory`) |
| Bloquear 10 min após 5 falhas | `pam_faillock.so` | `/etc/security/faillock.conf`; falhas em `/var/run/faillock/` | `common-auth`, `common-account` (perfis `ca3-faillock*`) |

A implementação depende da distribuição da box (Ubuntu 24.04, PAM 1.5):

* **Debian/Ubuntu.** As pilhas comuns (`/etc/pam.d/common-*`) são geradas pelo `pam-auth-update`. O `pam_faillock` já vem no `libpam-modules`, mas **não** tem perfil ativo por omissão, por isso foi preciso criar os perfis `ca3-faillock*`. O `pam_pwquality` vem no pacote `libpam-pwquality`, que instala e ativa o seu próprio perfil.
* **RHEL, Rocky, Alma, Fedora.** As pilhas são `/etc/pam.d/system-auth` e `password-auth`, geridas pelo `authselect`. O bloqueio ativa-se com a funcionalidade `with-faillock` (`authselect enable-feature with-faillock`), lendo os mesmos parâmetros de `/etc/security/faillock.conf`. O histórico ativa-se com a funcionalidade `with-pwhistory` nas versões mais recentes do `authselect` (ou com um perfil personalizado criado com `authselect create-profile`), e os seus parâmetros podem ficar em `/etc/security/pwhistory.conf`. O `pwquality.conf` é igual.
* **SUSE.** As pilhas `common-*` são geridas pelo `pam-config` (`pam-config -a --faillock`, `--pwhistory`, ...).
* **Distribuições antigas** (Ubuntu 18.04, CentOS 7, PAM < 1.5) não tinham `pam_faillock` ou tinham-no sem `faillock.conf`; o bloqueio fazia-se com o `pam_tally2` (`deny=5 unlock_time=600`), removido no PAM 1.5. O histórico fazia-se muitas vezes com a opção `remember=5` do próprio `pam_unix`.

Um *role* multi-distribuição escolheria os ficheiros de tarefas com `include_tasks: "pam_{{ ansible_os_family }}.yml"`. Aqui seria o único caso em que o `include_tasks` (dinâmico) se justifica, porque o nome do ficheiro depende de um *fact* recolhido durante a execução.

### 7. Permissões: Contas de Serviço, Grupo `developers` e ACLs

O enunciado pede que a Bookstore (na `app`) e o ficheiro da base de dados (na `db`) fiquem em pastas cujo acesso está limitado aos membros de `developers`, mas que as contas de serviço continuem a conseguir executar a aplicação e aceder à base de dados.

#### 7.1 VM `app`: `/opt/bookstore` (excerto de `roles/bookstore/tasks/deploy.yml`)

```yaml
- name: Application directory - group developers only (setgid keeps the group on new files)
  ansible.builtin.file:
    path: "{{ bookstore_home }}"
    state: directory
    owner: root
    group: "{{ developers_group }}"
    mode: "2750"

- name: ACL - the service account may read the application (now and for new files)
  ansible.posix.acl:
    path: "{{ bookstore_home }}"
    etype: user
    entity: "{{ bookstore_user }}"
    permissions: rx
    default: "{{ item }}"
    state: present
  loop: [false, true]
  loop_control:
    label: "{{ 'default ACL' if item else 'access ACL' }}"
```

| Caminho | Dono:grupo | Modo | ACL | Quem lê |
|---|---|---|---|---|
| `/opt/bookstore/` | `root:developers` | `2750` | `user:bookstore:r-x` (+ *default*) | `root`, `developers`, `bookstore` |
| `/opt/bookstore/bookstore.jar` | `root:developers` | `0640` | `user:bookstore:r--` | `root`, `developers`, `bookstore` |
| `/opt/bookstore/application.properties` | `root:developers` | `0640` | `user:bookstore:r--` | `root`, `developers`, `bookstore` |
| `/etc/bookstore/` e `bookstore.env` | `root:bookstore` | `0750` / `0640` | - | `root`, `bookstore` (**não** `developers`) |

**Porquê uma ACL e não pôr o `bookstore` no grupo `developers`?** As duas opções dariam acesso à aplicação, mas pôr a conta do serviço no grupo das pessoas daria ao serviço tudo o que os `developers` venham a ter no futuro, e o grupo deixaria de significar "pessoas da equipa de desenvolvimento". A ACL dá à conta `bookstore` **exatamente** leitura e execução sobre `/opt/bookstore`, e nada mais. O *setgid* (`2` no modo) faz com que ficheiros novos herdem o grupo `developers`, e a ACL *default* faz com que herdem a entrada do `bookstore`.

Os ficheiros copiados para a pasta não herdam a ACL *default* (o `copy` do Ansible escreve um ficheiro temporário e move-o, e um `mv` mantém as permissões originais). Por isso há uma segunda tarefa `acl` que aplica a entrada `user:bookstore:r--` diretamente ao `bookstore.jar` e ao `application.properties`.

**As credenciais da base de dados ficam fora da pasta dos `developers`.** O `bookstore.env`, com a password, está em `/etc/bookstore`, com grupo `bookstore`. Os `developers` leem o jar e a configuração, mas não a password.

#### 7.2 VM `db`: `/srv/h2` (`roles/h2/tasks/install.yml` e `database.yml`)

| Caminho | Dono:grupo | Modo | Quem lê | Quem escreve |
|---|---|---|---|---|
| `/srv/h2/` | `h2:developers` | `2750` | `h2`, `developers` | `h2` |
| `/srv/h2/bookstore.mv.db` | `h2:developers` | `0640` | `h2`, `developers` | `h2` |

Aqui não é preciso ACL: o serviço H2 corre como `h2`, que é o **dono** da pasta e do ficheiro. Os `developers` podem ler, só o `h2` escreve, e os outros utilizadores (incluindo o `vagrant`) não têm acesso. O unit do H2 tem `UMask=0027`, e o *setgid* da pasta dá o grupo `developers` aos ficheiros que o H2 cria mais tarde (por exemplo, o `.trace.db`).

#### 7.3 Verificação

```powershell
vagrant ssh app -c "getfacl /opt/bookstore; sudo -u devuser ls -l /opt/bookstore; sudo -u vagrant ls /opt/bookstore; sudo -u devuser cat /etc/bookstore/bookstore.env"
vagrant ssh db  -c "sudo ls -ld /srv/h2; sudo ls -l /srv/h2; sudo -u devuser ls -l /srv/h2; ls /srv/h2"
```

### 8. Credenciais Sensíveis e `no_log`

As passwords são geradas pelo *lookup* `ansible.builtin.password` na primeira execução e guardadas em `CA3/part1/secrets/` (ignorado pelo Git). Como a `ctrl` monta a pasta do projeto, os ficheiros ficam no PC de quem correu o `vagrant up`.

| Segredo | Ficheiro | Usado em |
|---|---|---|
| Password da base de dados (24 caracteres) | `secrets/db_password` | criação da BD, *health check* SQL, `bookstore.env` |
| Password inicial do `devuser` (16 caracteres) | `secrets/devuser_password` | criação do `devuser` |

Tarefas com `no_log: true`:

| Tarefa | O que ficaria exposto sem `no_log` |
|---|---|
| `hardening`: `User devuser, member of developers` | *hash* SHA-512 da password do `devuser` |
| `h2`: `Create {{ db_name }} with user {{ db_user }}` | password da BD na linha de comando (`argv`) |
| `h2`: `H2 answers a SQL query over TCP...` | password da BD na linha de comando e no resultado |
| `bookstore`: `Database credentials for the service` | conteúdo do `bookstore.env` (no `--diff`) |
| `bookstore`: `Clone or update the group repository` | um *token* dentro do `REPO_URL`, se existir (`no_log: "{{ '@' in repo_url }}"`) |

Com `no_log`, o Ansible mostra apenas `"the output has been hidden due to the fact that 'no_log: true' was specified for this result"`, mesmo com `-vvv`. A contrapartida é que, se uma destas tarefas falhar, o erro também fica escondido; para depurar, pode retirar-se temporariamente o `no_log`, numa máquina de testes.

Outras medidas, já vindas do CA2: a password nunca aparece no `application.properties` (o Spring lê `${DB_USER}`/`${DB_PASSWORD}` do ambiente, preenchido pelo `EnvironmentFile` do `systemd`), e o servidor H2 corre sem `-ifNotExists`, por isso um cliente que chegue à porta não pode criar bases de dados.

### 9. Os Serviços

#### 9.1 VM `db`: H2 em modo servidor (*role* `h2`)

O comportamento é o do CA2 (secção 5 do relatório do CA2 Part 2), agora descrito em tarefas Ansible:

* **`install.yml`**: JRE 17 (só o *runtime*, a `db` não compila nada), conta de sistema `h2` sem *shell*, pasta `/srv/h2` e o jar do H2. O `get_url` usa `checksum: "sha1:<url>.sha1"`: o Ansible descarrega o SHA-1 publicado no Maven Central e recusa um jar que não corresponda. Um *link* `h2.jar` aponta para a versão em uso.
* **`database.yml`**: se `/srv/h2/bookstore.mv.db` ainda não existir, para o serviço e cria a base de dados **localmente** com o utilizador `bookstore`, que fica administrador. Se já existir, não faz nada.
* **`service.yml`**: unit `systemd` a partir de `h2.service.j2` (`-tcp -tcpAllowOthers -tcpPort 9092 -baseDir /srv/h2`, `User=h2`, `Restart=on-failure`, `NoNewPrivileges`, `PrivateTmp`). O `meta: flush_handlers` reinicia o serviço **antes** dos *health checks* se o unit tiver mudado.

#### 9.2 VM `app`: Bookstore (*role* `bookstore`)

Excerto de `tasks/build.yml`:

```yaml
- name: Build with the Gradle Wrapper (only when the code changed, the jar is missing or forced)
  ansible.builtin.command:
    cmd: ./gradlew clean build --no-daemon --console=plain
    chdir: "{{ bookstore_project_dir }}"
  become_user: vagrant
  when: >-
    build_apps | bool and
    (force_build | bool or bookstore_repo is changed or bookstore_jars.matched == 0)
```

**Diferença importante em relação ao CA2.** No CA2, com `BUILD_APPS=true`, o jar era recompilado em **todas** as execuções; como um jar novo nunca é igual byte a byte ao anterior, o serviço era sempre reiniciado e a segunda execução nunca dava "0 alterações". Agora o *build* só corre se o `git` trouxe código novo (`bookstore_repo is changed`), se ainda não existir jar, ou se for pedido com `FORCE_BUILD=true`. É isto que torna o *role* idempotente (secção 11).

`tasks/deploy.yml` instala o jar, o `application.properties`, o `bookstore.env`, o `wait-for-h2.sh` e o unit `systemd`, cada um a partir de um *template* ou com `copy`. Todas estas tarefas notificam o *handler* `Restart bookstore`, que só corre se alguma delas mudou. O `ExecStartPre=/usr/local/bin/wait-for-h2.sh 192.168.56.11 9092 60` mantém-se, para que a JVM nunca arranque sem a base de dados (incluindo depois de um *reboot*), tal como foi testado na secção 8 do CA2.

#### 9.3 VM `proxy`: Nginx (*role* `nginx`)

`templates/bookstore.conf.j2` é o site do CA2, com o IP da `app` vindo do inventário (`upstream bookstore_app { server {{ app_ip }}:{{ app_port }}; }`), o `location = /nginx-health` e `proxy_set_header Host $http_host` (para os links HATEOAS manterem a porta `8080`).

As três tarefas de configuração (site, link em `sites-enabled`, remoção do `default`) notificam dois *handlers*: `Check nginx configuration` (`nginx -t`) e `Reload nginx`. O Ansible corre os *handlers* pela ordem em que estão **definidos**, não pela ordem em que são notificados, por isso o `nginx -t` corre sempre antes do `reload`. Se a configuração for inválida, o *playbook* falha nesse ponto e o Nginx continua a servir a configuração anterior.

### 10. Health Checks

O enunciado exige que os *health checks* verifiquem a disponibilidade **e** o funcionamento ao nível da aplicação: um processo a correr ou uma porta aberta não chegam.

| VM | Verificação | Nível | Tarefa |
|---|---|---|---|
| `db` | `systemctl is-active h2` | processo | `h2/tasks/health.yml` |
| `db` | porta `9092` a escutar (`wait_for`) | rede | `h2/tasks/health.yml` |
| `db` | `SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLES` pela porta TCP, com as credenciais da aplicação | **aplicação** | `h2/tasks/health.yml` |
| `app` | a `app` chega à porta `9092` da `db` (firewall e rede) | rede | `bookstore/tasks/health.yml` |
| `app` | `/actuator/health` com `status 200` **e** componente `db` em `UP` | **aplicação** | `bookstore/tasks/health.yml` |
| `app` | `/books` devolve uma lista JSON não vazia | **aplicação** | `bookstore/tasks/health.yml` |
| `proxy` | `/nginx-health` devolve `ok` (o Nginx responde sem tocar na `app`) | serviço | `nginx/tasks/health.yml` |
| `proxy` | `/actuator/health` **através da proxy**, com `db` em `UP` | **ponta a ponta** | `nginx/tasks/health.yml` |
| `proxy` | `/books` através da proxy, com dados e cabeçalho `Server: nginx` | **ponta a ponta** | `nginx/tasks/health.yml` |
| `app`, `db` | pilhas PAM com os três módulos; `pwscore` recusa/aceita as passwords de teste | configuração | `hardening/tasks/verify.yml` |

#### 10.1 `db`

A consulta SQL passa pelo protocolo TCP do servidor e autentica-se com as credenciais da aplicação. Se a password ou o nome da base de dados estiverem errados, a verificação falha, mesmo com a porta aberta.

#### 10.2 `app`

```yaml
- name: Bookstore is UP and its database connection is UP (/actuator/health)
  ansible.builtin.uri:
    url: "http://localhost:{{ app_port }}/actuator/health"
    return_content: true
  register: app_health
  retries: 30
  delay: 3
  until: >-
    app_health.status | default(0) == 200 and
    app_health.json.components.db.status | default('DOWN') == 'UP'
```

#### 10.3 `proxy`

O pedido ao `/books` é feito com o cabeçalho `Host: localhost:8080`, que simula o pedido do browser do host, e o cabeçalho de resposta `Server: nginx` confirma que a resposta veio **através** do Nginx. Se esta tarefa passar, está provado o caminho completo Nginx → `app` → `db`.

**Tratamento de erros e condições transitórias.** O enunciado pede o uso de `failed_when` e `retries`/`until`:

* **`retries`/`until`** nas operações que dependem da rede ou de um serviço que ainda está a arrancar: `apt` (servidor de pacotes ou *lock* do `dpkg` ocupado pelo `unattended-upgrades`, com `lock_timeout: 300`), `get_url` do H2, `git clone`, `gradlew build`, a consulta SQL ao H2, o `/actuator/health` (o Spring Boot demora 15 a 30 s a arrancar) e o `/actuator/health` através da proxy;
* **`failed_when`** onde o código de saída não chega para decidir: um `uri` que responde `200` mas com uma lista vazia, uma resposta que não veio do Nginx, o `grep` das pilhas PAM, ou o `pwscore`, em que o sucesso (`rc == 0`) com uma password fraca é que é a falha;
* **`changed_when: false`** em todas as verificações, que nunca alteram nada e por isso não devem contar como alterações.

#### 10.4 Execução só dos health checks

```powershell
vagrant ssh ctrl -c "cd /vagrant/ansible && ansible-playbook site.yml --tags health"
```

### 11. Idempotência

Para verificar a idempotência, o *playbook* é executado duas vezes seguidas:

```powershell
vagrant up                                        # 1.ª execução (cria as VMs e corre o Ansible)
vagrant provision ctrl --provision-with ansible   # 2.ª execução
```

Na segunda execução, o `PLAY RECAP` deve mostrar `changed=0` nas três VMs, pelas seguintes razões:

| Tarefa | Porque não muda na 2.ª execução |
|---|---|
| `apt` (todos os *roles*) | `state: present` e `cache_valid_time: 86400`: os pacotes já estão instalados e a cache tem menos de 24 h |
| `ufw` | O módulo compara as regras existentes antes de as acrescentar |
| `user` do `devuser` | `update_password: on_create`; o *hash* com *salt* novo não é aplicado |
| Perfis PAM e `pam-auth-update` | Os *templates* não mudaram, por isso o *handler* não é notificado |
| Criação da base de dados | Só corre se `bookstore.mv.db` não existir |
| `get_url` do H2 | O ficheiro já existe com o *checksum* certo |
| `git` | Não há *commits* novos no `repo_branch` |
| `gradlew build` | Não corre: o código não mudou, o jar existe e `FORCE_BUILD=false` |
| `copy`/`template`/`acl` | Os ficheiros instalados são iguais; nenhum *handler* de *restart*/*reload* é notificado |
| *Health checks* | Todos com `changed_when: false` |

**Alterações esperadas na segunda execução (não são problemas de idempotência):**

* **Novos *commits* no `main` entre as duas execuções** (por exemplo, um colega fez *push*). O `git` traz o código novo (`changed`), o *build* corre, o jar novo é instalado (`changed`) e a Bookstore é reiniciada (`changed`). É o comportamento pretendido: o estado desejado é "a última versão do `main`", e esse estado mudou. Para isolar o teste de idempotência, pode correr-se com `CLONE_REPO=false`.
* **`FORCE_BUILD=true`.** O *build* é pedido explicitamente; o jar é sempre diferente byte a byte e o serviço é reiniciado.

### 12. Problemas Encontrados e Soluções

| Problema | Causa | Solução |
|---|---|---|
| O Ansible não corre no host | O Windows não é suportado como nó de controlo do Ansible | VM `ctrl` com o provisionador `ansible_local` |
| O Ansible ignorava o `ansible.cfg` | O `vboxsf` monta a pasta sincronizada com `777`, e o Ansible ignora um `ansible.cfg` numa pasta com escrita para todos | `mount_options: ["dmode=755", "fmode=644"]` na `ctrl` |
| O `ssh` recusava a chave do Ansible | A chave na pasta sincronizada fica com `0644` | `ctrl.sh` copia-a para `~/.ssh` com `0600` |
| `authorized_keys` com CRLF quando gerado no Windows | `File.write` em modo texto no Windows | `File.binwrite` no Vagrantfile |
| Avisos de grupos com o mesmo nome dos hosts | `[db]` e o host `db` ficavam ambíguos | Grupos com sufixo `_servers` |
| A conta `bookstore` deixava de ler os ficheiros instalados | Os ficheiros movidos pelo `copy` não herdam a ACL *default* da pasta | Segunda tarefa `acl` em cada ficheiro instalado |
| O `devuser` mudava de password em todas as execuções | `password_hash` usa um *salt* aleatório | `update_password: on_create` |
| Editar `/etc/pam.d/common-*` não era persistente | Os ficheiros são gerados pelo `pam-auth-update` | Perfis próprios em `/usr/share/pam-configs/` |
| Exigir classes com *credits* `-1` obrigaria às 4 classes | Semântica dos *credits* do `pam_pwquality` | `minclass = 3` com todos os *credits* a `0` |
| A segunda execução reiniciava sempre a Bookstore (herdado do CA2) | O jar recompilado nunca é igual byte a byte | *Build* só quando o código muda ou com `FORCE_BUILD=true` |

**Limitação conhecida (herdada do CA2).** O `wait-for-h2.sh` pode esperar até cerca de 120 s quando a `db` está desligada (60 tentativas de ~2 s), mas o `systemd` interrompe o `ExecStartPre` ao fim de 90 s (`TimeoutStartSec` por omissão). O resultado é correto (a JVM não arranca e o serviço volta a tentar), mas o tempo de espera é limitado pelo `systemd`. Melhoria possível: `TimeoutStartSec=infinity` no `bookstore.service.j2`.

### 13. Reprodução do Trabalho

Para reproduzir a Parte 1 numa máquina com o VirtualBox, o Vagrant e o cliente OpenSSH do Windows instalados (não é preciso instalar o Ansible no host):

```powershell
git clone https://github.com/Rochaprtisep/cogsi2627-1220788-1231013.git
cd cogsi2627-1220788-1231013\CA3\part1
vagrant up
```

Se as VMs do CA2 estiverem ligadas, é preciso desligá-las primeiro (`vagrant halt` na pasta `CA2/part2`), porque usam os mesmos IPs e a mesma porta `8080` no host.

No primeiro `vagrant up` são geradas as chaves SSH (`keys/`), as VMs `db`, `app` e `proxy` são criadas, e a `ctrl` instala o Ansible e corre o `site.yml`. As passwords (`secrets/`) são geradas pelo Ansible. No fim, a Bookstore está disponível em `http://localhost:8080`.

Outros comandos úteis:

| Comando | Efeito |
|---|---|
| `vagrant provision ctrl --provision-with ansible` | Volta a correr o *playbook* completo (idempotente) |
| `vagrant ssh ctrl -c "cd /vagrant/ansible && ansible-playbook site.yml --tags health"` | Só os *health checks* |
| `vagrant ssh ctrl -c "cd /vagrant/ansible && ansible-playbook site.yml --limit db_servers"` | Só a `db` (as *plays* dos outros grupos são ignoradas) |
| `vagrant ssh ctrl -c "cd /vagrant/ansible && ansible-inventory --graph"` | Inventário |
| `$env:FORCE_BUILD="true"; vagrant provision ctrl --provision-with ansible` | Força o *build* da Bookstore |
| `$env:CLONE_REPO="false"; vagrant provision ctrl --provision-with ansible` | *Deploy* sem atualizar o repositório |
| `vagrant destroy -f` | Apaga as VMs (e os dados do H2, que estão na `db`) |

**Atenção:** se a pasta `secrets/` for apagada **sem** destruir a `db`, a password nova deixa de coincidir com a da base de dados existente e o *health check* do H2 falha com *"Wrong user name or password"*. Nesse caso: `vagrant destroy -f db`, `vagrant up db` e `vagrant provision ctrl --provision-with ansible`.

**Reflexão Prática:**
A passagem da *shell* para o Ansible mudou sobretudo a forma de pensar o provisionamento. Nos scripts do CA2, a idempotência tinha de ser programada à mão em cada passo (`dpkg -s`, `cmp`, `if [ -f ... ]`), e o reinício só quando algo mudava exigia uma função própria (`put`). No Ansible, cada módulo descreve um **estado desejado** e já sabe compará-lo com o estado atual; os *handlers* tratam do "reiniciar só se mudou". O código ficou mais curto, mais legível e organizado em *roles* reutilizáveis.

A idempotência não é, no entanto, automática. Tarefas `command` precisam de `changed_when`/`when` explícitos, o `password_hash` e os jars recompilados mostraram que "o mesmo conteúdo" nem sempre produz o mesmo resultado, e a segunda execução com "0 alterações" só foi possível depois de repensar quando o *build* deve correr. A política PAM mostrou também que a gestão de configuração depende da distribuição: o mesmo requisito traduz-se em `pam-auth-update` no Ubuntu, `authselect` no RHEL e `pam-config` no SUSE.

---

## Alternativa Tecnológica: Análise e Comparação

O enunciado pede a análise de ferramentas de gestão de configuração alternativas ao Ansible. As alternativas mais usadas são o **Puppet**, o **Chef** e o **SaltStack (Salt)**. Todas descrevem o estado desejado dos servidores em código, mas diferem na arquitetura, na linguagem e no modelo de execução.

| Característica | **Ansible** (solução base) | **Puppet** | **Chef** | **Salt** |
|---|---|---|---|---|
| Arquitetura | Sem agente (SSH) | Agente + servidor (ou `puppet apply` sem servidor) | Agente (`chef-client`) + Chef Infra Server (ou `chef-solo`/*local mode*) | Agente (`salt-minion`) + *master*, ou `salt-ssh` sem agente |
| Modelo | *Push* | *Pull* (agente consulta o servidor periodicamente) | *Pull* | *Push* e *pull* (barramento de eventos ZeroMQ) |
| Linguagem | YAML + Jinja2 | Puppet DSL (declarativa) | Ruby DSL | YAML + Jinja2 (*states*) |
| Ordem de execução | Sequencial, pela ordem das tarefas | Grafo de dependências (`require`, `before`, `notify`) | Sequencial, pela ordem dos recursos | Sequencial por omissão; `require`/`watch` |
| Unidade de reutilização | *Role*, *collection* | Módulo, classe (padrão *roles and profiles*) | *Cookbook*, *recipe* | *State*, *formula* |
| Dados e segredos | `group_vars`, `host_vars`, Ansible Vault | Hiera, `hiera-eyaml` | *Attributes*, *data bags* (cifrados), Chef Vault | *Pillar* (com GPG) |
| Inventário | Ficheiro ou dinâmico | Nós registados no servidor (certificados) | Nós registados no servidor | *Minions* aceites pelo *master*; alvos por *grains* |
| Repetição e erros | `retries`/`until`, `failed_when` | `exec`: `tries`, `try_sleep`, `unless`, `onlyif` | `retries`, `retry_delay`, `ignore_failure` em qualquer recurso | `retry` (`attempts`, `interval`), `onfail` |
| Desvio de configuração (*drift*) | Só quando se volta a correr | Corrigido automaticamente a cada execução do agente (30 min por omissão) | Corrigido a cada execução do `chef-client` | Pode ser agendado no *minion* |
| Provisionador nativo no Vagrant | `ansible`, `ansible_local` | `puppet` (*apply*), `puppet_server` | `chef_solo`, `chef_zero`, `chef_client`, `chef_apply` | `salt` |
| Curva de aprendizagem | Baixa | Média/alta (DSL própria, grafo) | Alta (Ruby) | Média |

**Diferenças principais em relação ao Ansible:**

* **Agente vs. sem agente.** O Ansible só precisa de SSH e Python nas máquinas geridas, o que encaixou bem neste trabalho (a `ctrl` liga-se às VMs com uma chave). O Puppet, o Chef e o Salt (modo clássico) exigem um agente instalado e registado em cada máquina, mas em troca corrigem o *drift* automaticamente: se alguém editar `/etc/security/faillock.conf` à mão, o agente repõe-no na execução seguinte, sem ninguém correr nada.
* **Declarativo puro vs. procedural.** No Puppet, a ordem das linhas não importa: o Puppet constrói um grafo de recursos e ordena-os pelas dependências declaradas. No Ansible e no Chef, a ordem do ficheiro é a ordem de execução, o que é mais fácil de ler mas obriga a pensar na sequência.
* **Orquestração entre máquinas.** O Ansible tem orquestração simples: as *plays* do `site.yml` correm pela ordem `db` → `app` → `proxy`. No Puppet e no Chef, cada agente configura apenas a sua máquina, sem saber das outras; a ordem entre máquinas exige mecanismos extra (*exported resources* com PuppetDB, *search* no Chef Server) ou uma ferramenta externa. O Salt tem o *orchestrate runner* para isso.
* ***Health checks*.** O módulo `uri` do Ansible, com `until`, é muito direto. No Puppet não há um recurso equivalente nativo: faz-se com `exec` de um `curl` e `tries`/`try_sleep`. No Chef, com um recurso `http_request` ou um `ruby_block`. No Salt existe o *state* `http.query`, com `status` e `match`.

### Design da solução com cada alternativa

**Puppet (`puppet apply`, sem servidor).** O provisionador `puppet` do Vagrant correria o `puppet apply` em cada VM, com os módulos partilhados por pasta sincronizada (sem VM `ctrl` e sem servidor Puppet). Os *roles* atuais passariam a classes, seguindo o padrão *roles and profiles*: `profile::common` (recursos `package` e `exec` para o `ufw`, ou um módulo da comunidade para o `ufw`), `profile::hardening` (`group`, `user`, `file` com *templates* EPP para o `pwquality.conf.d`, o `faillock.conf` e os perfis do `pam-auth-update`, e um `exec { 'pam-auth-update': refreshonly => true }` notificado por eles, que é o equivalente ao *handler*), `profile::h2`, `profile::bookstore` (`vcsrepo` ou `exec` para o *clone*, `exec` do Gradle com `creates`/`unless`, `file` com `posix_acl` para as ACLs, `service` com `subscribe`) e `profile::nginx`. Cada VM teria uma classe `role::db`, `role::app` ou `role::proxy`. Os IPs, versões e parâmetros da política PAM viriam do Hiera; a password da base de dados, do `hiera-eyaml`, e os parâmetros sensíveis seriam do tipo `Sensitive`, que o Puppet esconde dos *logs* (equivalente ao `no_log`). A ordem `db` → `app` → `proxy` continuaria a ser garantida pela ordem de definição no Vagrantfile.

**Chef (`chef_zero`).** Um *cookbook* `cogsi` com uma *recipe* por *role* atual (`common`, `hardening`, `h2`, `bookstore`, `nginx`) e *templates* ERB. Os nós `db`, `app` e `proxy` teriam *run lists* diferentes. Os segredos ficariam num *data bag* cifrado e os recursos que os usam teriam `sensitive true`. Os *health checks* seriam recursos `http_request` ou `ruby_block` com `retries`/`retry_delay`. Os *handlers* do Ansible seriam `notifies :restart, 'service[bookstore]', :delayed`.

**Salt (`salt-ssh` ou *masterless*).** É a alternativa mais próxima do Ansible: *states* em YAML + Jinja2, com uma `top.sls` a associar *states* a máquinas. Com `salt-ssh`, a VM `ctrl` manteria o mesmo papel, sem agentes. A password ficaria no *pillar*. Os *health checks* usariam o *state* `http.query` com `status: 200` e `match`. A ordem `db` → `app` → `proxy` seria feita com um *orchestrate* (`salt-run state.orchestrate`).

**Escolha para implementação.** O **Puppet** em modo `puppet apply` é a alternativa que mais contrasta com o Ansible (declarativo com grafo de dependências, DSL própria e modelo *pull*) e tem provisionador nativo no Vagrant, o que permite manter a mesma arquitetura de VMs, os mesmos IPs e as mesmas verificações. As diferenças observadas seriam assim diferenças entre as duas ferramentas.

## Alternativa Tecnológica: Implementação

[POR FAZER: implementação da alternativa com Puppet, com os ficheiros, o output e a reflexão sobre as diferenças em relação ao Ansible, identificando os requisitos não cobertos. Se não for implementada, remover esta secção.]

---

## Autoavaliação

| Membro | Contribuição |
|---|---|
| 1220788 - Pedro Rocha | 50% |
| 1231013 - Tiago Fontes | 50% |
