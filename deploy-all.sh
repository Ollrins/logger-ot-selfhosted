#!/bin/bash
[ -f "$HOME/.config/yc.env" ] && source "$HOME/.config/yc.env"
[ -f "$(dirname "${BASH_SOURCE[0]}")/.env" ] && source "$(dirname "${BASH_SOURCE[0]}")/.env"
set -euo pipefail
trap 'echo "❌ Ошибка в строке $LINENO"' ERR

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH_KEY="/home/Ollrins/key"
SSH_USER="Ollrins"
SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$HOME/.ssh/known_hosts.logger-ot -o ConnectTimeout=10 -o LogLevel=ERROR)
GRAFANA_PASSWORD="${GRAFANA_PASSWORD:-$(openssl rand -hex 12)}"
G_PORT=31089
P_PORT=30090
L_PORT=31100
if [ -z "${ADMIN_CIDR:-}" ]; then
  for u in https://api.ipify.org https://checkip.amazonaws.com https://ifconfig.me; do
    MYIP=$(curl -fsS --max-time 8 "$u" 2>/dev/null | tr -d "[:space:]") || true
    [[ "$MYIP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && break
    MYIP=""
  done
  [ -n "${MYIP:-}" ] || { echo "❌ Не удалось определить внешний IP. Запустите: ADMIN_CIDR=x.x.x.x/32 ./deploy-all.sh"; exit 1; }
  ADMIN_CIDR="$MYIP/32"
fi
export ADMIN_CIDR
echo "Админ-доступ разрешён с: $ADMIN_CIDR"

echo "[1/7] Инфраструктура"
cd "$BASE_DIR/live/dev/iam" && terragrunt apply -auto-approve
cd "$BASE_DIR/live/dev/infra" && terragrunt apply -auto-approve

BASTION_PUB=$(terragrunt output -raw bastion_public_ip)
INGRESS_PUB=$(terragrunt output -raw ingress_public_ip)
MONITORING_PRIV=$(terragrunt output -raw monitoring_private_ip)
MASTER_PRIV=$(terragrunt output -json master_private_ips | grep -oE '([0-9]+\.){3}[0-9]+' | head -1)
WORKERS=$(terragrunt output -json worker_private_ips | grep -oE '([0-9]+\.){3}[0-9]+')
WORKER1_PRIV=$(echo "$WORKERS" | head -1)

echo "[2/7] SSH config и inventory"
mkdir -p ~/.ssh ~/.kube
cat > ~/.ssh/config.bastion << SSHCFG
Host bastion
    HostName $BASTION_PUB
    User $SSH_USER
    IdentityFile $SSH_KEY
    StrictHostKeyChecking accept-new
    UserKnownHostsFile ~/.ssh/known_hosts.logger-ot
Host 192.168.10.* 192.168.20.*
    User $SSH_USER
    IdentityFile $SSH_KEY
    ProxyJump bastion
    StrictHostKeyChecking accept-new
    UserKnownHostsFile ~/.ssh/known_hosts.logger-ot
SSHCFG
chmod 600 ~/.ssh/config.bastion
touch ~/.ssh/config; chmod 600 ~/.ssh/config
grep -q "Include.*config.bastion" ~/.ssh/config || sed -i '1i Include ~/.ssh/config.bastion' ~/.ssh/config

cd "$BASE_DIR/ansible"
{
  echo "[masters]"
  echo "master ansible_host=$MASTER_PRIV"
  echo "[workers]"
  i=1
  for ip in $WORKERS; do echo "worker$i ansible_host=$ip"; i=$((i+1)); done
  cat << INV
[monitoring]
monitoring-node ansible_host=$MONITORING_PRIV
[k8s_cluster:children]
masters
workers
[all:vars]
ansible_user=$SSH_USER
ansible_ssh_private_key_file=$SSH_KEY
ansible_python_interpreter=/usr/bin/python3
INV
} > inventory.ini

wait_ssh() {
  for _ in $(seq 60); do
    ssh "${SSH_OPTS[@]}" "$SSH_USER@$1" "${2:-true}" >/dev/null 2>&1 && return 0
    sleep 5
  done
  echo "❌ $1 недоступен по SSH"; return 1
}
echo "Ожидание SSH на бастионе"
ssh-keygen -R "$BASTION_PUB" -f ~/.ssh/known_hosts.logger-ot >/dev/null 2>&1 || true
for _ in $(seq 30); do ssh-keyscan -H "$BASTION_PUB" >> ~/.ssh/known_hosts.logger-ot 2>/dev/null && break; sleep 5; done
wait_ssh "$BASTION_PUB"

echo "[3/7] NAT и проброс портов на бастионе"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$BASTION_PUB" "
  set -e
  sudo dnf install -y -q iptables iptables-services
  echo 'net.ipv4.ip_forward=1' | sudo tee /etc/sysctl.d/99-nat.conf >/dev/null
  sudo sysctl -q -w net.ipv4.ip_forward=1
  sudo iptables -P FORWARD ACCEPT
  sudo iptables -F FORWARD
  sudo iptables -t nat -F PREROUTING
  sudo iptables -t nat -F POSTROUTING
  for net in 192.168.10.0/24 192.168.20.0/24; do
    sudo iptables -t nat -A POSTROUTING -s \$net ! -d 192.168.0.0/16 -j MASQUERADE
  done
  forward() {
    sudo iptables -t nat -A PREROUTING -p tcp --dport \$1 -j DNAT --to-destination \$2:\$3
    sudo iptables -t nat -A POSTROUTING -p tcp -d \$2 --dport \$3 -j MASQUERADE
  }
  forward 6443 $MASTER_PRIV 6443
  sudo iptables-save | sudo tee /etc/sysconfig/iptables >/dev/null
  sudo systemctl enable iptables
"

echo "Ожидание cloud-init на всех нодах"
for h in "$BASTION_PUB" "$MASTER_PRIV" "$MONITORING_PRIV" $WORKERS; do
  wait_ssh "$h" "sudo cloud-init status --wait || true"
done

echo "[4/7] Kubernetes"
ansible-playbook -i inventory.ini playbook-rocky.yml

echo "[5/7] kubeconfig, Flannel, Ingress"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$MASTER_PRIV" "sudo cat /etc/kubernetes/admin.conf" > ~/.kube/config
chmod 600 ~/.kube/config
kubectl config set-cluster kubernetes --server="https://$BASTION_PUB:6443" --tls-server-name=kubernetes
kubectl apply -f https://github.com/flannel-io/flannel/releases/download/v0.25.6/kube-flannel.yml
kubectl wait --for=condition=Ready nodes --all --timeout=300s

MON_NODE=$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$MONITORING_PRIV" hostname)
kubectl label node "$MON_NODE" node-role=monitoring --overwrite

helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  -n ingress-nginx --create-namespace --version 4.11.3 \
  --set controller.kind=DaemonSet --set controller.hostNetwork=true \
  --set controller.dnsPolicy=ClusterFirstWithHostNet \
  --set controller.service.type=ClusterIP --wait --timeout 10m

echo "[6/7] Стек и приложение"
cd "$BASE_DIR"
sed "s#__ADMIN_CIDR__#$ADMIN_CIDR#" ansible/otel-stack.yaml | kubectl apply -f -
kubectl apply -f ansible/promtail.yaml
docker buildx build --platform linux/amd64 --push --provenance=false --sbom=false -t ollrins/logger-ot:v1.0.2 app-ot
kubectl apply -f app-ot/app-deployment.yaml

echo "[7/7] Мониторинг"
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  -n monitoring --version 65.5.1 \
  --set grafana.service.type=NodePort --set grafana.service.nodePort=$G_PORT \
  --set prometheus.service.type=NodePort --set prometheus.service.nodePort=$P_PORT \
  --set-string grafana.adminPassword="$GRAFANA_PASSWORD" \
  --wait --timeout 10m

kubectl apply -f - << 'DS'
apiVersion: v1
kind: ConfigMap
metadata:
  name: grafana-datasources
  namespace: monitoring
  labels:
    grafana_datasource: "1"
data:
  datasources.yaml: |-
    apiVersion: 1
    datasources:
      - name: Loki
        type: loki
        uid: loki
        url: http://loki.monitoring.svc.cluster.local:3100
        access: proxy
        jsonData:
          derivedFields:
            - name: TraceID
              datasourceUid: jaeger
              matcherRegex: "trace_id=(\\w+)"
              url: "$${__value.raw}"
      - name: Jaeger
        type: jaeger
        uid: jaeger
        url: http://jaeger.monitoring.svc.cluster.local:16686/jaeger
        access: proxy
        jsonData:
          tracesToLogs:
            datasourceUid: loki
            filterByTraceID: true
DS
kubectl apply -f ansible/grafana-dashboard-logger-ot.yaml
kubectl rollout restart deployment kube-prometheus-stack-grafana -n monitoring

# --- Обзорный дашборд и домашняя страница ---
kubectl -n monitoring rollout status deployment/kube-prometheus-stack-grafana --timeout=300s
kubectl create configmap grafana-dashboard-overview -n monitoring \
  --from-file=logger-ot-overview.json="$BASE_DIR/ansible/dashboards/logger-ot-overview.json" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl label configmap grafana-dashboard-overview -n monitoring grafana_dashboard=1 --overwrite
sleep 60
bash "$BASE_DIR/ansible/set-home-dashboard.sh" "$GRAFANA_PASSWORD"

echo "✅ Готово"
echo "Приложение: http://$INGRESS_PUB/logger"
echo "Jaeger:     http://$INGRESS_PUB/jaeger"
PASS_FILE="$HOME/.config/logger-ot/grafana.pass"
mkdir -p "$(dirname "$PASS_FILE")"
printf "%s" "$GRAFANA_PASSWORD" > "$PASS_FILE"
chmod 600 "$PASS_FILE"
echo "Grafana:    ssh -L 3000:$WORKER1_PRIV:31089 bastion  →  http://localhost:3000"
echo "Логин: admin, пароль в файле: $PASS_FILE"
echo "Prometheus/Loki (через туннель): ssh -L 9090:$WORKER1_PRIV:$P_PORT -L 3100:$WORKER1_PRIV:$L_PORT bastion"
echo "                                  затем http://localhost:9090 и http://localhost:3100/ready"
