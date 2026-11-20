#!/bin/bash
# Скрипт автоматизирует запуск проекта NBank в Kubernetes (Minikube), а затем разворачивает систему мониторинга и логирования
# Запуск скрипта:
# cd infra/kube
# bash run-k8s.sh

# Namespace — логическое пространство внутри Kubernetes, которое позволяет разделять ресурсы
# Namespace: default
# Приложение NBank (Frontend, Backend, PostgreSQL, Selenoid)
# Namespace: monitoring
# Мониторинг (Prometheus, Grafana и другие компоненты стека)

set -euo pipefail

# Очистка старых port-forward
# Читаем старые PID, проверяем и завершаем старые процессы.
# Удаляем старый PID-файл и создаём новый.
echo ""
echo "============================================================"
echo "          CLEANUP: PREVIOUS PORT-FORWARD"
echo "============================================================"

PORT_FORWARD_PID_FILE=".port-forward.pids"
PORT_FORWARD_LOG_DIR="logs/port-forward"

mkdir -p "$PORT_FORWARD_LOG_DIR"

stop_port_forwards() {
    echo "Останавливаем уже запущенные туннели..."

    while read -r pid; do
        [[ -z "$pid" ]] && continue

        if kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
        fi
    done < "$PORT_FORWARD_PID_FILE"

    : > "$PORT_FORWARD_PID_FILE"

    echo "  [OK] Туннели остановлены."
}

start_port_forward() {
    local service="$1"
    local namespace="$2"
    local local_port="$3"
    local remote_port="$4"
    local log_name="${5:-${service}.log}"
    local log_file="$PORT_FORWARD_LOG_DIR/$log_name"
    local pid

    echo
    echo "Запускаем ${service}: localhost:${local_port}"
    nohup kubectl port-forward \
    "service/${service}" \
        "${local_port}:${remote_port}" \
        -n "$namespace" \
       > "$log_file" 2>&1 < /dev/null &
    pid=$!
    echo "$pid" >> "$PORT_FORWARD_PID_FILE"  # PID сохраняется в .port-forward.pids

    # Ждём, пока kubectl подтвердит открытие локального порта.
    for attempt in {1..20}; do
       if grep -qE "Forwarding from (127\.0\.0\.1|\[::1\]):${local_port} ->" "$log_file"; then
            echo "  [OK] localhost:${local_port} доступен (PID: $pid)"
            return 0
        fi
        # Если процесс завершился, дальше ждать бессмысленно.
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        sleep 0.5
    done
    echo "  [ERROR] Не удалось запустить туннель ${service}."
    echo "  Лог: $log_file"
    cat "$log_file"

    kill "$pid" 2>/dev/null || true
    # при ошибке запуска очередного туннеля предыдущие тоже будут остановлены
    stop_port_forwards
    return 1
}

# Если PID-файл существует, проверяем процессы предыдущего запуска
if [[ -f "$PORT_FORWARD_PID_FILE" ]]; then
    echo "Проверяем старые процессы port-forward..."
    while read -r pid; do
        [[ -z "$pid" ]] && continue
        if kill -0 "$pid" 2>/dev/null; then
            echo "  Останавливаем старый port-forward (PID: $pid)..."
            kill "$pid" 2>/dev/null || true
        else
            echo "  Процесс PID $pid уже завершён."
        fi
    done < "$PORT_FORWARD_PID_FILE"
    sleep 2
    rm -f "$PORT_FORWARD_PID_FILE"

    echo "  [OK] Старые туннели очищены."
else
    echo "  Старые туннели не найдены."
fi

# Создаём новый пустой PID-файл для текущего запуска
: > "$PORT_FORWARD_PID_FILE"

echo ""

# 1. Загрузка настроек
######################
echo ""
echo "============================================================"
echo "                 NBank Kubernetes Deployment"
echo "============================================================"
echo ""
echo "[1/18] Загружаем настройки проекта..."

# Загружаем локальные настройки и пароли
if [[ -f .env ]]; then
    set -a
       source .env
       set +a
       echo "  [OK] Файл .env успешно загружен."
else
      echo "  [ERROR] Файл .env не найден."
    exit 1
fi

# Проверяем обязательные переменные
: "${POSTGRES_DB:?POSTGRES_DB is not set}"
: "${POSTGRES_USER:?POSTGRES_USER is not set}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is not set}"
: "${BACKEND_AUTH_USERNAME:?BACKEND_AUTH_USERNAME is not set}"
: "${BACKEND_AUTH_PASSWORD:?BACKEND_AUTH_PASSWORD is not set}"
: "${GRAFANA_ADMIN_USER:?GRAFANA_ADMIN_USER is not set}"
: "${GRAFANA_ADMIN_PASSWORD:?GRAFANA_ADMIN_PASSWORD is not set}"
: "${ELASTIC_PASSWORD:?ELASTIC_PASSWORD is not set}"

echo "  [OK] Все обязательные настройки заданы."
echo ""

################################################################################
####### Запуск приложения NBank: frontend, backend, Selenoid и связанные ресурсы
####### Поднятие сервисов приложения
################################################################################
echo "============================================================"
echo "          DEPLOYMENT: NBANK APPLICATION"
echo "============================================================"

# 2. Запускаем Kubernetes
#########################
echo ""
echo "[2/18] Запускаем локальный Kubernetes-кластер..."

# Запустили локальный Kubernetes-кластер с помощью minikube, используя Docker как драйвер
# (создаёт Kubernetes Node внутри Docker-инфраструктуры (использует Docker для запуска Kubernetes Node))
# Minikube запускает кластер, но ещё не разворачивает само приложение NBank
minikube start \
  --driver=docker \
  --memory=6144 \
  --cpus=4 \
  --kubernetes-version=v1.37.0 \
  --container-runtime=containerd

echo "  [OK] Kubernetes-кластер запущен."

# 3. Создаем Secret для PostgreSQL
##################################
echo ""
echo "[3/18] Создаём Secret для PostgreSQL..."

kubectl create secret generic postgres-secret \
  --from-literal=POSTGRES_DB="$POSTGRES_DB" \
  --from-literal=POSTGRES_USER="$POSTGRES_USER" \
  --from-literal=POSTGRES_PASSWORD="$POSTGRES_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "  [OK] Secret postgres-secret создан или обновлён."

# 4. Создаем ConfigMap PostgreSQL
#################################
echo ""
echo "[4/18] Загружаем SQL-скрипты инициализации PostgreSQL..."

kubectl create configmap postgres-init-scripts \
   --from-file=../docker_compose/init-scripts/ \
   --dry-run=client -o yaml | kubectl apply -f -

echo "  [OK] ConfigMap postgres-init-scripts создан или обновлён."

# 5. Подготавливаем конфигурацию Selenoid
##########################################
echo ""
echo "[5/18] Создаём ConfigMap с настройками Selenoid..."

# ConfigMap - объект Kubernetes для хранения конфигурационных данных, которые не являются секретами
# Создали Kubernetes-объект ConfigMap с именем selenoid-config, файл будет доступен под ключом browsers.json
kubectl create configmap selenoid-config \
  --from-file=browsers.json=./nbank-chart/files/browsers.json \
  --dry-run=client -o yaml | kubectl apply -f -

echo "  [OK] Конфигурация Selenoid загружена."

# 6. Устанавливаем приложение NBank в Kubernetes
##################################################
echo ""
echo "[6/18] Разворачиваем приложение NBank через Helm..."

# Устанавливаем Helm Chart с именем Helm Release-а nbank, беря шаблоны из ./nbank-chart (путь к Helm Chart)
# Это создаст все соответствующие Kubernetes-ресурсы, описанные в шаблонах Helm (Deployment, Service)
helm upgrade --install nbank ./nbank-chart

echo "  [OK] Helm Release nbank установлен или обновлён."

# 7. Проверяем созданные Service
################################
echo ""
echo "[7/18] Проверяем Kubernetes Services..."

# Чтобы убедиться, что Kubernetes создал сетевые точки доступа к приложениям
# Показывает Service в текущем namespace (все сервисы в namespace=default)
kubectl get svc

# 8. Проверяем Pod
###################
echo ""
echo "[8/18] Проверяем Kubernetes Pods..."

# Показывает запущенные Pod в текущем namespace. Все поды в namespace=default
kubectl get pods

# 9. Проверяем готовность Backend и просматриваем логи
######################################################
echo ""
echo "[9/18] Ожидаем запуска Backend..."

# Ожидаем, пока Deployment backend успешно развернёт Pod.
# --timeout=180s — максимальное время ожидания 3 минуты.

if kubectl rollout status deployment/backend --timeout=180s; then

    echo "  [OK] Backend успешно запущен."

else

    echo "  [ERROR] Backend не запустился за 180 секунд."
    echo ""
    echo "  Проверяем состояние Pod:"
    kubectl get pods -l app=backend

    echo ""
    echo "  Последние события Kubernetes:"
    kubectl get events --sort-by='.lastTimestamp' | tail -20

    echo ""
    echo "  Логи Backend (если доступны):"
    kubectl logs deployment/backend --all-pods=true --tail=100 || true

    exit 1
fi

# 10. Добавляем репозитории Helm
################################
echo ""
echo "[10/18] Подключаем Helm Repositories Prometheus Community, Elastic, Fluent Bit..."

# Helm Repository - удалённый репозиторий, в котором хранятся готовые Helm Charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm repo add elastic https://helm.elastic.co --force-update
helm repo add fluent https://fluent.github.io/helm-charts --force-update

echo "  [OK] Helm Repositories подключёны."

# 11. Обновляем сведения о Charts
#################################
echo ""
echo "[11/18] Обновляем список доступных Helm Charts..."

# Helm обновляет информацию о доступных Charts из добавленных репозиториев, т.е. получает актуальные сведения о версиях пакетов
helm repo update

echo "  [OK] Информация о Helm Charts обновлена."

#####################################################################################
####### Запуск системы мониторинга: Prometheus, Grafana и настройка сбора метрик Spring Boot
####### Поднятие сервисов мониторинга
#####################################################################################
echo ""
echo "============================================================"
echo "              DEPLOYMENT: MONITORING"
echo "============================================================"

# 12. Устанавливаем Prometheus и Grafana
########################################
echo ""
echo "[12/18] Устанавливаем Prometheus и Grafana..."

# kube-prometheus-stack - это готовый Helm Chart, который устанавливает комплекс мониторинга.
# В него входят Prometheus (собирает и хранит метрики), Grafana (визуализирует метрики на Dashboard),
# Alertmanager (управляет уведомлениями и оповещениями), Prometheus Operator (управляет конфигурацией Prometheus через Kubernetes-ресурсы)

# Создаём namespace monitoring, если его ещё нет.
kubectl create namespace monitoring \
    --dry-run=client -o yaml | kubectl apply -f -

# Создаём Secret с учётными данными Grafana.
kubectl create secret generic grafana-admin \
    --from-literal=admin-user="$GRAFANA_ADMIN_USER" \
    --from-literal=admin-password="$GRAFANA_ADMIN_PASSWORD" \
    -n monitoring \
    --dry-run=client -o yaml | kubectl apply -f -

# Команда:
# helm upgrade --install -	установить Release, если его нет, или обновить, если он уже существует
# monitoring -	имя Helm Release
# prometheus-community/kube-prometheus-stack	- Helm Chart
# -n monitoring	- namespace для установки
# --create-namespace -	создать namespace, если его ещё нет
# -f monitoring-values.yaml	- использовать настройки
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring --create-namespace -f monitoring-values.yaml

echo "  [OK] Prometheus и Grafana установлены или обновлены."

# 13. Создаём credentials для мониторинга
#########################################
echo ""
echo "[13/18] Создаём Secret для доступа Prometheus к Backend..."

# Kubernetes Secret - это Kubernetes-объект для хранения конфиденциальных данных
# Создание Kubernetes Secret для авторизации Backend
# Команда:
# create secret generic	- Создать Secret типа generic
# backend-basic-auth	- Имя Secret
# --from-literal=username="$BACKEND_AUTH_USERNAME"	- Создать ключ username со значением $BACKEND_AUTH_USERNAME
# --from-literal=password="$BACKEND_AUTH_PASSWORD"	- Создать ключ password со значением $BACKEND_AUTH_PASSWORD
# -n monitoring	- Создать Secret в namespace monitoring (namespace monitoring, потому что его будет использовать
# конфигурация мониторинга для доступа к защищённым endpoint Backend)
kubectl create secret generic backend-basic-auth \
  --from-literal=username="$BACKEND_AUTH_USERNAME" \
  --from-literal=password="$BACKEND_AUTH_PASSWORD" \
  -n monitoring \
  --dry-run=client -o yaml | kubectl apply -f -

echo "  [OK] Secret backend-basic-auth создан или обновлён."

# 14. Применяем настройки Spring Monitoring
###########################################
echo ""
echo "[14/18] Применяем настройки сбора метрик Spring Boot..."

# Применяем spring-monitoring.yaml с настройкой ServiceMonitor бекенда
# (Kubernetes создаёт ServiceMonitor spring-bank-monitor в namespace monitoring)
kubectl apply -f spring-monitoring.yaml

echo "  [OK] Настройки Spring Monitoring применены."

#####################################################################################
####### Запуск системы логирования: Elasticsearch, Kibana, Fluent Bit
#####################################################################################

echo ""
echo "============================================================"
echo "              DEPLOYMENT: LOGGING"
echo "============================================================"

# 15. Устанавливаем Elasticsearch
##################################
echo ""
echo "[15/18] Устанавливаем Elasticsearch..."

# Elasticsearch - поисковый и аналитический движок.
# Он будет хранить и индексировать логи NBank.

# Создаём namespace logging, если его ещё нет.
kubectl create namespace logging \
    --dry-run=client -o yaml | kubectl apply -f -

# Команда:
# helm upgrade --install - установить Release, если его нет, или обновить, если он существует.
# elasticsearch - имя Helm Release.
# elastic/elasticsearch - Helm Chart Elasticsearch из репозитория Elastic.
# --version 8.5.1 - версия Helm Chart.
# -n logging - namespace для установки.
# --set replicas=1 - использовать одну реплику Elasticsearch.
# --set minimumMasterNodes=1 - минимальное количество master-узлов.
# --set esJavaOpts - ограничить Java Heap размером 512 MiB.
# --set resources.requests - гарантируемый запрос ресурсов.
# --set resources.limits - максимальное потребление ресурсов.
# --set volumeClaimTemplate.resources.requests.storage=5Gi - размер постоянного хранилища.
# --wait - ожидать готовности ресурсов.
# --timeout 10m - максимальное время ожидания 10 минут.

# При установке Elasticsearch автоматически создаются Secrets:
# elasticsearch-master-credentials - учётные данные Elasticsearch.
# elasticsearch-master-certs - сертификаты для HTTPS.

# Elasticsearch индексирует и хранит логи в индексах nbank-*

helm upgrade --install elasticsearch elastic/elasticsearch \
    --version 8.5.1 \
    -n logging \
    --set replicas=1 \
    --set minimumMasterNodes=1 \
    --set esJavaOpts="-Xms512m -Xmx512m" \
    --set resources.requests.memory=768Mi \
    --set resources.requests.cpu=250m \
    --set resources.limits.memory=1Gi \
    --set resources.limits.cpu=1 \
    --set volumeClaimTemplate.resources.requests.storage=5Gi \
    --set 'clusterHealthCheckParams=wait_for_status=yellow&timeout=1s' \
    --set createCert=true \
    --set secret.enabled=true \
    --set-string secret.password="$ELASTIC_PASSWORD" \
    --wait \
    --timeout 10m

echo "  [OK] Elasticsearch установлен или обновлён."

# 16. Устанавливаем Kibana
#########################################
echo ""
echo "[16/18] Устанавливаем Kibana..."

# Kibana - веб-интерфейс для поиска, анализа и визуализации логов в Elasticsearch.

# Команда:
# helm upgrade --install - установить Release, если его нет, или обновить, если он существует.
# kibana - имя Helm Release.
# elastic/kibana - Helm Chart Kibana из репозитория Elastic.
# --version 8.5.1 - версия Helm Chart.
# -n logging - namespace для установки.
# --set resources.requests - гарантируемый запрос ресурсов.
# --set resources.limits - максимальное потребление ресурсов.
# --set extraEnvs - переопределить переменную NODE_OPTIONS.
# --max-old-space-size=256 - ограничить Node.js Heap размером 256 MiB.
# --wait - ожидать готовности ресурсов.
# --timeout 10m - максимальное время ожидания 10 минут.

helm upgrade --install kibana elastic/kibana \
    --version 8.5.1 \
    -n logging \
    --set resources.requests.memory=256Mi \
    --set resources.requests.cpu=100m \
    --set resources.limits.memory=768Mi \
    --set resources.limits.cpu=500m \
    --set 'extraEnvs[0].name=NODE_OPTIONS' \
    --set-string 'extraEnvs[0].value=--max-old-space-size=256' \
    --wait \
    --timeout 10m

echo "  [OK] Kibana установлена или обновлена."

# 17. Устанавливаем Fluent Bit
###############################
echo ""
echo "[17/18] Устанавливаем Fluent Bit..."

# Fluent Bit - агент сбора и обработки логов.
# Он запускается как DaemonSet и собирает логи контейнеров Kubernetes.
# Затем добавляет Kubernetes metadata и отправляет логи в Elasticsearch.

# Используем официальный Helm chart fluent/fluent-bit (версия 0.58.3)

helm upgrade --install fluent-bit fluent/fluent-bit \
    --version 0.58.3 \
    -n logging \
    -f fluent-bit-values.yaml \
    --wait \
    --timeout 5m

echo "  [OK] Fluent Bit установлен или обновлён."

# 18. Запускаем все port-forward туннели
###########################################
echo ""
echo "=========================================="
echo "Запуск всех port-forward туннелей"
echo "=========================================="

echo "Ожидаем готовности сервисов NBank..."

kubectl rollout status deployment/frontend --timeout=180s
kubectl rollout status deployment/backend --timeout=180s
kubectl rollout status deployment/selenoid --timeout=180s
kubectl rollout status deployment/selenoid-ui --timeout=180s

echo "Ожидаем готовности Pod мониторинга..."

kubectl wait \
    --for=condition=Ready \
    pod \
    --all \
    -n monitoring \
    --timeout=300s

echo "Ожидаем готовности Pod логирования..."

kubectl rollout status statefulset/elasticsearch-master -n logging --timeout=300s
kubectl rollout status deployment/kibana-kibana -n logging --timeout=300s
kubectl rollout status daemonset/fluent-bit -n logging --timeout=300s

echo "[18/18] Запускаем все port-forward туннели..."
# NBank
start_port_forward frontend default 3000 80
start_port_forward backend default 4111 4111
start_port_forward selenoid default 4444 4444
start_port_forward selenoid-ui default 8080 8080

# Monitoring
start_port_forward monitoring-kube-prometheus-prometheus monitoring 3001 9090
start_port_forward monitoring-grafana monitoring 3002 80

# Logging
start_port_forward kibana-kibana logging 5601 5601 kibana.log

echo ""
echo "  [OK] Все port-forward туннели успешно запущены."

echo ""
echo "============================================================"
echo "             NBANK DEPLOYMENT COMPLETED"
echo "============================================================"

echo ""
echo "Приложение NBank:"
echo "  Frontend:   http://localhost:3000"
echo "  Backend:    http://localhost:4111"
echo "  Selenoid:   http://localhost:4444"
echo "  Selenoid UI: http://localhost:8080"

echo ""
echo "Система мониторинга:"
echo "  Prometheus: http://localhost:3001"
echo "  Grafana:    http://localhost:3002"

echo ""
echo "Система логирования:"
echo "  Kibana:     http://localhost:5601"

echo ""
echo "Для проверки состояния Pod:"
echo "  kubectl get pods"
echo ""
echo "Для проверки сервисов:"
echo "  kubectl get svc"
echo ""
echo "Для проверки Pod мониторинга:"
echo "  kubectl get pods -n monitoring"

echo ""
echo "============================================================"
echo "       Все команды развёртывания выполнены!"
echo "============================================================"