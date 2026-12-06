# CA6 — Observability

## Relatório Técnico — Partes 1 e 2

**Unidade Curricular:** Configuração e Gestão de Sistemas (COGSI)  
**Mestrado:** Engenharia Informática / Engenharia de Segurança Informática  
**Instituto Superior de Engenharia do Porto (ISEP)**  

**Autores:**
- **1231013** — Tiago Fontes (50%)
- **1220788** — Pedro Rocha (50%)

---

## 1. Introdução e Ambiente

O objetivo do CA6 é construir uma plataforma de observabilidade para o Bookstore (a aplicação Spring Boot dos CAs anteriores) com **Prometheus** e **Grafana**, seguindo os princípios de **Observability-as-Code**: toda a configuração (VMs, exporters, scrape configs, regras, alertas e dashboards) está versionada no repositório e é aplicada automaticamente pelo provisionamento, sem passos manuais nas interfaces web.

- **Parte 1:** recolha de métricas de infraestrutura e de aplicação com Prometheus, análise com PromQL e deteção de indisponibilidade.
- **Parte 2:** recording rules, alerting rules, Alertmanager e dashboards Grafana.
- **Alternativa:** os requisitos da Parte 2 implementados com Zabbix 7.0 LTS, sem Prometheus nem Grafana (secção 5).

### Ferramentas e Versões Utilizadas

| Ferramenta / Componente | Versão / Especificação | Finalidade no Projeto |
|---|---|---|
| **Hypervisor** | VirtualBox 7.2.22 | Execução das VMs |
| **IaC / Virtualização** | Vagrant + box `bento/ubuntu-24.04` (202510.26.0) | Criação e provisionamento das 4 VMs |
| **Prometheus** | 2.45 (pacote Ubuntu 24.04) | Recolha e armazenamento das métricas, PromQL |
| **Node Exporter** | 1.7.0 (pacote `prometheus-node-exporter`) | Métricas de infraestrutura (CPU, memória, disco, rede) de cada VM |
| **Alertmanager** | 0.26 (pacote `prometheus-alertmanager` do Ubuntu 24.04, com `amtool`) | Routing, grouping e inibição dos alertas (Parte 2) |
| **Grafana** | OSS, repositório oficial `apt.grafana.com` (canal stable) | Dashboards provisionados como código (Parte 2) |
| **Micrometer / Spring Boot Actuator** | Spring Boot 3.5.9 + `micrometer-registry-prometheus` (versão do BOM) | Métricas da aplicação em `/actuator/prometheus` |
| **Zabbix** (alternativa) | 7.0 LTS, repositório oficial `repo.zabbix.com` (servidor PostgreSQL, frontend Nginx/PHP-FPM, agent 2) | Solução alternativa: recolha, alertas, gestão de alertas e dashboards (secção 5) |

---

## 2. Arquitetura da Solução

Estrutura semelhante à Parte 2 do CA2: aplicação, base de dados e reverse proxy em VMs separadas, com uma VM dedicada à monitorização. A rede privada usa `192.168.56.4x` porque `.1x` já é usada pelo CA2 e `.2x`/`.3x` pelo CA5, o que permite ter os ambientes ligados em simultâneo sem conflitos de IP.

| Nó | IP | Papel | Portas abertas (ufw) |
|---|---|---|---|
| **db** | 192.168.56.41 | H2 em modo servidor + Node Exporter | 9092 (só app), 9100 (só monitor) |
| **app** | 192.168.56.42 | Bookstore (Spring Boot + Actuator/Micrometer) + Node Exporter | 8080 (só proxy e monitor), 9100 (só monitor) |
| **proxy** | 192.168.56.43 | Nginx + Node Exporter | 80 (host `localhost:8080`), 9100 (só monitor) |
| **monitor** | 192.168.56.44 | Prometheus (Parte 1); Alertmanager e Grafana (Parte 2) + Node Exporter | 9090 (host `localhost:9090`); Parte 2: 9093 e 3000 (host `localhost:9093`, `localhost:3000`) |

```text
             host (Windows)
   localhost:8080 │        │ localhost:9090
                  ▼        ▼
            ┌────────┐  ┌──────────┐
            │ proxy  │  │ monitor  │  Prometheus
            │ Nginx  │  │          │──┐ scrape :9100 (todas as VMs)
            └───┬────┘  └────┬─────┘  │
                │ :8080      │ :8080 /actuator/prometheus
                ▼            ▼        │
            ┌──────────────────┐      │
            │ app (Bookstore)  │◀─────┘
            └────────┬─────────┘
                     │ :9092 (JDBC)
                     ▼
            ┌──────────────────┐
            │ db (H2)          │
            └──────────────────┘
```

Ficheiros:

```text
CA6/
  README.md
  images/                     # screenshots das evidências
  bookstore/                  # código do Bookstore (CA1) com Micrometer e métricas de negócio
  part1/
    Vagrantfile               # 4 VMs: db, app, proxy, monitor
    provision/
      db.sh, wait-for-h2.sh   # H2 em modo servidor (igual ao CA2)
      app-setup.sh            # Java, ufw (8080 só a partir do proxy e do monitor)
      app-build.sh            # build do Bookstore a partir de CA6/bookstore (pasta partilhada /ca6)
      app-deploy.sh           # serviço systemd do Bookstore
      proxy.sh                # Nginx + ufw
      node-exporter.sh        # Node Exporter em todas as VMs (9100 só a partir do monitor)
      monitor.sh              # Prometheus: valida e instala o prometheus.yml
    config/
      prometheus/             # prometheus.yml (scrape configs, labels)
      nginx/                  # configuração do reverse proxy
      app/                    # application.properties do Bookstore
  part2/
    Vagrantfile               # as mesmas 4 VMs; monitor com Alertmanager e Grafana
    provision/
      monitor.sh              # Prometheus + regras, Alertmanager, alert-logger e Grafana (valida tudo)
      alert-logger.py         # recetor webhook das notificações do Alertmanager
      ...                     # restantes scripts iguais à Parte 1
    scripts/
      load.sh                 # gerador de tráfego (corre na VM proxy)
    config/
      prometheus/prometheus.yml
      prometheus/rules/       # recording.yml, alerts.yml e tests/alerts_test.yml
      alertmanager/           # alertmanager.yml (routing, grouping, severidades)
      grafana/provisioning/   # datasources e dashboards provisionados como código
      grafana/dashboards/     # JSON dos dashboards
      app/, nginx/            # como na Parte 1 (+ timeout do HikariCP)
  part2-alternative/          # solução alternativa com Zabbix 7.0 LTS (secção 5)
    Vagrantfile               # as mesmas 4 VMs; monitor com Zabbix server, PostgreSQL e frontend
    provision/
      zabbix-agent.sh         # Zabbix agent 2 em todas as VMs (substitui o Node Exporter)
      zabbix-server.sh        # servidor, base de dados e frontend
      zabbix-config.sh/.py    # aplica config/zabbix pela API e valida
      alert-logger.py         # recetor do webhook das notificações
      ...                     # restantes scripts iguais à Parte 2
    config/zabbix/            # templates.yaml, mediatypes.yaml, setup.yaml
```

---

## 3. Parte 1 — Monitorização com Prometheus

Para levantar todo o ambiente da Parte 1:

```powershell
cd CA6/part1
vagrant up
```

As VMs são criadas pela ordem `db → app → proxy → monitor`. O monitor é a última, para que todos os targets já existam quando o Prometheus começa a fazer scrape. No fim do provisionamento, o `monitor.sh` imprime uma tabela com o estado de todos os targets e falha se algum não estiver `up`.

| URL no host | O quê |
|---|---|
| <http://localhost:8080/books> | Bookstore, através do Nginx |
| <http://localhost:9090/classic/targets> | Prometheus: estado dos targets |
| <http://localhost:9090/classic/graph> | Prometheus: consultas PromQL |

> O pacote `prometheus` do Ubuntu só inclui a interface web clássica, servida em `/classic/`. Por isso `http://localhost:9090/targets` dá 404 e é preciso usar `/classic/targets`, `/classic/graph` e `/classic/config`.

### 3.1. Deploy do Bookstore e Serviços de Suporte

A base é a Parte 2 do CA2 (db, app e proxy em VMs separadas, com chaves SSH próprias por VM, credenciais geradas em `secrets/` e serviço systemd com utilizador dedicado), com as seguintes alterações:

1. **Código da aplicação no repositório.** O Bookstore foi copiado do CA1 para `CA6/bookstore/`, porque a instrumentação (secção 3.4) muda o código. A VM `app` monta a pasta `CA6` em `/ca6` e o `app-build.sh` copia o código com `rsync` para o disco da VM antes de compilar. Assim, uma alteração local é testada com `vagrant provision app` sem precisar de push para o GitHub, e as pastas `build/` e `.gradle/` do host não são tocadas.

   ```bash
   rsync -a --delete --exclude build/ --exclude .gradle/ --exclude app/build/ "$SRC_DIR/" "$BUILD_DIR/"
   sed -i 's/\r$//' "$BUILD_DIR/gradlew"     # a working copy pode vir do Windows (CRLF)
   (cd "$BUILD_DIR" && bash gradlew clean bootJar --no-daemon --console=plain)
   ```

2. **Firewall (ufw) em todas as VMs.** Cada VM só aceita o tráfego de que precisa (tabela da secção 2). O ponto principal é a porta 8080 da app, que aceita ligações só do proxy (utilizadores) e do monitor (Prometheus):

   ```bash
   ufw allow from "$PROXY_IP"   to any port 8080 proto tcp comment 'Bookstore from proxy VM'
   ufw allow from "$MONITOR_IP" to any port 8080 proto tcp comment 'Bookstore from monitor VM'
   ```

3. **As métricas não são publicadas pelo proxy.** O Prometheus lê `/actuator/prometheus` diretamente na VM app, pela rede privada. No Nginx, os endpoints de métricas devolvem 403, para não expor detalhes internos (versões, memória, URIs) a quem usa a aplicação:

   ```nginx
   location ~ ^/actuator/(prometheus|metrics) {
       return 403;
   }
   ```

![vagrant up e /books através do proxy](images/p1-vagrant-up-books.png)

![O proxy bloqueia /actuator/prometheus com 403](images/p1-proxy-blocks-metrics.png)

### 3.2. Servidor Prometheus (localização, scrape interval, organização do ficheiro)

**Localização.** O Prometheus corre numa VM dedicada (`monitor`), separada dos sistemas que monitoriza. Assim, uma falha ou sobrecarga da app, da db ou do proxy não afeta a monitorização (que é precisamente o que tem de detetar essa falha), e o consumo de recursos do Prometheus não interfere com as medições das outras VMs. Na Parte 2, o Alertmanager e o Grafana são instalados na mesma VM.

**Instalação.** Foi usado o pacote do Ubuntu 24.04 (Prometheus 2.45 LTS), que já traz o `promtool` e a unidade systemd. O `monitor.sh` é idempotente e trata o `prometheus.yml` como código:

```bash
new=$(mktemp --suffix=.yml)
tr -d '\r' < "$SRC" > "$new"          # o ficheiro pode vir de uma working copy Windows
promtool check config "$new"          # nunca instala uma configuração inválida
if ! cmp -s "$new" "$CONF"; then
  install -o root -g root -m 0644 "$new" "$CONF"
  systemctl restart prometheus        # só reinicia se o ficheiro mudou
fi
```

Depois disso, o script espera pelo `/-/ready` e consulta a API (`/api/v1/targets`) até todos os targets estarem `up`. Se algum ficar `down`, o `vagrant up` falha e mostra o erro do scrape.

**Scrape interval.**

| Job | Intervalo | Justificação |
|---|---|---|
| `prometheus`, `node` | 15 s (global) | As métricas de host (CPU, memória, disco) mudam devagar. 15 s dá boa resolução com pouco armazenamento. |
| `bookstore` | 10 s | Débito, latência e disponibilidade da aplicação mudam depressa. Um intervalo menor deteta mais cedo picos e quedas. |

Com estes intervalos, uma janela `rate(...[1m])` tem pelo menos 4 amostras.

**Organização do ficheiro** ([config/prometheus/prometheus.yml](part1/config/prometheus/prometheus.yml)): um job por tipo de exporter e um grupo de targets por VM, cada um com labels explícitas (secção 3.5).

```yaml
global:
  scrape_interval: 15s
  scrape_timeout: 10s
  evaluation_interval: 15s
  external_labels:
    monitor: ca6

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ['localhost:9090']
        labels: { instance: monitor, tier: monitoring, env: ca6, role: monitor }

  - job_name: node
    static_configs:
      - targets: ['192.168.56.41:9100']
        labels: { instance: db,      tier: infrastructure, env: ca6, role: db }
      # ... app (.42), proxy (.43) e monitor (localhost)

  - job_name: bookstore
    scrape_interval: 10s
    metrics_path: /actuator/prometheus
    static_configs:
      - targets: ['192.168.56.42:8080']
        labels: { instance: app, tier: application, env: ca6, role: app }
```

![Configuração carregada no Prometheus](images/p1-prometheus-config.png)

![Todos os targets UP](images/p1-prometheus-targets.png)

### 3.3. Monitorização de Infraestrutura com Node Exporter

O Node Exporter é instalado em **todas** as VMs, incluindo o próprio monitor, pelo script comum [node-exporter.sh](part1/provision/node-exporter.sh). O Vagrantfile adiciona-o a cada VM com um helper:

```ruby
def node_exporter(node)
  node.vm.provision "node-exporter", type: "shell", path: "provision/node-exporter.sh", env: {
    "MONITOR_IP" => MONITOR_IP,
  }
end
```

O script:

1. instala `prometheus-node-exporter` com `--no-install-recommends`, para não trazer os coletores opcionais (smartmontools, etc.);
2. abre a porta 9100 **só para o IP do monitor**, para que as métricas do sistema não fiquem acessíveis a mais ninguém na rede. A política geral de firewall de cada VM fica no script dessa VM; este só acrescenta a regra do 9100;
3. confirma que o exporter responde com métricas reais (`node_cpu_seconds_total`).

```bash
ufw allow from "$MONITOR_IP" to any port 9100 proto tcp comment 'node_exporter from monitor VM'
```

A partir do monitor o exporter responde, a partir do host a ligação é recusada:

![Node Exporter acessível a partir do monitor](images/p1-node-exporter-from-monitor.png)

![Node Exporter bloqueado a partir do host](images/p1-node-exporter-blocked-from-host.png)

Depois de ativar o ufw no proxy, a aplicação continua acessível pela porta 80:

![/books depois da firewall no proxy](images/p1-books-after-proxy-firewall.png)

### 3.4. Instrumentação da Aplicação com Micrometer

**Dependências.** O Spring Boot Actuator já existia no Bookstore. Faltava o registry do Prometheus, cuja versão vem do BOM do Spring Boot (não é fixada à mão):

```toml
# gradle/libs.versions.toml
micrometer-registry-prometheus = { module = "io.micrometer:micrometer-registry-prometheus" }
```

```groovy
// app/build.gradle
runtimeOnly libs.micrometer.registry.prometheus
```

**Configuração** (`application.properties` do Bookstore):

```properties
management.endpoints.web.exposure.include=health,info,metrics,prometheus
management.metrics.tags.application=bookstore
management.metrics.distribution.percentiles-histogram.http.server.requests=true
```

- `exposure.include` publica o endpoint `/actuator/prometheus`.
- `tags.application` acrescenta a label `application="bookstore"` a todas as métricas da aplicação.
- O histograma de `http.server.requests` gera os buckets `_bucket` necessários para calcular percentis de latência com `histogram_quantile`.

**Métricas automáticas.** Com isto, o Actuator expõe sem código adicional métricas HTTP (`http_server_requests_seconds_*`), JVM (`jvm_memory_*`, `jvm_threads_*`, `jvm_gc_*`), processo (`process_cpu_usage`, `process_start_time_seconds`) e pool de ligações (`hikaricp_connections_*`).

**Métricas de negócio.** Foi criada a classe [BookstoreMetrics](bookstore/app/src/main/java/com/example/bookstore/metrics/BookstoreMetrics.java), que regista:

| Métrica (Prometheus) | Tipo | Significado |
|---|---|---|
| `bookstore_orders_placed_total` | Counter | Encomendas criadas |
| `bookstore_orders_paid_total` | Counter | Encomendas pagas |
| `bookstore_orders_cancelled_total` | Counter | Encomendas canceladas |
| `bookstore_order_processing_seconds_*` | Timer (histograma) | Tempo a criar e gravar uma encomenda |
| `bookstore_catalog_books` | Gauge | Número de livros na base de dados (lido em cada scrape) |

```java
ordersCreated = Counter.builder("bookstore.orders.placed")
        .description("Number of orders created")
        .register(registry);
orderProcessing = Timer.builder("bookstore.order.processing")
        .publishPercentileHistogram()
        .register(registry);
Gauge.builder("bookstore.catalog.books", books, BookRepository::count)
        .register(registry);
```

O `OrderController` usa estes métodos nas operações de criar, pagar e cancelar:

```java
Order saved = metrics.timeOrderProcessing(() -> repo.save(o));
metrics.orderCreated();
```

> **Nota sobre o nome do contador.** O primeiro nome foi `bookstore.orders.created`, mas no Prometheus aparecia como `bookstore_orders_total`. O Micrometer remove o sufixo `_created` porque, no formato OpenMetrics, `_created` é reservado para o timestamp de criação de um contador. Por isso o contador passou a chamar-se `bookstore.orders.placed`.

![Métricas do Bookstore em /actuator/prometheus](images/p1-micrometer-metrics.png)

### 3.5. Organização dos Targets com Labels

Todos os targets têm as mesmas quatro labels, definidas no `prometheus.yml`:

| Label | Valores | Para que serve |
|---|---|---|
| `instance` | `db`, `app`, `proxy`, `monitor` | Nome legível da VM em vez de `IP:porta`. A mesma VM tem o mesmo `instance` em todos os jobs, o que permite cruzar métricas da app com as do host. |
| `tier` | `application`, `infrastructure`, `monitoring` | Distingue serviços aplicacionais de infraestrutura, como pedido no enunciado (`up{tier="application"}`). |
| `env` | `ca6` | Ambiente / grupo de hosts. É a base da variável de grupo dos dashboards da Parte 2. |
| `role` | `db`, `app`, `proxy`, `monitor` | Função da VM na arquitetura. |

A label `job` (`prometheus`, `node`, `bookstore`) é atribuída automaticamente e separa o tipo de exporter.

Exemplos:

- `up`: estado de todos os 6 targets;
- `up{tier="application"}`: só o Bookstore;
- `node_load1{role="db"}`: carga só da VM da base de dados.

![Query up com as labels](images/p1-promql-up.png)

![Query up{tier="application"}](images/p1-promql-up-application.png)

### 3.6. Análise de Métricas com PromQL

As queries foram corridas em `/classic/graph` com tráfego gerado a partir do host (pedidos `GET /books` e `POST /orders` em ciclo durante ~2 minutos):

```powershell
1..600 | % { curl.exe -s localhost:8080/books > $null; curl.exe -s -X POST localhost:8080/orders -H "Content-Type: application/json" -d "{}" > $null; Start-Sleep -Milliseconds 200 }
```

| Área | Métrica | Expressão PromQL | Resultado |
|---|---|---|---|
| CPU | % de CPU usada por VM | `100 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[1m])) * 100` | 3–7% em repouso. Com tráfego, a **app sobe para ~30%** e a db para ~16%. O pedido passa pela app e pela base de dados. |
| CPU | % de CPU do processo Java | `process_cpu_usage{job="bookstore"} * 100` | ~2% em repouso, até **~34%** com tráfego. Acompanha o CPU da VM app. |
| Memória | % de RAM usada por VM | `(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100` | Entre **29% (app)** e **40% (db)**. Nenhuma VM perto do limite. |
| JVM / Aplicação | % do heap ocupado | `sum by (instance) (jvm_memory_used_bytes{area="heap"}) / sum by (instance) (jvm_memory_max_bytes{area="heap"}) * 100` | **6,3%** do heap máximo (`-Xmx768m`). |
| JVM / Aplicação | Débito por endpoint | `sum by (uri) (rate(http_server_requests_seconds_count{job="bookstore"}[1m]))` | `/books` e `/orders` a **~3 pedidos/s**. `/actuator/prometheus` a **0,1/s**, ou seja, um scrape a cada 10 s, o que confirma o `scrape_interval` do job. |
| JVM / Aplicação | Latência p95 | `histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{job="bookstore"}[5m])))` | **0,066 s**: 95% dos pedidos demoram menos de 66 ms. |
| JVM / Aplicação | Encomendas por minuto (negócio) | `rate(bookstore_orders_placed_total[5m]) * 60` | Até **~125 encomendas/min** durante o teste. |
| Disponibilidade | % de tempo UP | `avg_over_time(up[10m]) * 100` | **100%** nos 6 targets. |
| Disponibilidade | Tempo desde o arranque da app | `time() - process_start_time_seconds{job="bookstore"}` | 3786 s: a app não reiniciou durante o teste. |

**Análise.**

- O aumento do CPU aparece primeiro na VM app e depois na db. É coerente com o caminho de cada pedido (proxy → app → db).
- O proxy e o monitor quase não variam, por isso o Nginx não é o ponto de estrangulamento.
- O heap baixo e a latência p95 de 66 ms mostram que a aplicação tem folga para esta carga.
- O limite mais próximo é o CPU da VM app, que tem só 1 vCPU (ver secção 3.8).

CPU por VM:

![CPU por VM](images/p1-promql-cpu-node.png)

Memória por VM:

![Memória por VM](images/p1-promql-memory-node.png)

Heap da JVM:

![Heap da JVM](images/p1-promql-jvm-heap.png)

Débito por endpoint:

![Débito por endpoint](images/p1-promql-throughput.png)

Encomendas por minuto:

![Encomendas por minuto](images/p1-promql-orders-per-minute.png)

Disponibilidade:

![Disponibilidade](images/p1-promql-availability.png)

### 3.7. Deteção de Indisponibilidade (antes / durante / após a falha)

Para simular a falha da aplicação, o serviço do Bookstore foi parado e voltou a ser arrancado na VM app:

```bash
vagrant ssh app
sudo systemctl stop bookstore      # falha
sudo systemctl start bookstore     # recuperação
```

**Antes:** os 6 targets estão `UP`.

![Antes da falha: bookstore UP](images/p1-failure-1-before-up.png)

**Durante:** o target `bookstore` passa a `DOWN` com o erro `connection refused`, porque já nada escuta na porta 8080. O target `node` da mesma VM (`instance="app"`) continua `UP`. Isto mostra a vantagem de ter métricas de infraestrutura e de aplicação separadas: a VM está viva e quem falhou foi o processo da aplicação.

![Durante a falha: bookstore DOWN, node da app UP](images/p1-failure-2-during-down.png)

**Depois:** o serviço volta a arrancar e o target regressa a `UP` no scrape seguinte.

![Depois da falha: bookstore UP outra vez](images/p1-failure-3-after-up.png)

Gráfico de `up{job="bookstore"}` nos últimos 15 minutos:

![up{job="bookstore"}: 1 → 0 → 1](images/p1-failure-4-up-graph.png)

Linha temporal, retirada do Prometheus (relógio da VM monitor):

| Hora | Evento |
|---|---|
| até 16:32:42 | `up{job="bookstore"} = 1` |
| 16:32:42 | Primeiro scrape falhado: `up = 0` (`connection refused`) |
| ~16:34:50 | `systemctl start bookstore`: a JVM arranca |
| 16:36:22 | Primeiro scrape com sucesso: `up = 1` |

A indisponibilidade durou cerca de **3 min 40 s**, dos quais ~90 s são o arranque do Spring Boot numa VM com 1 vCPU. A falha foi detetada no primeiro scrape depois da paragem, ou seja, em no máximo 10 s (o `scrape_interval` do job `bookstore`).

### 3.8. Problemas Encontrados e Soluções

| Problema | Causa | Solução |
|---|---|---|
| `vagrant up` dava *Timed out while waiting for the machine to boot* na VM app, parada em "Loading essential drivers" | Com o Hyper-V ativo no Windows (Docker/WSL), o VirtualBox corre em modo NEM (o `VBox.log` mostra "VT-x is not available") e VMs com vários vCPUs bloqueiam no arranque | `vb.cpus = 1` na VM app (comentado no Vagrantfile) |
| O health check do Node Exporter falhava com o exporter a funcionar | Com `set -o pipefail`, o `grep -q` fecha o pipe logo na primeira linha encontrada e o `curl` termina com erro 23 (*write error*) | `grep ... >/dev/null` em vez de `grep -q`, que lê a resposta toda |
| `http://localhost:9090/targets` dava 404 | O pacote do Ubuntu só traz a interface clássica | Usar `/classic/targets`, `/classic/graph` e `/classic/config` |
| O contador `bookstore_orders_created_total` aparecia como `bookstore_orders_total` | O Micrometer remove o sufixo `_created`, reservado no OpenMetrics | Contador renomeado para `bookstore.orders.placed` |
| Conflito de IPs com o CA5 | O CA5 usa `192.168.56.2x` | CA6 em `192.168.56.4x` |

---

## 4. Parte 2 — Alerting e Dashboards

A Parte 2 estende a plataforma da Parte 1 numa solução completa de observabilidade: métricas reutilizáveis (recording rules), geração automática de alertas (alerting rules), gestão de alertas (Alertmanager) e dashboards interativos (Grafana). Fica em `CA6/part2`, com as mesmas 4 VMs e os mesmos IPs da Parte 1. Por isso as duas partes não podem estar ligadas ao mesmo tempo.

```powershell
cd CA6\part1
vagrant halt
cd ..\part2
vagrant up
```

| URL no host | O quê |
|---|---|
| <http://localhost:8080/books> | Bookstore, através do Nginx |
| <http://localhost:9090/classic/targets> | Prometheus: targets, regras (`/classic/rules`) e alertas (`/classic/alerts`) |
| <http://localhost:9093/api/v2/alerts> | Alertmanager (API; ver secção 4.4) |
| <http://localhost:3000> | Grafana (utilizador `admin`, password gerada em `part2/secrets/grafana_admin_password`) |

```text
                         host (Windows)
   localhost:8080 ──► proxy  192.168.56.43  (Nginx, node_exporter)            group=edge
                        │
                        ▼
                      app    192.168.56.42  (Bookstore :8080, node_exporter)  group=backend
                        │ JDBC
                        ▼
                      db     192.168.56.41  (H2 :9092, node_exporter)         group=data

   localhost:9090 ─┐
   localhost:9093 ─┼► monitor 192.168.56.44                                   group=observability
   localhost:3000 ─┘    Prometheus :9090 ── recording rules + alerting rules
                           │ alertas
                           ▼
                        Alertmanager :9093 ── route por severity ──► webhook alert-logger :5001
                        Grafana :3000 ── data sources Prometheus e Alertmanager, dashboard provisionado
```

**O que muda em relação à Parte 1:**

| Ficheiro | Alteração |
|---|---|
| [Vagrantfile](part2/Vagrantfile) | VMs `cogsi-ca6-p2-*`; monitor com 2 GB; portas 9093 (Alertmanager) e 3000 (Grafana) no host; password do Grafana gerada em `secrets/` (não versionada) |
| [config/prometheus/prometheus.yml](part2/config/prometheus/prometheus.yml) | label `group` em todos os targets, `rule_files`, `alerting` e jobs `alertmanager` e `grafana` |
| [config/prometheus/rules/](part2/config/prometheus/rules) | `recording.yml`, `alerts.yml` e testes unitários em `tests/alerts_test.yml` |
| [config/alertmanager/alertmanager.yml](part2/config/alertmanager/alertmanager.yml) | routing por severidade, grouping e inibição |
| [config/grafana/](part2/config/grafana) | data sources, provider de dashboards e o JSON do dashboard |
| [provision/monitor.sh](part2/provision/monitor.sh) | instala e valida Prometheus, Alertmanager, `alert-logger` e Grafana |
| [provision/alert-logger.py](part2/provision/alert-logger.py) | recetor webhook que regista as notificações do Alertmanager |
| [config/app/application.properties](part2/config/app/application.properties) | `spring.datasource.hikari.connection-timeout=5000` |
| [scripts/load.sh](part2/scripts/load.sh) | gerador de tráfego (corre na VM proxy) |

**Label `group`.** Na Parte 1 todos os targets tinham `env: ca6`, por isso uma variável de "ambiente" no Grafana teria um único valor e não permitiria drill-down. O `group` agrupa os targets por camada da arquitetura (`edge` = proxy, `backend` = app, `data` = db, `observability` = monitor). Isto cria um nível intermédio real entre o serviço (`job`) e a instância (`instance`).

**Provisionamento como código.** O [monitor.sh](part2/provision/monitor.sh) continua idempotente e nunca instala uma configuração inválida:

```bash
promtool check rules "$rules_tmp"/*.yml      # regras
promtool check config "$new"                 # prometheus.yml (inclui as regras referidas)
amtool check-config "$new"                   # alertmanager.yml
python3 -m json.tool "$f" >/dev/null         # JSON dos dashboards
```

Cada componente só é instalado quando a sua configuração já existe no repositório (`HAS_RULES`, `HAS_AM`, `HAS_GF`). Por isso o mesmo script funcionou em cada branch da Parte 2 (regras → Alertmanager → Grafana). No fim, o script imprime as regras carregadas, os Alertmanagers ligados ao Prometheus, os dashboards provisionados e o estado de todos os targets.

**Timeout da base de dados.** O `connection-timeout` do HikariCP passou de 30 s (valor por defeito) para 5 s. Com 30 s, cada pedido ficava meio minuto pendurado antes de responder 500 quando a base de dados falha. Com 5 s, a falha torna-se visível para a monitorização (erros 5xx, latência, pool de ligações) quase de imediato (secção 4.8).

**Tráfego.** Os painéis e alertas da aplicação excluem os pedidos a `/actuator/*` (os scrapes do Prometheus), por isso precisam de tráfego real. O [load.sh](part2/scripts/load.sh) corre na VM proxy, faz `GET /books`, `GET /orders` e `POST /orders` através do Nginx e imprime uma linha, com a hora, sempre que o código HTTP de `GET /books` muda:

```powershell
vagrant ssh proxy -c "bash /vagrant/scripts/load.sh 1800"
```

### 4.1. Recording Rules (agregação e rate)

Ficheiro [recording.yml](part2/config/prometheus/rules/recording.yml), carregado através de `rule_files: [/etc/prometheus/rules/*.yml]`. Os nomes seguem a convenção `nível:métrica:operação` recomendada pelo Prometheus.

| Regra | Tipo | Usada por |
|---|---|---|
| `instance:node_cpu_utilisation:ratio` | **rate** + agregação (`avg by`) | alerta `HighCpuUsage`, painel de CPU |
| `instance:node_memory_utilisation:ratio` | rácio | alerta `HighMemoryUsage`, painel de memória |
| `instance:node_filesystem_utilisation:ratio` | rácio | alerta `DiskAlmostFull`, painel de disco |
| `job:up:avg`, `group:up:avg` | **agregação** (`avg by`) | painéis de disponibilidade por serviço e por grupo |
| `instance:http_requests:rate1m` | **rate** + `sum by` | painel de débito, alerta `HighHttpErrorRate` |
| `instance:http_requests_5xx:rate1m` | **rate** | rácio de erros |
| `instance:http_requests_errors:ratio1m` | rácio entre duas recording rules | alerta `HighHttpErrorRate`, painel de erros |
| `instance:http_request_duration_seconds:p95_5m` | rate + `histogram_quantile` | alerta `HighRequestLatency`, painel de latência |
| `instance:jvm_heap_utilisation:ratio` | **agregação** (`sum by`) | alerta `JvmHeapHigh`, painel do heap |
| `instance:bookstore_orders_placed:rate5m` | **rate** (métrica de negócio) | painel de encomendas |

Exemplo de cada tipo:

```yaml
# AGREGAÇÃO: disponibilidade (0..1) por serviço e por grupo de hosts
- record: job:up:avg
  expr: avg by (job, env) (up)
- record: group:up:avg
  expr: avg by (group, env) (up)

# RATE: débito HTTP (req/s), sem os scrapes do Prometheus a /actuator/*
- record: instance:http_requests:rate1m
  expr: sum by (job, instance, env, group) (rate(http_server_requests_seconds_count{job="bookstore", uri!~"/actuator.*"}[1m]))
```

**Decisões:**
- **Labels preservadas.** Todas as regras mantêm `job`, `instance`, `env` e `group` no `by (...)`. Assim, os alertas herdam estas labels (usadas no routing do Alertmanager) e os painéis podem filtrar pelas variáveis do Grafana.
- **Série de erros sempre presente.** A série com `status=~"5.."` só existe depois do primeiro erro. Sem tratamento, o rácio de erros não teria dados em vez de 0%. O `or ... * 0` em `instance:http_requests_5xx:rate1m` devolve 0 enquanto não houve erros.
- **Porquê recording rules.** O dashboard (refresh de 10 s, cerca de 20 painéis) e os alertas (avaliados a cada 15 s) reutilizam séries já calculadas, em vez de reavaliarem `rate()` e `histogram_quantile()` sobre os dados brutos. Também garante que o painel e o alerta medem exatamente a mesma coisa.

![Recording rules de infraestrutura carregadas e avaliadas](images/p2-recording-rules-infra.png)

![Recording rules da aplicação carregadas e avaliadas](images/p2-recording-rules-app.png)

### 4.2. Alerting Rules (indisponibilidade, recursos, comportamento da aplicação)

Ficheiro [alerts.yml](part2/config/prometheus/rules/alerts.yml). Duas severidades: **critical** (serviço afetado, agir já) e **warning** (degradação, agir em breve).

| Alerta | Categoria | Condição | Severity | `for` | Justificação |
|---|---|---|---|---|---|
| `BookstoreDown` | indisponibilidade | `up{job="bookstore"} == 0` | critical | 1m | 6 scrapes falhados (10 s); evita alarmes por um scrape perdido |
| `HostDown` | indisponibilidade | `up{job="node"} == 0` | critical | 2m | VM inteira em baixo; tolera um reboot rápido |
| `ObservabilityComponentDown` | indisponibilidade | `up{tier="monitoring"} == 0` | warning | 2m | não afeta os utilizadores, mas reduz a visibilidade |
| `HighCpuUsage` | recursos | CPU > 80% | warning | 2m | picos curtos de CPU são normais (GC, arranque) |
| `HighMemoryUsage` | recursos | memória > 90% | warning | 5m | a memória varia devagar |
| `DiskAlmostFull` | recursos | disco / > 85% | warning | 10m | tendência lenta, sem urgência |
| `HighHttpErrorRate` | aplicação | 5xx > 5% **e** tráfego > 0,1 req/s | critical | 1m | utilizadores a receber erros; a condição de tráfego evita que um erro isolado dispare o alerta |
| `HighRequestLatency` | aplicação | p95 > 500 ms | warning | 2m | ~7× a baseline de 66 ms medida na Parte 1 (secção 3.6) |
| `JvmHeapHigh` | aplicação | heap > 90% | warning | 5m | antecipa um `OutOfMemoryError` |

Cada alerta tem `severity`, `for` e as anotações `summary` e `description`, com os valores e labels do alerta:

```yaml
- alert: HighHttpErrorRate
  expr: instance:http_requests_errors:ratio1m > 0.05 and instance:http_requests:rate1m > 0.1
  for: 1m
  labels:
    severity: critical
  annotations:
    summary: "Taxa de erros 5xx elevada no Bookstore ({{ $labels.instance }})"
    description: "{{ $value | humanizePercentage }} dos pedidos HTTP estão a falhar com 5xx (limite: 5%)."
```

**Testes unitários.** O [alerts_test.yml](part2/config/prometheus/rules/tests/alerts_test.yml) simula séries temporais e verifica com `promtool test rules` dois comportamentos:
- o `BookstoreDown` ainda não dispara durante o `for` e dispara depois, com as labels e anotações esperadas;
- 50% de respostas 500 fazem disparar o `HighHttpErrorRate` com a descrição "50% dos pedidos…".

A pasta `tests/` não é carregada pelo Prometheus, porque o `monitor.sh` só copia `rules/*.yml`.

```powershell
vagrant ssh monitor -c "cd /vagrant/config/prometheus/rules/tests && promtool test rules alerts_test.yml"
```

Estado normal, com as 9 regras carregadas e todas inativas:

![Alertas carregados, todos inativos](images/p2-alert-rules-inactive.png)

### 4.3. Demonstração dos Alertas (normal → firing → resolved)

Foram provocados três cenários. O estado **normal** de todos é a imagem anterior (9 alertas *Inactive*). As notificações enviadas pelo Alertmanager em cada cenário estão no log do webhook (secção 4.4).

#### Cenário A — indisponibilidade da aplicação (`BookstoreDown`, critical)

```powershell
vagrant ssh app -c "sudo systemctl stop bookstore"
vagrant ssh app -c "sudo systemctl start bookstore"
```

**Ativação.** No scrape seguinte à paragem, o alerta fica *Pending* (16:02:25). Passa a *Firing* depois do `for: 1m`. A notificação chega ao recetor `critical` às 16:03:35.

![BookstoreDown pending](images/p2-alertA-1-pending.png)

![BookstoreDown firing](images/p2-alertA-2-firing.png)

**Resolução.** Depois do `systemctl start` o Bookstore volta a responder ao Prometheus e o alerta regressa a *Inactive*. A notificação `resolved` chega às 16:04:35.

![BookstoreDown resolvido](images/p2-alertA-3-resolved.png)

#### Cenário B — utilização elevada de recursos (`HighCpuUsage`, warning)

A VM app tem 1 vCPU, por isso um único worker do `stress-ng` leva o CPU a ~100%:

```powershell
vagrant ssh app -c "sudo apt-get install -y -qq stress-ng"
vagrant ssh app -c "stress-ng --cpu 1 --timeout 360s"
```

**Normal:**

![HighCpuUsage inativo](images/p2-alertB-1-normal.png)

**Ativação.** O CPU passa os 80% e o alerta fica *Pending* às 16:07:16 (valor 84,5%). Passa a *Firing* depois do `for: 2m` (valor 100%). A notificação chega ao recetor `warning` às 16:10:16.

![HighCpuUsage pending](images/p2-alertB-2-pending.png)

![HighCpuUsage firing](images/p2-alertB-3-firing.png)

**Resolução.** Quando o `stress-ng` termina, o CPU desce e o alerta volta a *Inactive*. A notificação `resolved` só chega às 16:20:16, porque na rota `warning` as atualizações de um grupo são enviadas no máximo a cada `group_interval: 5m`.

![HighCpuUsage resolvido](images/p2-alertB-4-resolved.png)

#### Cenário C — VM desligada (grouping de alertas)

```powershell
vagrant halt app
vagrant up app
```

Com a VM app desligada falham dois targets ao mesmo tempo (`bookstore` e `node` da instância `app`). Os dois alertas ficam *Pending* às 16:13:55. O `BookstoreDown` passa a *Firing* ao fim de 1 minuto e o `HostDown` ao fim de 2.

![BookstoreDown e HostDown pending](images/p2-alertC-1-pending.png)

![BookstoreDown e HostDown firing](images/p2-alertC-2-firing.png)

![BookstoreDown e HostDown resolvidos](images/p2-alertC-3-resolved.png)

O log do webhook (secção 4.4) mostra o efeito do grouping por `group` e `severity`:
- às 16:15:05 sai uma notificação com o `BookstoreDown` (`alerts=1`);
- às 16:16:05, quando o `HostDown` também dispara, a notificação seguinte do **mesmo grupo** (`group=backend`, `severity=critical`) já leva os dois alertas (`alerts=2`), e não duas notificações separadas.

Depois do `vagrant up app` os dois resolvem: o `HostDown` às 16:18:05 e o grupo inteiro às 16:19:05.

| Cenário | Alerta | Pending | Notificação firing | Notificação resolved |
|---|---|---|---|---|
| A | `BookstoreDown` (critical) | 16:02:25 | 16:03:35 | 16:04:35 |
| B | `HighCpuUsage` (warning) | 16:07:16 | 16:10:16 | 16:20:16 |
| C | `BookstoreDown` + `HostDown` (critical) | 16:13:55 | 16:15:05 / 16:16:05 (`alerts=2`) | 16:19:05 |

### 4.4. Alertmanager (routing, grouping, severidades)

O Alertmanager corre na VM monitor (pacote `prometheus-alertmanager` do Ubuntu 24.04). O Prometheus envia-lhe os alertas (secção `alerting` do `prometheus.yml`):

![Alertmanager ligado ao Prometheus](images/p2-prometheus-alertmanagers.png)

Configuração em [alertmanager.yml](part2/config/alertmanager/alertmanager.yml):

```yaml
route:
  receiver: default
  group_by: ['group', 'severity']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers: ['severity="critical"']
      receiver: critical
      group_wait: 10s
      group_interval: 1m
      repeat_interval: 30m
    - matchers: ['severity="warning"']
      receiver: warning
      group_wait: 1m
      group_interval: 5m
      repeat_interval: 4h

inhibit_rules:
  - source_matchers: ['severity="critical"']
    target_matchers: ['severity="warning"']
    equal: ['instance']
```

| Política | Configuração | Justificação |
|---|---|---|
| **Routing por severidade** | rota `critical`: `group_wait` 10 s, repete a cada 30 min. Rota `warning`: `group_wait` 1 min, repete a cada 4 h | um problema que afeta utilizadores exige reação imediata e lembretes frequentes; uma degradação pode esperar e ser agrupada |
| **Grouping** | `group_by: [group, severity]` | alertas da mesma camada com a mesma gravidade chegam numa só notificação (cenário C), o que evita uma tempestade de notificações quando uma VM cai |
| **Inibição** | um critical suprime os warnings da mesma `instance` | enquanto há um critical numa instância, os warnings dessa instância são consequência e não informação nova (secção 4.8) |
| **Recetores** | `critical` e `warning`: webhook para `http://127.0.0.1:5001/<recetor>`, com `send_resolved: true` | o enunciado não exige entrega real (e-mail, Slack); o webhook mostra o resultado do processamento sem depender de serviços externos |

A árvore de routing e o encaminhamento de cada severidade, verificados com o `amtool`:

![Árvore de routing e teste das rotas com amtool](images/p2-alertmanager-routes.png)

**Processamento dos alertas.** O [alert-logger.py](part2/provision/alert-logger.py) é um recetor webhook mínimo, instalado como serviço systemd (`alert-logger`). Escreve no journal uma linha por notificação: o recetor (rota usada), o estado (`firing`/`resolved`), as labels do grupo e os alertas incluídos. O log dos cenários da secção 4.3 mostra:
- **Routing:** os critical (`BookstoreDown`, `HostDown`) vão para `receiver=critical` e o warning (`HighCpuUsage`) para `receiver=warning`.
- **Grouping:** às 16:16:05 o `BookstoreDown` e o `HostDown` seguem na mesma notificação (`alerts=2`).
- **Resolução:** todas as notificações têm a mensagem `resolved` correspondente.

```powershell
vagrant ssh monitor -c "journalctl -u alert-logger -f"
```

![Notificações recebidas pelo webhook nos cenários A, B e C](images/p2-alertmanager-webhook-log.png)

**Visualização.** O pacote do Ubuntu não inclui a interface web do Alertmanager (a página `localhost:9093` só mostra um aviso, ver secção 4.9). A visualização foi feita de duas formas:
- pelo **Grafana**, através da data source *Alertmanager* provisionada (*Alerting → Active notifications*, que mostra os grupos e os alertas suprimidos; exemplo na secção 4.8);
- pelo **`amtool`** (`amtool alert query`, `amtool config routes`).

### 4.5. Dashboard Grafana

O Grafana é instalado na VM monitor a partir do repositório oficial (`apt.grafana.com`), porque não existe no arquivo do Ubuntu. Toda a configuração é provisionada a partir de ficheiros do repositório. Não há passos manuais na interface.

| Ficheiro | Destino na VM | Conteúdo |
|---|---|---|
| [datasources.yml](part2/config/grafana/provisioning/datasources/datasources.yml) | `/etc/grafana/provisioning/datasources/` | data sources *Prometheus* (por defeito) e *Alertmanager*, com `uid` fixos para o JSON do dashboard as poder referir em qualquer instalação |
| [dashboards.yml](part2/config/grafana/provisioning/dashboards/dashboards.yml) | `/etc/grafana/provisioning/dashboards/` | provider que carrega os JSON de `/var/lib/grafana/dashboards` para a pasta *CA6* |
| [bookstore-ops.json](part2/config/grafana/dashboards/bookstore-ops.json) | `/var/lib/grafana/dashboards/` | dashboard *Bookstore — Operational Overview* |

O dashboard está organizado em quatro linhas, do geral para o detalhe:

| Linha | Painéis | Pergunta a que responde |
|---|---|---|
| **Visão geral** | Disponibilidade por serviço · Disponibilidade por grupo · Targets DOWN · Alertas critical · Alertas warning · Estado dos targets ao longo do tempo · Alertas ativos | "Há algum problema? Onde?" |
| **Aplicação (RED)** | Débito de pedidos · Taxa de erros 5xx · Latência p95 · Pedidos por código de estado · Encomendas criadas por minuto · Tempo de criação de encomenda p95 · Livros no catálogo | "Os utilizadores estão a ser bem servidos?" |
| **Infraestrutura (USE)** | CPU · Memória · Disco · Tráfego de rede, por VM | "Algum recurso está a esgotar-se?" |
| **JVM e base de dados** | Heap · Pool de ligações HikariCP · Tempo em GC · Threads | "Porquê?" (troubleshooting) |

**Visão geral.** A timeline de estado dos targets mostra os incidentes da secção 4.3:
- o cenário C (`bookstore / app` e `node / app` em baixo entre as 16:14:00 e as 16:18:15, 4 min 15 s);
- o Grafana em baixo durante a sua própria instalação (16:26–16:31).

As linhas verticais tracejadas são anotações automáticas com os alertas firing (série `ALERTS`).

![Dashboard: visão geral](images/p2-grafana-overview.png)

**Aplicação (RED):** débito, erros e latência do Bookstore, mais as métricas de negócio Micrometer da Parte 1 (encomendas, tempo de criação, livros no catálogo):

![Dashboard: aplicação (RED)](images/p2-grafana-red.png)

**Infraestrutura (USE).** No painel de CPU vêem-se:
- o cenário B (app a 100% entre as 16:08 e as 16:12);
- o pico do monitor durante a instalação do Grafana (16:27–16:33).

As linhas tracejadas são os limites dos alertas (80% e 95%):

![Dashboard: infraestrutura (USE)](images/p2-grafana-use.png)

**JVM e base de dados:**

![Dashboard: JVM e base de dados](images/p2-grafana-jvm.png)

### 4.6. Template Variables e Drill-down (job, group/environment, instance)

O dashboard tem três variáveis encadeadas, todas *multi-value* e com a opção *All*:

| Variável | Query | Nível |
|---|---|---|
| `group` (Grupo / ambiente) | `label_values(up, group)` | ambiente / camada da arquitetura |
| `job` (Serviço) | `label_values(up{group=~"$group"}, job)` | serviço |
| `instance` (Instância) | `label_values(up{group=~"$group", job=~"$job"}, instance)` | instância (VM) |

O encadeamento faz com que cada lista só mostre valores que existem para a seleção anterior. Por exemplo, com `group=data`, a lista de instâncias só tem `db`. Os painéis usam as variáveis como filtro (`{group=~"$group", instance=~"$instance"}`). Como o `instance` é o nome da VM em todos os jobs, escolher `instance=app` mostra lado a lado as métricas do host (Node Exporter) e da aplicação (Actuator) da mesma VM.

**Drill-down.** Além dos dropdowns, a navegação faz-se com *data links* que alteram as variáveis:

| Nível | Origem | Destino |
|---|---|---|
| Serviço | clique num serviço em "Disponibilidade por serviço" | `?var-job=<job>` |
| Ambiente | clique num grupo em "Disponibilidade por grupo" | `?var-group=<group>` |
| Instância | clique numa linha da timeline ou numa série de CPU, memória ou disco | `?var-group=<group>&var-instance=<vm>` |

O link *Limpar filtros*, no topo do dashboard, volta à visão geral. Os links mantêm o intervalo de tempo (`${__url_time_range}`), por isso o drill-down não perde o momento do incidente.

### 4.7. Justificação do Design do Dashboard

- **Hierarquia de informação (top-down).** Visão geral → serviço (RED) → recursos (USE) → detalhe (JVM/BD). É o princípio *overview first, zoom and filter, details on demand*. A primeira linha responde em segundos a "há um problema e onde?". As seguintes respondem ao "porquê", pela ordem em que uma investigação as consulta.
- **Seleção de métricas:**
  - os golden signals / método RED (débito, erros, latência) para o serviço, porque é o que o utilizador sente;
  - o método USE (utilização de CPU, memória, disco, rede) para as VMs, porque é a causa provável de muitos problemas;
  - as métricas de negócio (encomendas, catálogo), para o impacto funcional;
  - o pool de ligações e a JVM, para o diagnóstico.
- **Escolha das visualizações:**
  - *stat* com cor de fundo para o estado atual, legível à distância;
  - *state timeline* para a disponibilidade, porque mostra quando começou e acabou cada falha;
  - *time series* para tendências;
  - *bar gauge* para o disco, um valor instantâneo comparável entre VMs;
  - *tabela* para os alertas ativos.
- **Coerência com os alertas.** Os limites desenhados nos painéis (linhas tracejadas) são os mesmos dos alertas, e painéis e alertas usam as mesmas recording rules. O que o painel mostra acima da linha é exatamente o que dispara o alerta.
- **Consistência.** Títulos em português no formato "<o quê> por <dimensão>", uma descrição em todos os painéis (ícone ⓘ) com a métrica usada, e unidades explícitas (%, req/s, s, B/s).
- **Contexto temporal.** As anotações com os alertas firing aparecem em todos os gráficos, o que permite correlacionar visualmente um alerta com a variação das métricas.

### 4.8. Experiência de Falha Controlada

**Cenário:** o servidor H2 da VM db foi parado com tráfego a correr. É uma falha difícil de detetar com a monitorização da Parte 1, porque **nenhum target fica DOWN**: a VM db continua viva (o Node Exporter responde) e o Bookstore continua a responder ao Prometheus. Só o comportamento da aplicação denuncia o problema.

```powershell
vagrant ssh proxy -c "bash /vagrant/scripts/load.sh 1800"     # tráfego (janela 1)
vagrant ssh monitor -c "journalctl -u alert-logger -f"        # notificações (janela 2)
vagrant ssh db -c "sudo systemctl stop h2"                    # falha (janela 3)
```

#### 1. Deteção através dos dados de monitorização

O gerador de tráfego passa a receber erros às 16:43:40:

![load.sh: GET /books passa a HTTP 500](images/p2-fail-1-load-500.png)

No dashboard, a taxa de erros 5xx salta de 0% para 100%, muito acima do limite de 5% (linha tracejada). A disponibilidade continua a 100% porque todos os targets estão UP: o `up` não vê esta falha.

![Taxa de erros 5xx a 100%](images/p2-fail-2-error-rate.png)

#### 2. Geração do alerta

Às 16:44:02 o `HighHttpErrorRate` (critical) fica *Pending* e passa a *Firing* um minuto depois (valor 1 = 100% de erros). Como cada pedido demora agora até ao timeout do HikariCP (5 s), a latência p95 sobe. O `HighRequestLatency` (warning) fica *Pending* às 16:45:47 (0,53 s).

![HighHttpErrorRate firing e HighRequestLatency pending](images/p2-fail-3-alerts.png)

#### 3. Processamento no Alertmanager

- **Routing.** O `HighHttpErrorRate` (critical) segue a rota `critical` e é notificado às 16:45:12, cerca de 10 s depois de ficar firing (`group_wait: 10s`). É a primeira linha `HighHttpErrorRate@app(firing)` do log abaixo.
- **Inibição.** O `HighRequestLatency` (warning) dispara a seguir, mas o Alertmanager **suprime-o**, porque há um critical na mesma `instance=app`. No Grafana (*Alerting → Active notifications*, data source *Alertmanager*) o alerta aparece como *Suppressed* no grupo `group=backend`, `severity=warning`. A descrição mostra o p95 a 4,999 s, ou seja, o timeout de 5 s do HikariCP.

![HighRequestLatency suprimido pela inibição](images/p2-fail-4-suppressed.png)

#### 4. Investigação no dashboard

1. **Que erros são?** O painel "Pedidos por código de estado" mostra os `200` a caírem para 0 e os `500` a aparecerem (até 4,68 req/s). São erros do servidor, não pedidos inválidos (4xx).

   ![Pedidos por código: 200 → 500](images/p2-fail-5-status-codes.png)

2. **Onde, dentro da aplicação?** Na linha "JVM e base de dados", o pool HikariCP passa de 10 ligações *idle* para 0, sem ligações *active* e com 1 pedido *pending*. A aplicação não consegue obter ligações à base de dados. O heap, o GC e as threads mantêm-se normais, por isso o problema não está na JVM.

   ![Pool HikariCP sem ligações, JVM normal](images/p2-fail-6-hikari.png)

3. **A VM da base de dados está bem?** Com drill-down para `group=data`, a VM db aparece UP e com CPU e memória normais. A máquina está saudável, por isso o problema é o serviço de base de dados que corre nela.

4. **Confirmação.** `vagrant ssh db -c "systemctl status h2 --no-pager"` mostra o serviço `inactive (dead)`.

A cadeia de raciocínio foi: *erros 500 → pool de ligações à BD bloqueado → VM db saudável → serviço H2 parado*. O dashboard levou do sintoma à causa sem consultar logs da aplicação.

#### 5. Verificação da recuperação

```powershell
vagrant ssh db -c "sudo systemctl start h2"
```

O HikariCP volta a ligar-se sozinho e os pedidos voltam a responder 200 (16:52:58):

![load.sh: GET /books volta a HTTP 200](images/p2-fail-7-load-200.png)

O `HighHttpErrorRate` resolve e a notificação `resolved` chega às 16:54:12. O log do webhook mostra também:
- às 16:29:10, um exemplo de grouping de warnings: `ObservabilityComponentDown` e `HighCpuUsage` do monitor, durante a instalação do Grafana, numa única notificação do grupo `observability`;
- às 16:53:47, o `HighRequestLatency`.

![Notificações da experiência de falha](images/p2-fail-8-webhook-log.png)

O `HighRequestLatency` é notificado às 16:53:47, já depois da recuperação. Enquanto o critical esteve ativo, o warning estava inibido. Quando o critical deixou de estar firing, a inibição terminou. Mas a latência p95 é calculada sobre uma janela de 5 minutos (`p95_5m`), que ainda continha os pedidos lentos do período de falha, e por isso o warning ainda estava ativo e foi entregue. Resolve-se sozinho quando a janela deixa de conter esses pedidos. É uma consequência esperada de usar uma janela de 5 minutos, que torna o percentil estável mas atrasa a recuperação do alerta.

**Linha temporal:**

| Hora | Evento | Fase |
|---|---|---|
| 16:43:40 | primeiro `HTTP 500` no `load.sh` | 1 — deteção |
| 16:44:02 | `HighHttpErrorRate` *Pending* | 2 — alerta |
| ~16:45:02 | `HighHttpErrorRate` *Firing* | 2 — alerta |
| 16:45:12 | notificação `receiver=critical status=firing` | 3 — Alertmanager |
| 16:45:47 | `HighRequestLatency` *Pending* (depois *Firing*, mas inibido) | 3 — Alertmanager |
| 16:52:58 | primeiro `HTTP 200` depois do `systemctl start h2` | 5 — recuperação |
| 16:53:47 | `HighRequestLatency` entregue (fim da inibição) | 5 — recuperação |
| 16:54:12 | notificação `receiver=critical status=resolved` | 5 — recuperação |

Da primeira falha à notificação passaram **1 min 32 s**: cerca de 20 s até à primeira avaliação com erros, o `for: 1m` e o `group_wait` de 10 s.

**Conclusões:**
- Com a monitorização da Parte 1 (`up == 0`) esta falha passaria despercebida. São os alertas sobre o comportamento da aplicação (erros e latência) que a detetam.
- O dashboard, através do pool de ligações e do drill-down para a VM db, leva à causa.
- A inibição evitou uma notificação redundante (latência) enquanto o problema principal (erros) estava a ser tratado.

### 4.9. Problemas Encontrados e Soluções

| Problema | Causa | Solução |
|---|---|---|
| `http://localhost:9093` só mostra um aviso, sem interface | O pacote `prometheus-alertmanager` do Ubuntu não inclui a interface web (apenas a API e o `amtool`) | Visualização pelo Grafana (data source *Alertmanager*: *Active notifications*) e pelo `amtool`. O processamento (routing, grouping, inibição) não é afetado |
| O dashboard não aparecia no Grafana, nem a pasta *CA6* | O `dashboards.yml` (provider) estava em `config/grafana/dashboards/` e o ficheiro em `config/grafana/provisioning/dashboards/` estava vazio. O log do Grafana mostrava `starting to provision dashboards` seguido de `finished` sem carregar nada | Ficheiro movido para `config/grafana/provisioning/dashboards/` e `vagrant provision monitor --provision-with monitor` |

![Página do Alertmanager sem interface web](images/p2-alertmanager-no-ui.png)

---

## 5. Alternativa de Observabilidade

Esta secção propõe, analisa e **implementa** uma solução de observabilidade sem Prometheus, Alertmanager nem Grafana, capaz de cumprir os mesmos requisitos do CA6. A implementação está na pasta `CA6/part2-alternative` e segue a mesma abordagem *as-code* da Parte 2: as VMs, os agentes, o servidor e toda a configuração de monitorização (templates, alertas, routing e dashboard) são criados pelo `vagrant up`, sem passos manuais na interface.

- **5.1:** comparação com Prometheus e Grafana
- **5.2:** arquitetura da solução alternativa
- **5.3:** implementação (tutorial)
- **5.4:** demonstração dos alertas e experiência de falha
- **5.5:** requisitos não cobertos e limitações
- **5.6:** reflexão sobre as diferenças

**Candidatas consideradas:**

| Solução | Recolha | Armazenamento | Alertas | Dashboards | Avaliação para o CA6 |
|---|---|---|---|---|---|
| **Zabbix 7.0 LTS** | agente Zabbix (passivo/ativo), HTTP, SNMP, JMX | base de dados relacional (PostgreSQL/MySQL) | triggers + actions, integrados | nativos (frontend web) | **escolhida**: cobre recolha, alertas, gestão de alertas e dashboards num só produto open source, instalável por pacotes no Ubuntu 24.04 |
| TICK (Telegraf + InfluxDB + Chronograf + Kapacitor) | Telegraf (*push*) | InfluxDB (série temporal) | Kapacitor (TICKscripts) | Chronograf | arquitetura parecida com a base (4 componentes); o Kapacitor e o Chronograf estão praticamente descontinuados a favor do InfluxDB 2/3, o que torna a stack pouco recomendável |
| Elastic (Metricbeat + Elasticsearch + Kibana) | Metricbeat (*push*) | Elasticsearch | Kibana Alerting | Kibana | muito forte em logs; para métricas é pesado (Elasticsearch precisa de ≥ 2–4 GB de RAM) e parte das funcionalidades de alerta exige licença |
| SaaS (Datadog, New Relic) | agente proprietário | na cloud do fornecedor | integrados | integrados | cumpre tudo, mas é pago, depende de acesso à Internet e não permite reproduzir o ambiente apenas a partir do repositório |

O **Zabbix** foi escolhido por ser uma abordagem diferente da base. A base é uma composição de ferramentas especializadas, com modelo *pull*, armazenamento em séries com labels e configuração em ficheiros. O Zabbix é uma plataforma integrada, com agentes, base de dados relacional e configuração gerida pela interface ou pela API. Isto torna a comparação mais rica.

### 5.1. Comparação com Prometheus e Grafana

#### Monitorização e alertas: Zabbix vs Prometheus + Alertmanager

| Aspeto | Prometheus + Alertmanager (base) | Zabbix |
|---|---|---|
| **Modelo de recolha** | *pull*: o Prometheus faz scrape de endpoints HTTP `/metrics` | agente Zabbix em cada host: **passivo** (o servidor pede os valores, porta 10050) ou **ativo** (o agente envia, porta 10051); também *HTTP agent*, SNMP, IPMI e JMX, sem agente |
| **Modelo de dados** | séries temporais multidimensionais (nome + labels) | *hosts* → *items* (uma métrica = um item), organizados com *host groups*, *templates* e *tags* |
| **Armazenamento** | TSDB local, eficiente, retenção por tempo | base de dados relacional: *history* (valores brutos) e *trends* (agregados horários min/avg/max). Mais pesado, mas permite retenção longa e consultas SQL |
| **Linguagem** | PromQL: agregações arbitrárias por label (`sum by`, `rate`, `histogram_quantile`) | funções em triggers e *calculated items* (`last`, `avg`, `min`, `max`, `count`, `nodata`, funções `*_foreach` para agregar vários hosts). Menos expressiva para análises ad hoc |
| **Métricas da aplicação** | scrape direto de `/actuator/prometheus` | *HTTP agent item* (*master item*) que lê `/actuator/prometheus`, com *dependent items* extraídos por pré-processamento *Prometheus pattern*; *low-level discovery* (LLD) para criar um item por URI ou status |
| **Recording rules** | nativas | **sem equivalente direto**: aproximadas com *calculated items* (o valor fica guardado como um item novo) e com o pré-processamento *change per second* (equivalente a `rate`) |
| **Regras de alerta** | expressão PromQL + `for` + labels + anotações | **triggers**: expressão + 6 níveis de severidade (*Not classified*, *Information*, *Warning*, *Average*, *High*, *Disaster*), *recovery expression* (histerese), *tags*, nome e descrição com macros. A duração equivale a usar `min(/host/item,2m)>80` |
| **Gestão de alertas** | Alertmanager: routing por labels, grouping, inibição, silences, repetição | **actions**: condições (severidade, host group, tags), operações com **escalonamento por passos**, *media types* (e-mail, webhook, Slack, Teams…), *maintenance periods* (≈ silences), confirmação (*acknowledge*) de problemas. A inibição equivale às **dependências entre triggers**. **Não há grouping** de notificações equivalente ao `group_by` |
| **Descoberta de alvos** | estática ou *service discovery* (ficheiros, DNS, cloud) | *network discovery* e *autoregistration* de agentes ativos (os hosts registam-se sozinhos e recebem templates automaticamente) |
| **Configuração como código** | natural: ficheiros YAML versionados e validados (`promtool`, `amtool`) | a configuração vive na base de dados. Como código, via **API JSON-RPC**, export/import de templates em YAML, ou ferramentas externas (coleção Ansible `community.zabbix`, provider Terraform) |
| **Footprint** | 3 binários leves, sem base de dados | servidor + PostgreSQL + PHP/Nginx: mais memória e mais componentes para manter |

#### Dashboards: Zabbix vs Grafana

| Aspeto | Grafana (base) | Zabbix (frontend nativo) |
|---|---|---|
| **Visualizações** | dezenas de tipos de painel (time series, stat, state timeline, bar gauge, tabela, heatmap…) com grande controlo visual | widgets: *Graph*, *Item value*, *Gauge*, *Top hosts*, *Problems*, *Honeycomb*, *Map*, *Geomap*, entre outros. Suficiente para operação, menos flexível no aspeto |
| **Variáveis / filtros** | template variables encadeadas (`group`, `job`, `instance`) a partir de queries | desde a versão 7.0, os widgets comunicam entre si (*Host navigator*, *Item navigator*): escolher um host num widget filtra os outros. Há também *template dashboards* associados a templates, que aparecem em cada host |
| **Drill-down** | data links com variáveis no URL | navegação de *maps* e de *problems* para o host, os seus gráficos e o histórico. Integrado, mas menos configurável |
| **Integração com alertas** | anotações com a série `ALERTS`; data source Alertmanager | nativa: os problemas (triggers ativos) aparecem nos dashboards, com estado, duração e confirmação |
| **Múltiplas fontes** | sim (Prometheus, Alertmanager, SQL, Loki…) | só os dados do próprio Zabbix |
| **Como código** | provisioning de data sources e JSON do dashboard (secção 4.5) | dashboards exportáveis com os templates (YAML) ou criados via API |

**Nota:** é comum combinar as duas abordagens, com o Zabbix para recolha e alertas e o Grafana para visualização, através do plugin *Grafana Zabbix*. Aqui a proposta usa só o Zabbix, para cumprir o requisito de não usar Prometheus nem Grafana.

**Síntese:**
- O **Prometheus** destaca-se na análise de métricas (PromQL, labels, recording rules) e na configuração como código.
- O **Alertmanager** é mais sofisticado na gestão de notificações (grouping, inibição por labels).
- O **Zabbix** destaca-se por ser uma plataforma integrada: um só produto, alertas e dashboards ligados, escalonamento de notificações, *autoregistration* e *web scenarios*.
- A contrapartida do Zabbix é ser mais pesado e menos natural de versionar.

### 5.2. Arquitetura da Solução Alternativa

A arquitetura mantém as mesmas 4 VMs, os mesmos IPs e a mesma separação de responsabilidades da base. As VMs `db`, `app` e `proxy` usam os mesmos scripts de provisionamento da Parte 2. Muda apenas a pilha na VM monitor e o agente em todas as VMs.

```text
                         host (Windows)
   localhost:8080 ──► proxy  192.168.56.43  (Nginx, zabbix-agent2)            host group: CA6/edge
                        │
                        ▼
                      app    192.168.56.42  (Bookstore :8080, zabbix-agent2)  host group: CA6/backend
                        │ JDBC
                        ▼
                      db     192.168.56.41  (H2 :9092, zabbix-agent2)         host group: CA6/data

   localhost:8081 ──► monitor 192.168.56.44  (zabbix-agent2)                  host group: CA6/observability
                        zabbix-server :10051 ◄──── agentes ativos das 4 VMs (autoregistration + valores)
                          ├── simple check + HTTP agent ──► http://192.168.56.42:8080 (/actuator/prometheus)
                          ├── web scenario ───────────────► http://192.168.56.43/books
                          └── itens calculados (rácios e agregações por grupo)
                        PostgreSQL (history, trends e configuração)
                        frontend Zabbix (Nginx + PHP-FPM) → dashboard, problemas, actions
                          │
                          └──► media type webhook ──► alert-logger 127.0.0.1:5001 (journal)
```

| Componente | VM | Papel | Equivalente na base |
|---|---|---|---|
| `zabbix-server-pgsql` 7.0 LTS | monitor | recolha, avaliação de triggers, execução de actions | Prometheus + Alertmanager |
| PostgreSQL | monitor | armazenamento de métricas e configuração | TSDB do Prometheus |
| `zabbix-frontend-php` + `zabbix-nginx-conf` | monitor | interface web, dashboards, gestão de problemas, API JSON-RPC | Grafana |
| `zabbix-agent2` (modo ativo) | todas | métricas do host (CPU, memória, disco, rede, portas e processos) | Node Exporter |
| *HTTP agent item* + *dependent items* | (no servidor) | lê `/actuator/prometheus` e extrai as métricas Micrometer | job `bookstore` |
| *Simple check* `net.tcp.service` | (no servidor) | disponibilidade do Bookstore (1/0) | `up{job="bookstore"}` |
| *Web scenario* | (no servidor) | verificação sintética de `GET /books` através do proxy | (não existe na base) |
| `alert-logger` | monitor | recetor do webhook das notificações | o mesmo recetor da Parte 2 |

**Mapeamento da base para a alternativa:**

| Base (Parte 2) | Alternativa (Zabbix) |
|---|---|
| Node Exporter em cada VM | `zabbix-agent2` em modo **ativo**, com **autoregistration** (`HostMetadata`) |
| `static_configs` + labels `group`/`tier` | ações de autoregistration → *host groups* `CA6/edge`, `CA6/backend`, `CA6/data`, `CA6/observability` + tags `tier`/`service` |
| job `bookstore` (scrape de `/actuator/prometheus`) | *HTTP agent master item* + *dependent items* com pré-processamento **Prometheus pattern** |
| recording rules de **rate** | pré-processamento **Change per second** |
| recording rules de **agregação** e rácios | **itens calculados** (`avg(last_foreach(...))`, rácios entre itens) |
| alerting rules (`expr` + `for` + `severity`) | **triggers** com janela temporal (`min(...,2m)>80`), severidade *High*/*Warning* e tags |
| rotas do Alertmanager por `severity` | duas **trigger actions** com escalonamentos diferentes |
| inibição do Alertmanager | **dependências entre triggers** |
| recetor webhook | **media type webhook** para o mesmo `alert-logger` |
| Grafana + variáveis `group`/`job`/`instance` | **dashboard global** com 4 páginas + *Host navigator* (grupo → VM) + *template dashboard* por VM |
| `promtool` / `amtool` | validação pela própria API (`configuration.import`) e verificação final no `zabbix-config.py` |

### 5.3. Implementação (`CA6/part2-alternative`)

#### 5.3.1. Estrutura e arranque

```text
CA6/part2-alternative/
  Vagrantfile                      # 4 VMs (cogsi-ca6-alt-*), mesmos IPs da Parte 1/2
  config/
    app/, nginx/                   # iguais à Parte 2
    zabbix/
      templates.yaml               # templates CA6 (formato nativo de export do Zabbix 7.0)
      mediatypes.yaml              # media type webhook (formato nativo)
      setup.yaml                   # grupos, autoregistration, routing por severidade, dashboard
  provision/
    db.sh, app-*.sh, proxy.sh, wait-for-h2.sh   # iguais à Parte 2
    zabbix-agent.sh                # Zabbix agent 2 em todas as VMs (substitui o node-exporter.sh)
    zabbix-server.sh               # servidor + PostgreSQL + frontend (Nginx/PHP-FPM) na VM monitor
    zabbix-config.sh               # alert-logger + aplicação de config/zabbix pela API
    zabbix-config.py               # cliente da API JSON-RPC (idempotente) + validação
    alert-logger.py                # recetor do webhook (escreve no journal)
  scripts/load.sh                  # gerador de tráfego (igual à Parte 2)
```

A Parte 1, a Parte 2 e a alternativa usam os mesmos IPs e a porta 8080 no host, por isso só um dos ambientes pode estar ligado:

```powershell
cd CA6/part2; vagrant halt
cd ../part2-alternative; vagrant up            # ~20 min: compila o Bookstore e instala o Zabbix
Get-Content secrets/zabbix_admin_password      # password do utilizador Admin
```

| Serviço | URL no host |
|---|---|
| Bookstore (via Nginx) | http://localhost:8080/books |
| Zabbix (frontend e dashboard) | http://localhost:8081 (utilizador `Admin`, password em `part2-alternative/secrets/zabbix_admin_password`) |
| Notificações | `vagrant ssh monitor -c "journalctl -u alert-logger -f"` |

O Vagrantfile gera em `secrets/` (no `.gitignore`) três segredos: `db_password` (H2), `zabbix_db_password` (role PostgreSQL do Zabbix) e `zabbix_admin_password` (utilizador `Admin` do frontend e da API). Em relação à Parte 2:
- os nomes das VMs passam a `cogsi-ca6-alt-*`;
- o provisioner `node-exporter` é substituído por `zabbix-agent` em todas as VMs;
- a VM monitor passa a 2,5 GB (servidor + PostgreSQL + PHP-FPM) e reencaminha a porta 80 para `localhost:8081`;
- a VM monitor tem três provisioners, por esta ordem: `zabbix-server`, `zabbix-agent` (o monitor monitoriza-se a si próprio) e `zabbix-config`.

#### 5.3.2. Agentes e autoregistration (substitui o Node Exporter)

O `provision/zabbix-agent.sh` corre em todas as VMs:
1. instala o repositório oficial `repo.zabbix.com` (Zabbix 7.0 LTS para Ubuntu 24.04), porque o Zabbix não está no arquivo do Ubuntu, e depois o pacote `zabbix-agent2`;
2. gera o `/etc/zabbix/zabbix_agent2.conf` a partir de uma cópia intacta do ficheiro do pacote, com um bloco gerido pelo script;
3. abre no ufw a porta 10050 apenas a partir do monitor;
4. verifica que o agente está ativo e lê métricas locais (`zabbix_agent2 -t 'vm.memory.size[pavailable]'`).

```ini
# Bloco gerido (exemplo da VM app)
# Checks passivos só a partir do servidor
Server=192.168.56.44
# Checks ativos: o agente liga-se a monitor:10051
ServerActive=192.168.56.44
Hostname=app
# Endereço da rede privada, não o da NAT
HostInterface=192.168.56.42
# Lido pelas ações de autoregistration
HostMetadata=ca6 group=backend role=app
```

O `HostMetadata` vem do Vagrantfile:

```ruby
def zabbix_agent(node, name, ip, group)
  node.vm.provision "zabbix-agent", type: "shell", path: "provision/zabbix-agent.sh", env: {
    "MONITOR_IP" => MONITOR_IP, "AGENT_HOSTNAME" => name, "AGENT_IP" => ip,
    "AGENT_METADATA" => "ca6 group=#{group} role=#{name}",
  }
end
```

**Porquê modo ativo e autoregistration?**
- No modo ativo é o agente que se liga ao servidor (porta 10051). Só o monitor precisa de aceitar ligações dos agentes; nas outras VMs a porta 10050 fica aberta apenas para diagnóstico (`zabbix_get`).
- Nenhum host é criado à mão. Quando um agente desconhecido se liga, o servidor executa as ações de autoregistration definidas em `config/zabbix/setup.yaml`. Cada ação procura o grupo no `HostMetadata` e dá ao host os grupos e os templates:

| `HostMetadata` contém | VM | Grupos | Templates |
|---|---|---|---|
| `group=edge` | proxy | `CA6`, `CA6/edge` | `CA6 Linux host`, `CA6 Nginx proxy` |
| `group=backend` | app | `CA6`, `CA6/backend` | `CA6 Linux host`, `CA6 Bookstore` |
| `group=data` | db | `CA6`, `CA6/data` | `CA6 Linux host`, `CA6 H2 database` |
| `group=observability` | monitor | `CA6`, `CA6/observability` | `CA6 Linux host`, `CA6 Zabbix stack`, `CA6 Aggregates`, `Zabbix server health` (oficial) |

Os *host groups* fazem o papel do label `group` da Parte 2. As *tags* dos templates (`tier: application | infrastructure | monitoring` e `service: node | bookstore | h2 | nginx | zabbix`) fazem o papel dos labels `tier` e `job`, e passam para os problemas gerados.

As VMs db, app e proxy arrancam antes do monitor. Os agentes ficam a tentar ligar-se ao servidor e registam-se poucos segundos depois de as ações de autoregistration existirem.

#### 5.3.3. Servidor Zabbix, base de dados e frontend

O `provision/zabbix-server.sh` (VM monitor) instala a plataforma:

1. **Pacotes:** `zabbix-server-pgsql`, `zabbix-frontend-php`, `php-pgsql`, `zabbix-nginx-conf`, `zabbix-sql-scripts` (repositório oficial) e `postgresql` (Ubuntu).
2. **PostgreSQL:** cria o role `zabbix` (password de `secrets/zabbix_db_password`) e a base de dados `zabbix`, e importa o esquema inicial (`server.sql.gz`) apenas na primeira vez.
3. **Servidor:** o `zabbix_server.conf` é gerado a partir do ficheiro do pacote, com um bloco gerido (`DBHost`, `DBName`, `DBUser`, `DBPassword`).
4. **Frontend:** escreve o `zabbix.conf.php` (o que dispensa o assistente de instalação da interface web), põe o Nginx a escutar na porta 80 (`localhost:8081` no host) e define o fuso horário do PHP-FPM.
5. **Firewall:** abre a porta 80 e a porta 10051 apenas para os IPs das outras três VMs.
6. **Health checks:** o servidor escuta em 10051 e a API responde a `apiinfo.version`.

Como no `monitor.sh` da Parte 2, cada ficheiro só é substituído (e o serviço só é reiniciado) quando o conteúdo muda, por isso o script é idempotente.

#### 5.3.4. Configuração como código

No Zabbix a configuração vive na base de dados, não em ficheiros lidos pelo servidor. Para a manter versionada, está em três ficheiros em `config/zabbix`, aplicados pela **API JSON-RPC** pelo `provision/zabbix-config.py` (chamado pelo `zabbix-config.sh`):

| Ficheiro | Formato | Conteúdo | Aplicado com |
|---|---|---|---|
| `templates.yaml` | nativo de export do Zabbix 7.0 | 6 templates: itens, LLD de interfaces de rede, itens calculados, triggers, *web scenario*, gráficos, *template dashboard* | `configuration.import` (criar e atualizar) |
| `mediatypes.yaml` | nativo de export do Zabbix 7.0 | media type webhook `CA6 alert-logger webhook` | `configuration.import` |
| `setup.yaml` | YAML próprio (objetos da API por nome) | *host groups*, ações de autoregistration, media do utilizador, trigger actions (routing), dashboard global | `hostgroup.*`, `action.*`, `user.update`, `dashboard.*` |

O `zabbix-config.py` só usa a biblioteca padrão do Python e o PyYAML:
1. faz login como `Admin`. Na primeira execução troca a password por omissão (`zabbix`) pela de `secrets/zabbix_admin_password`;
2. importa `mediatypes.yaml` e `templates.yaml`;
3. cria os *host groups*, remove o host "Zabbix server" criado pelo pacote (substituído pelo host `monitor` autoregistado) e cria ou atualiza as ações de autoregistration;
4. configura os media do utilizador e as duas trigger actions (secção 5.3.7);
5. espera até os 4 hosts estarem registados com templates;
6. cria ou atualiza o dashboard, resolvendo os nomes (`app` + `bookstore.http.requests.rate`) para IDs;
7. valida: todos os hosts com o agente UP e todos os itens dos templates CA6 suportados e com dados. Se não, o provisionamento falha.

Os objetos são procurados pelo nome e atualizados, ou criados se não existirem. Correr o script outra vez não duplica nada:

```powershell
vagrant provision monitor --provision-with zabbix-config
```

No fim do provisionamento aparece o resumo:

```text
[zabbix-config] Resumo:
  HOST     AGENTE      GRUPOS               TEMPLATES
  app      UP          CA6,CA6/backend      CA6 Bookstore, CA6 Linux host
  db       UP          CA6,CA6/data         CA6 H2 database, CA6 Linux host
  monitor  UP          CA6,CA6/observability CA6 Aggregates, CA6 Linux host, CA6 Zabbix stack, Zabbix server health
  proxy    UP          CA6,CA6/edge         CA6 Linux host, CA6 Nginx proxy
[zabbix-config] Itens CA6: ... ativos, 0 ainda sem dados, 0 nao suportados
[zabbix-config] Configuracao aplicada e validada.
```

Se um template for alterado na interface, tem de ser exportado (*Data collection → Templates → Export*) para o `templates.yaml`. O Git continua a ser a fonte de verdade, mas isto depende de disciplina, ao contrário dos ficheiros que o Prometheus lê diretamente.

#### 5.3.5. Templates e métricas

| Template | Ligado a | Itens principais |
|---|---|---|
| `CA6 Linux host` | todas as VMs | `agent.ping`, disponibilidade do agente (`zabbix[host,active_agent,available]` → 1/0), CPU (`100 - system.cpu.util[,idle]`), memória (`100 - vm.memory.size[pavailable]`), disco (`vfs.fs.size[/,pused]`), load, tráfego de rede por interface (LLD `net.if.discovery`) |
| `CA6 Bookstore` | app | disponibilidade HTTP (*simple check*), `/actuator/prometheus` (*master item*) e as métricas extraídas: débito, erros 5xx, tempo de resposta, encomendas, livros no catálogo, heap, GC, threads, HikariCP; *web scenario* `GET /books` via proxy |
| `CA6 H2 database` | db | porta 9092 à escuta (`net.tcp.listen[9092]`), processos do servidor H2 (`proc.num`) |
| `CA6 Nginx proxy` | proxy | porta 80 à escuta, processos do Nginx |
| `CA6 Zabbix stack` | monitor | frontend (porta 80) e PostgreSQL (porta 5432) à escuta |
| `CA6 Aggregates` | monitor | itens calculados sobre todos os hosts (disponibilidade por grupo, CPU médio, hosts DOWN) |

As métricas Micrometer são lidas como na base: o servidor faz um pedido HTTP a `http://192.168.56.42:8080/actuator/prometheus` a cada 10 s (*master item*, não guardado) e cada métrica é extraída com o pré-processamento **Prometheus pattern**, que aceita os mesmos seletores de labels da PromQL e uma função de agregação:

```yaml
- name: 'Débito de pedidos HTTP'
  type: DEPENDENT
  key: bookstore.http.requests.rate
  value_type: FLOAT
  units: req/s
  preprocessing:
    - type: PROMETHEUS_PATTERN
      parameters:
        - 'http_server_requests_seconds_count{uri!~"/actuator.*"}'   # sem os pedidos de monitorização
        - function
        - sum
      error_handler: CUSTOM_VALUE        # 0 enquanto ainda não houve pedidos
      error_handler_params: '0'
    - type: CHANGE_PER_SECOND             # contador -> taxa (equivalente a rate())
      parameters: ['']
  master_item:
    key: bookstore.metrics.raw
```

#### 5.3.6. Equivalentes às recording rules

| Recording rule (base) | Item na alternativa | Técnica |
|---|---|---|
| `instance:http_requests:rate1m` | `bookstore.http.requests.rate` | **rate**: *Prometheus pattern* com `sum` + *Change per second* |
| `instance:http_requests_5xx:rate1m` | `bookstore.http.errors.rate` | **rate**: idem, com `status=~"5.."` |
| `instance:http_requests_errors:ratio1m` | `bookstore.http.errors.ratio` | item calculado: `100*avg(//errors.rate,1m)/(avg(//requests.rate,1m)+0.000001)` |
| `instance:http_request_duration_seconds:p95_5m` | `bookstore.http.latency.avg` | item calculado: taxa da soma dos tempos / taxa do número de pedidos (**média**, não p95) |
| `instance:jvm_heap_utilisation:ratio` | `bookstore.jvm.heap.utilization` | item calculado: `100*last(//heap.used)/last(//heap.max)` |
| `instance:bookstore_orders_placed:rate5m` | `bookstore.orders.rate` | **rate**: *Change per second* × 60 (encomendas por minuto) |
| `instance:node_cpu_utilisation:ratio` | `ca6.cpu.utilization` | *dependent item*: `100 - idle` (o agente já calcula a utilização) |
| `group:up:avg` | `ca6.group.up[edge\|backend\|data\|observability]` | **agregação**: `100*avg(last_foreach(/*/zabbix[host,active_agent,available]?[group="CA6/backend"]))` |
| `job:up:avg` (por serviço) | `ca6.hosts.down`, `ca6.cpu.utilization.avg` | **agregação**: `count(last_foreach(...),"eq",0)` e `avg(last_foreach(...))` sobre o grupo `CA6` |

Tal como as recording rules, estes itens são guardados como séries novas e reutilizados pelos triggers e pelo dashboard: o alerta e o painel medem a mesma coisa.

#### 5.3.7. Alertas (triggers)

Os mesmos alertas da Parte 2, com a severidade *critical* mapeada para **High** e *warning* para **Warning**. A duração (`for`) passa a ser a janela da função: `min(item,2m)>80` só é verdade se **todos** os valores dos últimos 2 minutos passarem o limite. Os limites estão em macros dos templates (`{$CPU.UTIL.WARN}`, `{$HTTP.ERRORS.MAX}`, …), que podem ser alteradas por host sem mexer no template.

| Trigger | Template | Expressão | Severidade |
|---|---|---|---|
| `BookstoreDown` | CA6 Bookstore | `max(net.tcp.service[http,,8080],1m)=0` | High |
| `HostDown` | CA6 Linux host | `nodata(agent.ping,2m)=1` | High |
| `H2Down` *(novo)* | CA6 H2 database | `max(net.tcp.listen[9092],1m)=0` | High |
| `NginxDown` *(novo)* | CA6 Nginx proxy | `max(net.tcp.listen[80],1m)=0` | High |
| `ObservabilityComponentDown` | CA6 Zabbix stack | `max(net.tcp.listen[80],2m)=0` (frontend) | Warning |
| `HighCpuUsage` | CA6 Linux host | `min(ca6.cpu.utilization,2m)>80` | Warning |
| `HighMemoryUsage` | CA6 Linux host | `min(ca6.memory.utilization,5m)>90` | Warning |
| `DiskAlmostFull` | CA6 Linux host | `min(vfs.fs.size[/,pused],10m)>85` | Warning |
| `HighHttpErrorRate` | CA6 Bookstore | `min(errors.ratio,1m)>5 and avg(requests.rate,1m)>0.1` | High |
| `HighRequestLatency` | CA6 Bookstore | `min(latency.avg,2m)>0.5` | Warning |
| `JvmHeapHigh` | CA6 Bookstore | `min(jvm.heap.utilization,5m)>90` | Warning |
| `BookstoreUserCheckFailed` *(novo)* | CA6 Bookstore | `min(web.test.fail[Bookstore via proxy],2m)>0`, recupera com `last(...)=0` | Warning |

Cada trigger tem nome e descrição com macros (`{HOST.NAME}`, `{ITEM.LASTVALUE}`), *operational data* (o valor atual aparece na lista de problemas) e as tags `alert`, `scope` e `severity` (com os nomes da base: `critical`/`warning`).

**Dependências (equivalente à inibição):** um trigger dependente não passa a problema, nem é notificado, enquanto o trigger de que depende estiver em problema.
- `HighHttpErrorRate`, `JvmHeapHigh` → dependem de `BookstoreDown`;
- `HighRequestLatency`, `BookstoreUserCheckFailed` → dependem de `BookstoreDown` e de `HighHttpErrorRate`.

Na base, a inibição suprimia os warnings de uma instância enquanto houvesse um critical na mesma instância. Aqui a relação é explícita, trigger a trigger.

#### 5.3.8. Gestão de alertas (equivalente ao Alertmanager)

O routing por severidade é feito com duas **trigger actions** (`setup.yaml`), cada uma com a sua política de escalonamento:

| Rota | Condições | Política | Equivalente na base |
|---|---|---|---|
| `CA6 route: critical` | grupo `CA6` **e** severidade ≥ High | notifica logo e repete a cada 30 min enquanto o problema durar | `group_wait: 10s`, `repeat_interval: 30m` |
| `CA6 route: warning` | grupo `CA6` **e** Warning ≤ severidade ≤ Average | só notifica se o problema ainda existir ao fim de 1 min (passo 2 do escalonamento), depois a cada 4 h | `group_wait: 1m`, `repeat_interval: 4h` |

As duas rotas enviam também a mensagem de recuperação (equivalente a `send_resolved: true`). Um warning que resolve em menos de 1 minuto nunca chega a ser notificado, o que filtra oscilações curtas.

Os **recetores** são dois *media* do utilizador `Admin`, do tipo `CA6 alert-logger webhook`, cada um com um filtro de severidade:

| Media (`sendto`) | Severidades aceites |
|---|---|
| `http://127.0.0.1:5001/critical` | High, Disaster |
| `http://127.0.0.1:5001/warning` | Warning, Average |

O media type é um webhook em JavaScript (`mediatypes.yaml`) que envia um JSON com o estado (`firing`/`resolved`), a severidade, o host, o problema e os grupos para o `alert-logger` (a mesma ideia do recetor da Parte 2). Cada notificação fica numa linha do journal:

```text
[receiver=critical] status=firing severity=High host=app alert="BookstoreDown: Bookstore indisponível em app" groups="CA6, CA6/backend" (eventid=..., action="CA6 route: critical")
[receiver=critical] status=resolved severity=High host=app alert="BookstoreDown: Bookstore indisponível em app" groups="CA6, CA6/backend" duration=50s (eventid=..., action="CA6 route: critical")
```

**Grouping:** o Zabbix não tem um equivalente ao `group_by`. Cada problema gera a sua notificação (ver 5.5).

#### 5.3.9. Dashboard e drill-down

O dashboard global **Bookstore — Operational Overview (Zabbix)** (*Dashboards → All dashboards*) segue a mesma hierarquia de informação do dashboard Grafana (secção 4.7): visão geral → serviço (RED) → recursos (USE) → detalhe.

| Página | Widgets | Pergunta a que responde |
|---|---|---|
| **Visão geral** | problemas por grupo e severidade · honeycomb da disponibilidade por VM · honeycomb da disponibilidade por serviço (Bookstore, H2, Nginx, frontend) · disponibilidade de cada grupo (itens agregados) · lista de problemas com tags e *operational data* | "há um problema e onde?" |
| **Aplicação (RED)** | débito (req/s) · taxa de erros 5xx · latência média · pool HikariCP (active/idle/pending) · encomendas por minuto · livros no catálogo · heap da JVM · GC · threads · problemas com a tag `service=bookstore` | *Rate, Errors, Duration* + métricas de negócio |
| **Infraestrutura (USE)** | *Top hosts* (agente, CPU, memória e disco de cada VM, com barras e cores dos limites) · CPU por VM · memória por VM · tráfego de rede por VM | utilização dos recursos |
| **Drill-down por VM** | *Host navigator* (grupos → VMs) que controla os outros widgets: CPU, memória, disco, agente, gráficos da VM e problemas da VM selecionada | "porquê, nesta VM?" |

**Drill-down nos três níveis pedidos:**
- **Grupo / ambiente:** o widget "Problemas por grupo" tem uma linha por *host group* (`CA6/edge`, `CA6/backend`, `CA6/data`, `CA6/observability`), e o *Host navigator* agrupa as VMs por grupo.
- **Serviço (job):** as tags `service` (`bookstore`, `node`, `h2`, `nginx`, `zabbix`) filtram os problemas; a página RED mostra só o serviço Bookstore.
- **Instância:** escolher uma VM no *Host navigator* muda os widgets da página 4 para essa VM (os widgets recebem o host do navegador, `override_hostid`). A partir de qualquer host (menu do host → *Dashboards*) abre-se também o *template dashboard* "CA6 - Recursos da VM", que existe em todas as VMs porque está no template `CA6 Linux host`.

**Coerência com os alertas:** os gráficos dos templates mostram os limites dos triggers (linhas tracejadas) e os widgets usam os mesmos itens calculados que os triggers.

### 5.4. Demonstração

Os cenários são os mesmos da Parte 2, para comparar as duas soluções. Em todos, as notificações são acompanhadas numa janela à parte:

```powershell
vagrant ssh monitor -c "journalctl -u alert-logger -f"       # notificações
vagrant ssh proxy -c "bash /vagrant/scripts/load.sh 1800"    # tráfego para os painéis RED
```

O estado dos alertas vê-se em *Monitoring → Problems* (problemas ativos e resolvidos, com a duração) e na página "Visão geral" do dashboard. O estado **normal** é a lista de problemas vazia e todos os hexágonos verdes.

#### Cenário A — indisponibilidade da aplicação (`BookstoreDown`, High)

```powershell
vagrant ssh app -c "sudo systemctl stop bookstore"
vagrant ssh app -c "sudo systemctl start bookstore"
```

- **Ativação:** o *simple check* passa a 0 logo no pedido seguinte (intervalo de 10 s). Ao fim de 1 minuto só com zeros, o `BookstoreDown` passa a problema e a rota `critical` notifica de imediato (`[receiver=critical] status=firing`). Os triggers da aplicação que dependem dele (`HighHttpErrorRate`, `JvmHeapHigh`) não disparam.
- **Resolução:** com o primeiro valor 1 depois do `start`, o problema é resolvido e chega a linha `status=resolved` com a duração.

#### Cenário B — utilização elevada de recursos (`HighCpuUsage`, Warning)

```powershell
vagrant ssh app -c "sudo apt-get install -y -qq stress-ng"
vagrant ssh app -c "stress-ng --cpu 1 --timeout 360s"
```

- **Ativação:** o CPU da VM app passa os 80% em segundos (1 vCPU), mas o trigger só dispara quando **todos** os valores dos últimos 2 minutos passam o limite. A rota `warning` espera mais 1 minuto (passo 2 do escalonamento) antes de notificar `[receiver=warning] status=firing`.
- **Resolução:** quando o `stress-ng` termina, o primeiro valor abaixo de 80% resolve o problema e chega a linha `status=resolved`.

#### Experiência de falha controlada (H2 parado)

```powershell
vagrant ssh db -c "sudo systemctl stop h2"      # falha
vagrant ssh db -c "sudo systemctl start h2"     # recuperação
```

1. **Deteção através dos dados de monitorização.** O `load.sh` passa a receber `HTTP 500`. Na página "Aplicação (RED)", a taxa de erros 5xx sobe para perto de 100%, a latência média sobe (cada pedido espera pelo timeout de 5 s do HikariCP) e o pool HikariCP fica sem ligações ativas e com pedidos à espera. Ao contrário da base, há também um sinal direto na VM db: o item "H2: porta 9092 à escuta" passa a DOWN no honeycomb "Disponibilidade por serviço".
2. **Geração do alerta.** Disparam dois problemas *High*: `H2Down` no host db (a porta deixa de estar à escuta durante 1 minuto) e `HighHttpErrorRate` no host app (mais de 5% de erros durante 1 minuto).
3. **Processamento das ações.** Os dois seguem a rota `critical` e são notificados de imediato, **um a um** (não há grouping). O `HighRequestLatency` e o `BookstoreUserCheckFailed` não disparam enquanto o `HighHttpErrorRate` estiver em problema (dependências): é o equivalente à inibição da Parte 2.
4. **Investigação no dashboard.**
   - A página RED mostra que os erros são do servidor e que o pool de ligações à BD está bloqueado, enquanto o heap, o GC e as threads estão normais.
   - Na página "Drill-down por VM", ao escolher `CA6/data → db`, a VM db aparece UP, com CPU e memória normais, e o único problema é o `H2Down`.
   - A confirmação é `vagrant ssh db -c "systemctl status h2 --no-pager"` (`inactive (dead)`).
5. **Verificação da recuperação.** Depois do `start h2`, o HikariCP volta a ligar-se, o `load.sh` volta a receber `HTTP 200`, os dois problemas são resolvidos e chegam as duas linhas `status=resolved`.

**Linha temporal** (a preencher com os valores medidos):

| Hora | Evento | Fase |
|---|---|---|
| hh:mm:ss | `systemctl stop h2` | falha |
| hh:mm:ss | primeiro `HTTP 500` no `load.sh` | 1 — deteção |
| hh:mm:ss | `H2Down` e `HighHttpErrorRate` em problema | 2 — alerta |
| hh:mm:ss | notificações `receiver=critical status=firing` | 3 — ações |
| hh:mm:ss | `systemctl start h2` | recuperação |
| hh:mm:ss | primeiro `HTTP 200` | 5 — recuperação |
| hh:mm:ss | notificações `status=resolved` | 5 — recuperação |

**Diferença em relação à base:** na Parte 2 nenhum target ficava DOWN e só os alertas sobre o comportamento da aplicação detetavam a falha. Com o agente Zabbix, que verifica portas e processos localmente, o serviço H2 é monitorizado diretamente. O alerta aponta logo para a causa (`H2Down` no db), e o `HighHttpErrorRate` mostra o impacto nos utilizadores.

### 5.5. Requisitos Não Cobertos e Limitações

| Requisito do CA6 | Implementação na alternativa | Cobertura |
|---|---|---|
| Deploy reprodutível a partir do repositório | `vagrant up` em `CA6/part2-alternative` | total |
| Métricas de infraestrutura em todas as VMs | template `CA6 Linux host` (Zabbix agent 2) | total |
| Métricas da aplicação (Actuator + Micrometer) | *HTTP agent* + *dependent items* com *Prometheus pattern* | total |
| Organização com labels (aplicação vs infraestrutura) | *host groups* + tags `tier` e `service` | total |
| Deteção de indisponibilidade | `BookstoreDown`, `HostDown`, `H2Down`, `NginxDown` | total |
| Recording rules (agregação e rate) | *Change per second* e itens calculados (`avg(last_foreach(...))`) | total, exceto o percentil |
| Alertas com severidade, anotações e duração | triggers com severidade, descrição, tags e janela temporal | total |
| Demonstração de dois alertas | cenários A e B (secção 5.4) | total |
| Alertmanager: routing por severidade | duas trigger actions + media com filtro de severidade | total |
| Alertmanager: grouping | — | **não coberto** |
| Duas severidades | High e Warning | total |
| Dashboard operacional | dashboard global com 4 páginas | total |
| Variáveis job / grupo / instância e drill-down | *Host navigator*, linhas por grupo, tags `service`, *template dashboard* | parcial |
| Experiência de falha controlada | secção 5.4 | total |

**Limitações:**

| Limitação | Causa | Impacto |
|---|---|---|
| **Sem grouping de notificações** | o Zabbix notifica por problema; não há `group_by` | no cenário B, se o CPU subir em várias VMs, chega uma notificação por VM; numa VM desligada chegam notificações separadas (atenuado pelas dependências) |
| **Latência média em vez de p95** | não há `histogram_quantile`; calcular o percentil a partir dos buckets exigiria pré-processamento JavaScript com estado entre amostras | um pico em poucos pedidos é diluído pela média; o limite do alerta é o mesmo (0,5 s), mas mede outra coisa |
| **Inibição só por dependências explícitas** | um trigger dependente só é suprimido se o "mestre" já estiver em problema, e as dependências são entre triggers do mesmo host | o `H2Down` (db) não suprime alertas do app; a ordem de disparo importa (por isso o `BookstoreUserCheckFailed` usa uma janela de 2 min) |
| **Variáveis menos flexíveis** | não há variáveis encadeadas definidas por query como no Grafana; o *Host navigator* filtra os widgets de uma página | o drill-down existe, mas o nível "serviço" é feito com tags e páginas, não com uma variável `job` |
| **Configuração como código indireta** | a configuração vive na base de dados e é aplicada pela API; parte dela (`setup.yaml`) usa um formato próprio | uma alteração feita na interface tem de ser exportada para o Git à mão; há risco de divergência |
| **Mais recursos** | servidor + PostgreSQL + Nginx/PHP-FPM | a VM monitor precisa de 2,5 GB (2 GB na base) |
| **Dependência de repositório externo** | o Zabbix não está no arquivo do Ubuntu 24.04 | o provisionamento precisa de acesso a `repo.zabbix.com` |

### 5.6. Reflexão sobre as Diferenças

- **Recolha.** Na base, o Prometheus faz *pull* de endpoints HTTP e cada exporter é um serviço à parte. No Zabbix, um único agente por VM recolhe métricas do sistema e também verifica portas e processos. O endpoint Micrometer é lido sem tradução graças ao *Prometheus pattern*, mas cada métrica tem de ser declarada como item.
- **Descoberta e organização.** O *autoregistration* é mais automático do que os `static_configs`: as VMs registam-se sozinhas e recebem grupos e templates pelo `HostMetadata`. Em contrapartida, os labels do Prometheus são mais flexíveis do que *host groups* e tags.
- **Análise e recording rules.** A PromQL é mais expressiva: agregações arbitrárias por label, rácios e percentis numa expressão. No Zabbix as mesmas contas exigem vários itens (dependentes e calculados) e o percentil não é viável. Para uma aplicação instrumentada com Micrometer, a base é mais natural.
- **Alertas.** As duas soluções têm severidade, duração e anotações. O Zabbix junta tudo num só produto: problemas com estado, duração, confirmação e histórico na interface, escalonamento por passos e verificação sintética (*web scenario*). O Alertmanager é melhor a reduzir ruído (grouping e inibição por labels).
- **Dashboards.** O Grafana tem mais tipos de painéis e variáveis encadeadas. O dashboard do Zabbix está integrado com os problemas (cores, contagens, navegação para o host) e os *template dashboards* dão uma vista por VM sem configuração adicional.
- **Configuração como código.** Na base, os ficheiros YAML são lidos diretamente e validados com `promtool`/`amtool`. No Zabbix foi preciso um script sobre a API para chegar ao mesmo resultado reprodutível. Funciona, mas é mais código para manter e a interface pode introduzir divergências.
- **Recursos.** A alternativa é mais pesada (base de dados relacional e PHP) e depende de um repositório externo.

**Conclusão.** As duas soluções cumprem os requisitos do CA6. Para este cenário (uma aplicação Spring Boot instrumentada com Micrometer e métricas no formato Prometheus) a solução base é mais adequada: consome as métricas sem tradução, a PromQL faz as agregações, rácios e percentis pedidos e a configuração vive em ficheiros versionados. O Zabbix seria preferível num ambiente com muitos servidores e equipamentos tradicionais (SNMP, *autoregistration*), em que interessam a gestão de problemas (confirmação, manutenção, escalonamento), as verificações de serviços e um produto único com interface integrada. A experiência de falha mostrou ainda uma vantagem prática do agente Zabbix: o serviço parado foi detetado diretamente, e não só pelo seu efeito na aplicação.

---

## 6. Autoavaliação

| Membro da Equipa | Número de Estudante | Contribuição (%) | Responsabilidades Principais |
|---|---|---|---|
| **Tiago Fontes** | 1231013 | 50% | |
| **Pedro Rocha** | 1220788 | 50% | |
