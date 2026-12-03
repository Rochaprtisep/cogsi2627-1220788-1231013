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

*(Por preencher: objetivo do CA6 — plataforma de observabilidade com Prometheus e Grafana, seguindo os princípios de Observability-as-Code.)*

### Ferramentas e Versões Utilizadas

| Ferramenta / Componente | Versão / Especificação | Finalidade no Projeto |
|---|---|---|
| **Hypervisor** | | |
| **IaC / Virtualização** | | |
| **Prometheus** | | |
| **Node Exporter** | | |
| **Alertmanager** | | |
| **Grafana** | | |
| **Micrometer / Spring Boot Actuator** | | |

---

## 2. Arquitetura da Solução

Estrutura semelhante à Parte 2 do CA2: aplicação, base de dados e reverse proxy em VMs separadas, com uma VM dedicada à monitorização.

| Nó | IP | Papel |
|---|---|---|
| **app** | | Bookstore (Spring Boot + Actuator/Micrometer) + Node Exporter |
| **db** | | H2 em modo servidor + Node Exporter |
| **proxy** | | Nginx + Node Exporter |
| **monitor** | | Prometheus (Parte 1); Alertmanager e Grafana (Parte 2) |

Ficheiros:

```text
CA6/
  README.md
  images/                     # screenshots das evidências
  part1/
    Vagrantfile
    provision/                # scripts de provisionamento das VMs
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

### 3.1. Deploy do Bookstore e Serviços de Suporte
### 3.2. Servidor Prometheus (localização, scrape interval, organização do ficheiro)
### 3.3. Monitorização de Infraestrutura com Node Exporter
### 3.4. Instrumentação da Aplicação com Micrometer
### 3.5. Organização dos Targets com Labels
### 3.6. Análise de Métricas com PromQL

| Área | Métrica | Expressão PromQL | Resultado |
|---|---|---|---|
| CPU | | | |
| Memória | | | |
| JVM / Aplicação | | | |
| Disponibilidade | | | |

### 3.7. Deteção de Indisponibilidade (antes / durante / após a falha)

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
