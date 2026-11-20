# NBank --- Kubernetes-инфраструктура и Observability

Документация описывает развёртывание учебного банковского приложения
**NBank** в Kubernetes (Minikube), а также сбор и анализ логов
приложения.

## Архитектура

Приложение NBank разворачивается в Kubernetes-кластере Minikube. 

``` text
                         Minikube / Kubernetes
┌───────────────────────────────────────────────────────────────────┐
│                                                                   │
│  namespace: default                                               │
│  ┌──────────────┐       HTTP/API       ┌───────────────────────┐   │
│  │   Frontend   │ ──────────────────> │ Backend (Spring Boot) │   │
│  └──────────────┘                     └───────────┬───────────┘   │
│                                                  │               │
│                                            container logs        │
│                                                  │               │
│  namespace: logging                              ▼               │
│  ┌───────────────────────────────────────────────────────────┐   │
│  │ Fluent Bit (DaemonSet)                                    │   │
│  │ Tail input → Kubernetes filter → Elasticsearch output     │   │
│  └──────────────────────────────┬────────────────────────────┘   │
│                                 │                                 │
│                                 ▼                                 │
│                      ┌───────────────────┐                       │
│                      │ Elasticsearch     │                       │
│                      │ Индексы nbank-*   │                       │
│                      └─────────┬─────────┘                       │
│                                │                                 │
│                                ▼                                 │
│                      ┌───────────────────┐                       │
│                      │ Kibana            │                       │
│                      │ Discover / KQL    │                       │
│                      └───────────────────┘                       │
│                                                                   │
│  Дополнительные компоненты окружения:                             │
│  PostgreSQL, Selenoid, Selenoid UI, Prometheus и Grafana           │
└───────────────────────────────────────────────────────────────────┘
```

## Технологии

  Компонент              Назначение
  ---------------------- -------------------------------------------------------
  Docker                 Контейнерная среда
  Minikube               Локальный Kubernetes-кластер
  Kubernetes             Оркестрация приложения и инфраструктурных компонентов
  kubectl                Управление Kubernetes
  Helm                   Установка и обновление Helm-релизов
  NBank Backend          REST API банковского приложения
  PostgreSQL             Хранение данных приложения
  Fluent Bit             Сбор, обогащение и отправка логов
  Elasticsearch          Хранение и поиск логов
  Kibana                 Анализ логов и построение визуализаций
  Prometheus / Grafana   Сбор и визуализация метрик
  Selenoid               Запуск браузеров для UI-тестирования

Версия Kubernetes в текущем окружении --- v1.37.0. Fluent
Bit установлен Helm chart fluent/fluent-bit версии 0.58.3;
используемая версия Fluent Bit --- 5.1.3.

## Предварительные требования

-   Docker Engine;
-   Minikube;
-   kubectl;
-   Helm;
-   Git;
-   Bash (например, Git Bash на Windows).

Проверка инструментов:

``` bash
docker --version
minikube version
kubectl version --client
helm version
git --version
```

Для запуска проекта также нужны локальные конфигурационные файлы и
`.env`, предусмотренные скриптом развёртывания.

## Структура каталогов

```text
infra/kube/
├── .env                              # Локальные переменные
├── fluent-bit-values.yaml            # Values Fluent Bit
├── metrics.txt                       # Сохранённые метрики
├── monitoring-values.yaml            # Values мониторинга
├── nbank-chart/                      # Helm chart приложения NBank
│   ├── Chart.yaml
│   ├── values.yaml
│   ├── files/
│   │   └── browsers.json             # Конфигурация браузеров Selenoid
│   └── templates/
│       ├── backend-deployment.yaml
│       ├── backend-service.yaml
│       ├── frontend-deployment.yaml
│       ├── frontend-service.yaml
│       ├── postgres-headless-service.yaml
│       ├── postgres-service.yaml
│       ├── postgres-statefulset.yaml
│       ├── selenoid-deployment.yaml
│       ├── selenoid-service.yaml
│       ├── selenoid-ui-deployment.yaml
│       └── selenoid-ui-service.yaml
├── README.md
├── run-k8s.sh                        # Скрипт развёртывания Kubernetes
├── spring-monitoring.yaml            # Настройки мониторинга Spring
└── test-scripts/
    └── daily_activity.bash           # Генератор тестовой активности
```

**Назначение основных файлов и каталогов:**

- `run-k8s.sh` — основной скрипт развёртывания Kubernetes-окружения.
- `nbank-chart/` — Helm chart с Deployment, Service и StatefulSet для Backend, Frontend, PostgreSQL и Selenoid.
- `fluent-bit-values.yaml` — настройки Helm-релиза Fluent Bit.
- `monitoring-values.yaml` и `spring-monitoring.yaml` — конфигурация мониторинга.
- `test-scripts/daily_activity.bash` — генерация пользовательской активности для последующего анализа.
- `.env` — локальный файл с настройками и секретами. 

## Запуск Kubernetes-окружения

### 1. Перейти в каталог Kubernetes

Из корня репозитория:

``` bash
cd infra/kube
```

### 2. Проверить локальные настройки

Скрипт `run-k8s.sh` использует `.env`. Проверьте, что файл существует и
содержит необходимые локальные переменные:

``` bash
test -f .env && echo ".env найден" || echo "ОШИБКА: .env не найден"
```

### 3. Запустить развёртывание

``` bash
bash run-k8s.sh
```

### 4. Проверить завершение

``` bash
minikube status
kubectl get nodes
kubectl get pods -A
```

## Проверка состояния кластера

### Узлы и namespaces

``` bash
kubectl get nodes -o wide
kubectl get namespaces
```

### Все Pod

``` bash
kubectl get pods -A -o wide
```

### Сервисы

``` bash
kubectl get svc -A
```

### Deployments и DaemonSets

``` bash
kubectl get deployments -A
kubectl get daemonsets -A
```

### Helm-релизы

``` bash
helm list -A
```

Fluent Bit должен быть установлен в namespace `logging`:

``` bash
helm status fluent-bit -n logging
kubectl get pods -n logging -l app.kubernetes.io/name=fluent-bit
```

## Доступ к сервисам

  Сервис        Локальный адрес             Порт сервиса в Kubernetes
  ------------- ------------------------- ---------------------------
  Frontend      `http://localhost:3000`                            80
  Backend API   `http://localhost:4111`                          4111
  Selenoid      `http://localhost:4444`                          4444
  Selenoid UI   `http://localhost:8080`                          8080
  Prometheus    `http://localhost:3001`                          9090
  Grafana       `http://localhost:3002`                            80

## Логирование: Fluent Bit, Elasticsearch и Kibana

### Проверка Fluent Bit

``` bash
kubectl get pods -n logging
kubectl logs -n logging daemonset/fluent-bit --tail=50
```

Проверка установленной конфигурации:

``` bash
kubectl get configmap fluent-bit -n logging -o yaml
```

### Проверка Elasticsearch

Индекс логов имеет формат:

``` text
nbank-YYYY.MM.DD
```

Например:

``` text
nbank-2026.11.19
```

### Проверка поступления логов Backend

Пример запроса к Elasticsearch из Pod Elasticsearch:

``` bash
kubectl exec -n logging elasticsearch-master-0 -- sh -c \
'curl -sk -u "elastic:$ELASTIC_PASSWORD" \
"https://localhost:9200/nbank-*/_search?pretty" \
-H "Content-Type: application/json" \
-d '\''{
  "size": 5,
  "query": {
    "term": {
      "kubernetes.container_name.keyword": "backend"
    }
  },
  "sort": [
    {"@timestamp": {"order": "desc"}}
  ],
  "_source": [
    "@timestamp",
    "log",
    "kubernetes"
  ]
}'\'''
```

## Поиск логов в Kibana

1.  Откройте Kibana http://localhost:5601

2.  Перейдите в **Stack Management → Data Views**.

3.  Создайте Data View с шаблоном индексов:

    ``` text
    nbank-*
    ```

4.  В качестве временного поля выберите `@timestamp`.

5.  Откройте **Discover**.

6.  Установите нужный временной диапазон.

### KQL-запросы

Только записи Backend:

``` kql
kubernetes.container_name : "backend"
```

## Генерация тестовых данных

Для генерации тестовой активности в проекте предусмотрен скрипт `infra/kube/test-scripts/daily_activity.bash`. Запускайте его из каталога `infra/kube`:

```bash
bash test-scripts/daily_activity.bash
```


## Основные команды

### Kubernetes

``` bash
# Состояние Minikube
minikube status

# Все Pod
kubectl get pods -A

# Сервисы в namespace logging
kubectl get svc -n logging

# События кластера
kubectl get events -A --sort-by=.lastTimestamp

# Подробная информация о Pod
kubectl describe pod <pod-name> -n <namespace>
```

### Backend

``` bash
# Логи Backend
kubectl logs deployment/backend --tail=100

# Логи в реальном времени
kubectl logs deployment/backend -f

# Перезапуск Deployment
kubectl rollout restart deployment/backend

# Статус rollout
kubectl rollout status deployment/backend
```

### Fluent Bit

``` bash
# Pod Fluent Bit
kubectl get pods -n logging -l app.kubernetes.io/name=fluent-bit

# Логи Fluent Bit
kubectl logs -n logging daemonset/fluent-bit --tail=100

# Конфигурация
kubectl get configmap fluent-bit -n logging -o yaml
```

### Helm

``` bash
# Все релизы
helm list -A

# Статус Fluent Bit
helm status fluent-bit -n logging

# Проверка рендеринга values перед установкой
helm template fluent-bit fluent/fluent-bit \
  --version 0.58.3 \
  -n logging \
  -f fluent-bit-values.yaml
```

### Остановка и удаление

Остановить Minikube:

``` bash
minikube stop
```

Удалить кластер Minikube вместе с Kubernetes-ресурсами и данными PVC:

``` bash
minikube delete
```

> `minikube delete` --- удаляет кластер и
> данные, хранящиеся внутри него, включая PVC. Локальные файлы проекта,
> Helm values и манифесты при этом остаются. 

## Устранение неполадок

### Pod не переходит в Running

``` bash
kubectl get pods -A
kubectl describe pod <pod-name> -n <namespace>
kubectl get events -A --sort-by=.lastTimestamp
```

### Backend не запускается или не подключается к PostgreSQL

``` bash
kubectl get pods -n default
kubectl logs deployment/backend --tail=100
kubectl get secrets
kubectl get svc
```

### Fluent Bit не отправляет логи

``` bash
kubectl get pods -n logging
kubectl logs -n logging daemonset/fluent-bit --tail=100
kubectl get configmap fluent-bit -n logging -o yaml
```
### Kibana не показывает документы

1.  Убедитесь, что Data View использует `nbank-*`.
2.  Выберите `@timestamp` как временное поле.
3.  Проверьте наличие документов в Elasticsearch напрямую.

### Helm не найден

Проверьте:

``` bash
helm version
```

Если команда не найдена, установите Helm и убедитесь, что исполняемый
файл доступен через `PATH`. Скрипт развёртывания не сможет установить
Helm charts без Helm CLI.
