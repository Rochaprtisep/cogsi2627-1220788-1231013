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

### Ferramentas e Versões Utilizadas

| Ferramenta / Componente | Versão / Especificação | Finalidade no Projeto |
|---|---|---|
| **Hypervisor** | VirtualBox 7.2.22 | Execução das VMs |
| **IaC / Virtualização** | Vagrant + box `bento/ubuntu-24.04` (202510.26.0) | Criação e provisionamento das 4 VMs |
| **Prometheus** | 2.45 (pacote Ubuntu 24.04) | Recolha e armazenamento das métricas, PromQL |
| **Node Exporter** | 1.7.0 (pacote `prometheus-node-exporter`) | Métricas de infraestrutura (CPU, memória, disco, rede) de cada VM |
| **Alertmanager** | | |
| **Grafana** | | |
| **Micrometer / Spring Boot Actuator** | Spring Boot 3.5.9 + `micrometer-registry-prometheus` (versão do BOM) | Métricas da aplicação em `/actuator/prometheus` |

---

## 2. Arquitetura da Solução

Estrutura semelhante à Parte 2 do CA2: aplicação, base de dados e reverse proxy em VMs separadas, com uma VM dedicada à monitorização. A rede privada usa `192.168.56.4x` porque `.1x` já é usada pelo CA2 e `.2x`/`.3x` pelo CA5, o que permite ter os ambientes ligados em simultâneo sem conflitos de IP.

| Nó | IP | Papel | Portas abertas (ufw) |
|---|---|---|---|
| **db** | 192.168.56.41 | H2 em modo servidor + Node Exporter | 9092 (só app), 9100 (só monitor) |
| **app** | 192.168.56.42 | Bookstore (Spring Boot + Actuator/Micrometer) + Node Exporter | 8080 (só proxy e monitor), 9100 (só monitor) |
| **proxy** | 192.168.56.43 | Nginx + Node Exporter | 80 (host `localhost:8080`), 9100 (só monitor) |
| **monitor** | 192.168.56.44 | Prometheus (Parte 1); Alertmanager e Grafana (Parte 2) + Node Exporter | 9090 (host `localhost:9090`) |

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
    Vagrantfile
    provision/
    config/
      prometheus/rules/       # recording rules e alerting rules
      alertmanager/           # alertmanager.yml (routing, grouping, severidades)
      grafana/provisioning/   # datasources e dashboards provisionados como código
      grafana/dashboards/     # JSON dos dashboards
  alternative/                # solução alternativa (sem Prometheus/Grafana)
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

### 4.1. Recording Rules (agregação e rate)
### 4.2. Alerting Rules (indisponibilidade, recursos, comportamento da aplicação)
### 4.3. Demonstração dos Alertas (normal → firing → resolved)
### 4.4. Alertmanager (routing, grouping, severidades)
### 4.5. Dashboard Grafana
### 4.6. Template Variables e Drill-down (job, group/environment, instance)
### 4.7. Justificação do Design do Dashboard
### 4.8. Experiência de Falha Controlada

1. Deteção através dos dados de monitorização
2. Geração do alerta
3. Processamento no Alertmanager
4. Investigação no dashboard
5. Verificação da recuperação

---

## 5. Alternativa de Observabilidade

### 5.1. Comparação com Prometheus e Grafana
### 5.2. Arquitetura da Solução Alternativa
### 5.3. Implementação
### 5.4. Requisitos Não Cobertos e Limitações

---

## 6. Autoavaliação

| Membro da Equipa | Número de Estudante | Contribuição (%) | Responsabilidades Principais |
|---|---|---|---|
| **Tiago Fontes** | 1231013 | 50% | |
| **Pedro Rocha** | 1220788 | 50% | |
