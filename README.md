# logger-ot-selfhosted

Request Inspector с observability-стеком (OpenTelemetry, Jaeger, Loki, Prometheus, Grafana) в Kubernetes, который развёрнут вручную на виртуальных машинах в Yandex Cloud: свой кластер через kubeadm, NAT через бастион.

Стенд рассчитан на короткие сеансы: поднимается одной командой, после работы удаляется.

## Архитектура

- **Yandex Cloud VPC** с публичной подсетью (192.168.10.0/24) и приватной (192.168.20.0/24)
- **Bastion VM** — единственная точка входа по SSH и K8s API, NAT для приватных нод настраивается cloud-init
- **Kubernetes 1.29** (Rocky Linux 9): 1 master, 2 workers, 1 monitoring node, установка через Ansible и kubeadm
- **Ingress NGINX** на ingress-ноде через `hostNetwork`, без платного балансировщика
- **Flannel** CNI
- **Security groups** раздельные: для бастиона, для ingress-ноды и для внутренних ВМ. Админ-доступ ограничен IP того, кто запускает деплой

## Стек

| Компонент | Технология |
|-----------|-----------|
| IaC | Terragrunt + Terraform (Yandex Cloud provider) |
| Конфигурация | Ansible |
| Оркестрация | Kubernetes 1.29 + containerd |
| Трейсы | Jaeger + OTel Collector |
| Логи | Loki + Promtail |
| Метрики | Prometheus + kube-state-metrics + node-exporter |
| Визуализация | Grafana, обзорный дашборд назначается домашним |
| Приложение | Python Flask + OpenTelemetry SDK |

## Структура

```
logger-ot-selfhosted/
├── README.md
├── .gitignore
├── deploy-all.sh              # единая точка входа
├── destroy.sh                 # удаление стенда
├── root.hcl                   # backend, provider, общие inputs
├── ansible/
│   ├── playbook-rocky.yml     # установка Kubernetes
│   ├── otel-stack.yaml        # OTel Collector, Jaeger, Loki
│   ├── promtail.yaml          # сбор логов подов
│   ├── set-home-dashboard.sh  # назначение домашнего дашборда
│   └── dashboards/
│       └── logger-ot-overview.json
├── app-ot/
│   ├── app.py
│   ├── Dockerfile
│   ├── requirements.txt
│   └── app-deployment.yaml
├── modules/
│   ├── iam/                   # сервис-аккаунт и статический ключ
│   └── infra/                 # VPC, ВМ, security groups, cloud-init
└── live/
    └── dev/
        ├── env.hcl
        ├── iam/
        │   └── terragrunt.hcl
        └── infra/
            └── terragrunt.hcl
```

## Требования

- `yc` CLI и файл ключа сервис-аккаунта `~/key.json`
- Terragrunt, Terraform 1.14
- Ansible 2.16+
- Helm 3, kubectl, Docker с `buildx`
- SSH-ключи `~/key` и `~/key.pub`
- Доступ в Docker Hub (образ `ollrins/logger-ot`)

## Настройка

Идентификаторы облака и каталога берутся из окружения, в коде их нет:

```bash
mkdir -p ~/.config
cat > ~/.config/yc.env << 'EOF'
export YC_CLOUD_ID=<your-cloud-id>
export YC_FOLDER_ID=<your-folder-id>
EOF
chmod 600 ~/.config/yc.env
```

Скрипты подхватывают этот файл сами.

## Запуск

```bash
./deploy-all.sh
```

Админ-доступ разрешается с вашего внешнего IP, который скрипт определяет сам. Если вы за VPN, задайте адрес вручную:

```bash
ADMIN_CIDR=1.2.3.4/32 ./deploy-all.sh
```

Пароль Grafana генерируется при каждом запуске или задаётся переменной `GRAFANA_PASSWORD`. Скрипт сохраняет его в `~/.config/logger-ot/grafana.pass` с правами 600 и не выводит в консоль.

В конце скрипт печатает адреса и команды для туннелей.

## Доступ к сервисам

**Приложение** открыто напрямую:

```
http://<INGRESS_IP>/logger
```
<p align="center">
  <img src="SH/S1.png" alt="Скриншот приложения" width="900"/>
  <br>
  <em> Скриншот приложения</em>
</p>

**Grafana** только через туннель. Оставьте команду запущенной в отдельном терминале:

```bash
ssh -N -L 3000:<WORKER1_PRIV>:31089 bastion
```

Затем откройте `http://localhost:3000`, логин `admin`, пароль из файла:

```bash
cat ~/.config/logger-ot/grafana.pass; echo
```
<p align="center">
  <img src="SH/S2.png" alt="Скриншот дашборда Grafana" width="900"/>
  <br>
  <em> Скриншот дашборда Grafana</em>
</p>

**Prometheus и Loki** тоже через туннель:

```bash
ssh -N -L 9090:<WORKER1_PRIV>:30090 -L 3100:<WORKER1_PRIV>:31100 bastion
```

Проверка в другом терминале на вашем компьютере: `curl http://localhost:3100/ready` и `curl -s http://localhost:9090/-/ready`.

`<WORKER1_PRIV>` — первый адрес из вывода `terragrunt output -json worker_private_ips` в `live/dev/infra`.

**Jaeger** открывается по `http://<INGRESS_IP>/jaeger` только с адреса из `ADMIN_CIDR`. С других адресов ingress отвечает 403.

## Удаление

```bash
./destroy.sh
```

Скрипт удаляет ВМ, сеть, security groups, а также файлы `~/.ssh/known_hosts.logger-ot` и `~/.config/logger-ot/grafana.pass`. После этого проверьте в консоли Yandex Cloud, что не осталось ВМ, дисков и IP-адресов.

## Безопасность

Что сделано:

- **Grafana не открыта в интернет.** Порт 3000 удалён из security group бастиона, доступ только через `ssh -L`
- **Prometheus и Loki закрыты** от интернета, доступ через туннель
- **Отпечаток бастиона проверяется.** `StrictHostKeyChecking` стоит в режиме `accept-new`, записи хранятся в `~/.ssh/known_hosts.logger-ot`, а не в `/dev/null`
- **Пароль Grafana в файле** с правами 600, не в выводе скрипта
- **Админ-доступ** (SSH, K8s API, Jaeger) ограничен одним IP
- **Приватные ключи не попадают в user-data.** Бастион получает NAT-настройки через cloud-init без ключей
- **Cloud_id и folder_id** берутся из окружения, в коде их нет
- **Бакет state** закрыт от публичного доступа


## Ключевые решения

- **NAT через бастион.** Типовой паттерн для кластера без публичных IP на нодах
- **Фиксированные NodePort** (Grafana 31089, Prometheus 30090, Loki 31100): детерминированные правила iptables и security group
- **Trace ID в логах.** Строка `trace_id=` связывает Loki и Jaeger через derived field
- **Идемпотентность.** Ansible проверяет состояние через `stat` и `creates`, bash использует сгенерированный `inventory.ini`
- **Дашборд домашний.** Назначается через API Grafana при деплое, проверяется в конце скрипта

## Лицензия

MIT. Демонстрационный проект.
