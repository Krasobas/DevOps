# Мониторинг и логирование: Prometheus · Grafana · Loki

> **Актуально для 2026 года.** Версии проверены перед написанием:
> Prometheus **3.11.0** (Helm chart **28.14.1**) · Grafana **12.4.2** (Helm chart **10.5.15**) · Loki **6.55.0** (Helm chart) · loki-logback-appender **2.0.3**

---

## 1. Зачем мониторинг и когда он НЕ нужен

### Зачем

Представьте: у вас 10 микросервисов, каждый пишет логи в stdout. Пользователь жалуется, что «что-то сломалось» в 3 часа ночи. Без мониторинга вы:

1. SSH-итесь на серверы по очереди
2. Листаете `journalctl` руками
3. Не знаете, сколько это длилось и было ли это раньше

С мониторингом вы:

1. Открываете Grafana — видите пик ошибок в 02:47
2. Смотрите в Loki — находите `NullPointerException` в сервисе `payments`
3. Понимаете: началось после деплоя `payments:v1.4.2`

### Когда НЕ нужен

Мониторинг — это инфраструктура, которую надо поддерживать. Задайте себе вопросы:

| Ситуация | Решение |
|---|---|
| Один сервис, один сервер, один разработчик | `docker logs`, `journalctl`. Prometheus — оverkill |
| Стартап до Product-Market Fit | Тратьте время на продукт, не на дашборды |
| Внутренний инструмент без SLA | Достаточно `healthcheck` в compose + alert в Uptime Kuma |
| Проект живёт 2 недели | Не нужно |

**Правило:** мониторинг окупается когда у вас >3 сервисов, есть SLA, или на потерю данных/недоступность реагирует бизнес.

---

## 2. Альтернативы и критерии выбора

### Стек для метрик

| Инструмент | Плюсы | Минусы | Когда выбирать |
|---|---|---|---|
| **Prometheus + Grafana** | Open source, K8s-native, огромная экосистема | Retention ограничен диском, нет HA из коробки | Стандарт для K8s |
| **VictoriaMetrics** | Меньше RAM, лучший retention, Drop-in для Prometheus | Меньше экосистемы | Если Prometheus жрёт память |
| **Datadog / NewRelic** | SaaS, ничего не надо настраивать | Дорого, данные у вендора | Если команда маленькая и бюджет есть |
| **Grafana Mimir** | HA Prometheus-совместимый, масштабируется | Сложно в эксплуатации | >1TB/день метрик |

### Стек для логов

| Инструмент | Плюсы | Минусы | Когда выбирать |
|---|---|---|---|
| **Loki + Grafana** | Дешёвый, индексирует только лейблы | LogQL менее мощный чем ES | Основной выбор для K8s |
| **Elasticsearch (ELK/EFK)** | Полнотекстовый поиск, мощные запросы | Жрёт RAM, сложен в эксплуатации | Compliance, аудит, сложный поиск |
| **Grafana Cloud** | SaaS Loki + Mimir + Tempo | Платно выше free tier | Если не хочется управлять хранилищем |

### Четыре золотых сигнала (Google SRE)

Прежде чем выбирать метрики, поймите ЧТО мониторить. Google SRE выделяет:

1. **Latency** — время ответа (P50, P95, P99, не среднее!)
2. **Traffic** — RPS, количество запросов
3. **Errors** — 5xx, exceptions, timeout rate
4. **Saturation** — насыщение: CPU%, memory%, connection pool

Если мониторите только CPU и память — вы мониторите не то.

---

## 3. Архитектура: что понять до установки

### Pull vs Push

Prometheus работает по **pull-модели**: он сам ходит к сервисам и собирает метрики. Сервис должен предоставить endpoint `/metrics`. Это:
- Плюс: Prometheus знает, если сервис недоступен (метрика `up`)
- Плюс: Сервис не знает, кто его мониторит
- Минус: Batch-задачи живут короче, чем интервал скрейпа → нужен Pushgateway

Loki работает по **push-модели**: приложение само отправляет логи в Loki. Нужен либо appender (loki4j), либо агент (Grafana Alloy).

### Кардинальность — главный враг Prometheus

**Кардинальность** = количество уникальных комбинаций лейблов. Это самое важное, что нужно понять про Prometheus.

```
# ПЛОХО: user_id в лейбле → миллионы time series → OOM
http_requests_total{method="GET", user_id="12345"}

# ХОРОШО: user_id в логи, в лейблах только стабильные значения
http_requests_total{method="GET", status="200", endpoint="/api/orders"}
```

Та же проблема в Loki: не делайте лейблами динамические значения (request_id, user_id). Они должны быть в **структурированных метаданных** (structured metadata), не в лейблах.

### Loki: лейблы vs structured metadata vs сообщение

```
Labels (индексируются, кардинальность низкая):
  app=calculator, namespace=prod, pod=calc-7d9f

Structured metadata (не индексируются, но ускоряют поиск):
  level=ERROR, thread=main, traceId=abc123

Message (полнотекстовый поиск):
  "NullPointerException at com.example.CalcService.divide"
```

### LGTM Stack

Grafana Labs продвигает **LGTM**:
- **L**oki — логи
- **G**rafana — визуализация
- **T**empo — distributed tracing  
- **M**imir/Prometheus — метрики

Для учебного проекта мы используем **LGM** (без Tempo, трейсинг — отдельная тема).

---

## 4. Установка в Kubernetes (Docker Desktop)

### Подготовка

```bash
# Проверить что K8s запущен
kubectl get nodes

# Добавить репозитории
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
```

### 4.1 Установка Prometheus

```bash
helm install my-prometheus prometheus-community/prometheus --version 28.14.1
```

> **Что входит в chart:**  
> `prometheus-server` — основной сервер и UI  
> `prometheus-alertmanager` — обработка алертов  
> `prometheus-node-exporter` — метрики хоста (CPU, RAM, диск)  
> `prometheus-kube-state-metrics` — метрики K8s объектов  
> `prometheus-pushgateway` — для batch-задач

Проверяем:
```bash
kubectl get pods
# my-prometheus-server-xxx         2/2  Running
# my-prometheus-alertmanager-xxx   1/1  Running
# my-prometheus-node-exporter-xxx  1/1  Running (возможно падает на Windows — см. Грабли #1)
```

⚠️ **Грабли #1: node-exporter падает на Docker Desktop for Windows**

**Почему:** Docker Desktop создаёт read-only bind mount для `/proc`. Node exporter пытается использовать `MountPropagation=HostToContainer` для этого mount — но Docker Desktop не поддерживает этот режим пробрасывания и контейнер падает.

**Как проявляется:** Pod в `CrashLoopBackOff`, в логах: `failed to set mount propagation`.

**Решение (только для локального dev на Windows):**
```bash
kubectl patch ds my-prometheus-prometheus-node-exporter \
  --type "json" \
  -p '[{"op":"remove","path":"/spec/template/spec/containers/0/volumeMounts/2/mountPropagation"}]'
```

**В продакшне (Linux):** этой проблемы нет. На Linux с настоящим K8s node-exporter работает без патчей.

Открываем Prometheus UI:
```bash
# Только для dev! В продакшне - Ingress или Service типа LoadBalancer
kubectl port-forward svc/my-prometheus-server 9090:80
```
Переходим: http://localhost:9090

⚠️ **Грабли #2: `port-forward` — это не продакшн**

`kubectl port-forward` — инструмент разработчика. В продакшне:
- Соединение рвётся при перезапуске пода
- Нет TLS, нет auth
- Нет High Availability

**Продакшн-решение:** Ingress + TLS (Traefik/nginx) + базовая аутентификация или OAuth (Grafana с LDAP/OAuth).

### 4.2 Установка Grafana

```bash
helm install my-grafana grafana/grafana --version 10.5.15
```

**Пароль admin** — генерируется автоматически. Получить:
```bash
kubectl get secret my-grafana -o jsonpath="{.data.admin-password}" | base64 --decode
```

```bash
kubectl port-forward svc/my-grafana 3000:80
```
Переходим: http://localhost:3000

⚠️ **Грабли #3: данные Grafana теряются при перезапуске пода**

По умолчанию Helm-чарт Grafana не создаёт PersistentVolume — все дашборды, настройки datasource, алерты хранятся в памяти пода. После `helm upgrade` или рестарта — всё исчезает.

**Продакшн-решение 1: Persistence**
```yaml
# values.yaml для grafana
persistence:
  enabled: true
  storageClassName: standard
  size: 5Gi
```

**Продакшн-решение 2: Grafana as Code (правильный путь)**

Дашборды и datasources хранить в Git и применять через provisioning:
```yaml
datasources:
  datasources.yaml:
    apiVersion: 1
    datasources:
      - name: Prometheus
        type: prometheus
        url: http://my-prometheus-server/
        isDefault: true
      - name: Loki
        type: loki
        url: http://my-loki:3100
```

Это — продакшн-паттерн. `port-forward` + ручная настройка datasource — только для знакомства.

---

## 5. Интеграция Spring Boot с Prometheus

### 5.1 Зависимости

`build.gradle.kts`:
```kotlin
implementation("org.springframework.boot:spring-boot-starter-actuator")
implementation("io.micrometer:micrometer-registry-prometheus")
```

### 5.2 Конфигурация

`application.properties`:
```properties
management.endpoints.web.exposure.include=health,info,prometheus
management.endpoint.prometheus.enabled=true
# Не expose всё (*) в продакшне — скрывает внутреннее состояние
```

⚠️ **Грабли #4: `exposure.include=*` в продакшне**

`management.endpoints.web.exposure.include=*` открывает endpoint `/actuator/env` (переменные окружения!), `/actuator/beans`, `/actuator/heapdump`. Это — security issue. Expose только то, что нужно: `health,info,prometheus`.

### 5.3 Сборка и деплой

```bash
./gradlew build
docker build -t your-registry/job4j_devops:v1.0.2 .
docker push your-registry/job4j_devops:v1.0.2
```

В `values.yaml` проекта обновляем версию образа, затем:
```bash
helm upgrade --install job4j-k8s .
```

### 5.4 Аннотации для автодискавери

Prometheus-чарт из prometheus-community настроен на поиск сервисов по аннотациям. Добавляем в `service.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: calculator-service
  annotations:
    prometheus.io/scrape: "true"
    prometheus.io/path: "/actuator/prometheus"
    prometheus.io/port: "8080"
spec:
  type: ClusterIP
  selector:
    app: calculator
  ports:
    - port: 8080
      targetPort: 8080
```

⚠️ **Грабли #5: аннотации `prometheus.io/scrape` работают только с конкретным chart**

Аннотации — это соглашение чарта `prometheus-community/prometheus`. Если вы используете `kube-prometheus-stack` (Prometheus Operator), там нужны **ServiceMonitor** CRD — совершенно другой механизм. Путать их нельзя.

**Продакшн-рекомендация:** Для K8s-кластеров `kube-prometheus-stack` предпочтительнее голого `prometheus-chart` — он даёт оператор, PrometheusRule CRD, готовые ServiceMonitor для стандартных компонентов.

### 5.5 Проверка метрик

```bash
# Проверить что endpoint работает
curl http://localhost/actuator/prometheus | head -20

# В UI Prometheus (Status → Targets) проверить что сервис в состоянии UP
```

---

## 6. PromQL: запросы к Prometheus

Prometheus 3.x (текущая версия) имеет **новый UI** с улучшенным редактором запросов. В меню `Query` появился автокомплит, подсветка синтаксиса и встроенные подсказки по метрикам.

### Ключевые запросы для Spring Boot

```promql
# Использование памяти JVM
jvm_memory_used_bytes{service="calculator-service"}

# P99 latency HTTP запросов (последние 5 минут)
histogram_quantile(0.99,
  rate(http_server_requests_seconds_bucket{service="calculator-service"}[5m])
)

# Количество запросов в секунду
rate(http_server_requests_seconds_count{service="calculator-service"}[1m])

# Количество ошибок 5xx в секунду
rate(http_server_requests_seconds_count{
  service="calculator-service", status=~"5.."
}[1m])

# Сервис UP/DOWN (0 = недоступен, 1 = доступен)
up{service="calculator-service"}

# Количество активных соединений с БД
hikaricp_connections_active{service="calculator-service"}
```

⚠️ **Грабли #6: не используйте `avg()` для latency**

`avg(http_server_requests_seconds_sum / http_server_requests_seconds_count)` — среднее скрывает аутлайеры. Один запрос на 30 секунд + 999 запросов на 1ms = среднее ~30ms, при том что 99.9% пользователей ждали 1ms. Используйте **гистограммы и процентили** (histogram_quantile).

---

## 7. Бизнес-метрики через Micrometer

Системных метрик JVM недостаточно. Нужно знать: сколько заказов обработано? Сколько операций упало с ошибкой? Это — бизнес-метрики.

```java
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Timer;
import org.springframework.stereotype.Service;

@Service
public class CalculatorService {

    private final Counter operationCounter;
    private final Counter divisionByZeroCounter;
    private final Timer operationTimer;

    public CalculatorService(MeterRegistry meterRegistry) {
        // Хорошие имена: namespace.entity.action
        // counter — для событий, которые только растут
        this.operationCounter = Counter.builder("calculator.operations.total")
            .description("Total number of calculator operations")
            .register(meterRegistry);

        this.divisionByZeroCounter = Counter.builder("calculator.errors.total")
            .tag("type", "division_by_zero")
            .description("Calculator errors by type")
            .register(meterRegistry);

        // Timer — для операций с временем выполнения
        this.operationTimer = Timer.builder("calculator.operation.duration")
            .description("Time taken to execute calculator operations")
            .register(meterRegistry);
    }

    public double calculate(double a, double b, Operation op) {
        return operationTimer.record(() -> {
            operationCounter.increment();
            return switch (op) {
                case ADD -> a + b;
                case SUBTRACT -> a - b;
                case MULTIPLY -> a * b;
                case DIVIDE -> {
                    if (b == 0) {
                        divisionByZeroCounter.increment();
                        throw new ArithmeticException("Division by zero");
                    }
                    yield a / b;
                }
            };
        });
    }

    public enum Operation { ADD, SUBTRACT, MULTIPLY, DIVIDE }
}
```

В Grafana найти метрики:
```promql
# Операции в секунду
rate(calculator_operations_total[1m])

# Ошибки деления на ноль в секунду
rate(calculator_errors_total{type="division_by_zero"}[1m])

# P99 время выполнения
histogram_quantile(0.99, rate(calculator_operation_duration_seconds_bucket[5m]))
```

---

## 8. Loki: централизованное логирование

### Зачем Loki, а не ELK

ELK (Elasticsearch + Logstash + Kibana) — полнотекстовая индексация. Loki — индексирует только **лейблы**, логи хранит в сжатых чанках. Это:
- Дешевле по хранилищу (3-10x)
- Дешевле по CPU
- Но: `grep`-запросы по тексту медленнее при большом объёме

Для большинства K8s-проектов Loki — правильный выбор. ELK нужен если: compliance требует полнотекстового поиска, или вы делаете сложную аналитику по содержимому логов.

### 8.1 Установка Loki

Создайте файл `loki-values.yaml`:

```yaml
# loki-values.yaml — актуально для chart 6.55.0
loki:
  auth_enabled: false
  commonConfig:
    replication_factor: 1
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: s3
        schema: v13          # v13 обязателен для Loki 3.x и Structured Metadata
        index:
          prefix: loki_index_
          period: 24h
  pattern_ingester:
    enabled: true
  limits_config:
    allow_structured_metadata: true   # Требует v13 schema
    volume_enabled: true
  ruler:
    enable_api: true

minio:
  enabled: true              # MinIO как S3-совместимое хранилище

deploymentMode: SingleBinary  # Для учебного окружения

singleBinary:
  replicas: 1

# Явно обнуляем все остальные режимы (обязательно!)
backend:
  replicas: 0
read:
  replicas: 0
write:
  replicas: 0
ingester:
  replicas: 0
querier:
  replicas: 0
queryFrontend:
  replicas: 0
queryScheduler:
  replicas: 0
distributor:
  replicas: 0
compactor:
  replicas: 0
indexGateway:
  replicas: 0
bloomCompactor:
  replicas: 0
bloomGateway:
  replicas: 0
```

```bash
helm install my-loki grafana/loki --version 6.55.0 -f loki-values.yaml
```

Проверяем:
```bash
kubectl get pods
# my-loki-0           — основной pod (1/2 или 2/2 — нормально, MinIO стартует)
# my-loki-minio-0     — MinIO для хранения чанков
# my-loki-gateway-xxx — nginx gateway
```

⚠️ **Грабли #7: `my-loki-chunks-cache-0` в Pending**

Чарт включает Memcached (`chunksCache`) по умолчанию. В локальном Docker Desktop не хватает ресурсов. Добавьте в `loki-values.yaml`:

```yaml
chunksCache:
  enabled: false
resultsCache:
  enabled: false
```

⚠️ **Грабли #8: schema v13 обязателен для Loki 3.x**

Loki 3.0+ требует **tsdb store + v13 schema** для Structured Metadata. Если указать v12 — Loki не стартует с ошибкой. В `from` указывайте дату не раньше вашей первой записи лога.

### 8.2 Добавление Loki как datasource в Grafana

В продакшне — через provisioning (yaml). В учебном окружении — через UI:

1. Grafana → Connections → Data sources → Add → Loki
2. URL: `http://my-loki:3100`  
   (Используем K8s DNS — имя сервиса, не IP. При перезапуске DNS резолвится автоматически)
3. Save & Test

### 8.3 Интеграция Spring Boot с Loki

Для отправки логов из Java-приложения в Loki используем **loki4j** — это библиотека, не требующая внешнего агента.

⚠️ **Грабли #9: loki-logback-appender 2.x — полный breaking change конфига**

Версия в оригинальном уроке — `1.6.0`. Актуальная — **`2.0.3`** (январь 2026). Конфиг изменился полностью. Старый код на 1.x работать не будет.

**Было (1.x — УСТАРЕЛО):**
```xml
<!-- НЕ ИСПОЛЬЗОВАТЬ — это 1.x синтаксис -->
<appender name="LOKI" class="com.github.loki4j.logback.Loki4jAppender">
    <http>
        <url>http://localhost:3100/loki/api/v1/push</url>
    </http>
    <format>
        <label>
            <pattern>app=calculator, host=${HOSTNAME}</pattern>
            <structuredMetadataPattern>
                level=%level, thread=%thread
            </structuredMetadataPattern>
        </label>
        <message>
            <pattern>%-5level %logger{20} %msg %ex</pattern>
        </message>
    </format>
</appender>
```

**Стало (2.x — актуально):**
```xml
<!-- ПРАВИЛЬНО — синтаксис 2.x -->
<appender name="LOKI" class="com.github.loki4j.logback.Loki4jAppender">
    <!-- Labels — индексируются. Только стабильные, низкокардинальные значения! -->
    <labels>
        app = calculator
        host = ${HOSTNAME}
    </labels>
    <!-- Structured metadata — не индексируется, но ускоряет поиск. -->
    <!-- В 2.x MDC и KVP добавляются в structured metadata автоматически -->
    <structuredMetadata>
        level = %level
        thread = %thread
        class = %logger{36}
    </structuredMetadata>
    <!-- Сообщение лога -->
    <message>
        <pattern>%-5level [%thread] %logger{36} - %msg%n</pattern>
    </message>
    <http>
        <url>http://localhost:3100/loki/api/v1/push</url>
    </http>
</appender>
```

**Ключевые изменения в 2.x:**
- `<format><label><pattern>` → `<labels>` (верхний уровень, без `<format>`)
- Разделитель — **перенос строки**, не запятая
- `<batch>` — отдельная секция для настроек батчинга
- Требует **Logback 1.5.x** (был 1.4.x)

**Зависимость** `build.gradle.kts`:
```kotlin
implementation("com.github.loki4j:loki-logback-appender:2.0.3")
// Убедитесь что logback-classic >= 1.5.x (транзитивно из Spring Boot 3.x)
```

**Полный `logback-spring.xml`:**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<configuration>
    <!-- Spring profile для prod — разный URL Loki -->
    <springProperty name="LOKI_URL" source="loki.url"
                    defaultValue="http://localhost:3100/loki/api/v1/push"/>

    <appender name="LOKI" class="com.github.loki4j.logback.Loki4jAppender">
        <!-- Только низкокардинальные лейблы! -->
        <labels>
            app = calculator
            env = ${spring.profiles.active:-dev}
        </labels>
        <!-- Динамические данные — в structured metadata (не индексируются) -->
        <structuredMetadata>
            level = %level
            thread = %thread
            class = %logger{36}
            trace_id = %mdc{traceId:-none}
        </structuredMetadata>
        <message>
            <pattern>%-5level [%thread] %logger{36} - %msg%n%ex</pattern>
        </message>
        <http>
            <url>${LOKI_URL}</url>
            <!-- requestTimeoutMs — увеличьте если Loki перегружен -->
        </http>
    </appender>

    <appender name="CONSOLE" class="ch.qos.logback.core.ConsoleAppender">
        <encoder>
            <pattern>%d{yyyy-MM-dd HH:mm:ss} [%thread] %-5level %logger{36} - %msg%n</pattern>
        </encoder>
    </appender>

    <root level="INFO">
        <appender-ref ref="LOKI"/>
        <appender-ref ref="CONSOLE"/>
    </root>
</configuration>
```

### 8.4 Локальный запуск и отладка

Для локальной разработки Loki работает через `port-forward`:
```bash
kubectl port-forward svc/my-loki-gateway 3100:80
```

Запустите приложение — логи сразу идут в Loki.

⚠️ **Грабли #10: `logback-spring.xml` vs `logback.xml`**

Используйте `logback-spring.xml` (с `-spring`), а не `logback.xml`. Это позволяет использовать `<springProperty>` для чтения свойств из `application.properties`. `logback.xml` загружается до Spring Context и `@Value` там не работают.

### 8.5 Запросы LogQL в Grafana

```logql
# Все логи приложения
{app="calculator"}

# Только ERROR
{app="calculator"} | structured_metadata_parser | level = "ERROR"

# Поиск по тексту
{app="calculator"} |= "NullPointerException"

# Счётчик ERROR за последние 5 минут
count_over_time(
  {app="calculator"} | structured_metadata_parser | level = "ERROR"
[5m])
```

---

## 9. AlertManager: алерты на реальные события

### 9.1 Два вида алертов — важно понять разницу

В этом стеке есть **два разных** AlertManager:

1. **Grafana Alerting** (встроенный) — алерты на основе данных datasource (Prometheus, Loki). Настраивается в UI Grafana. Простой в настройке.

2. **Prometheus Alertmanager** — алерты на основе PromQL-правил в самом Prometheus. Более мощный, работает даже когда Grafana недоступна.

**Когда что использовать:**
- **Grafana Alerting** — большинство алертов, если Grafana в центре вашего мониторинга
- **PrometheusRule** — критические алерты на инфраструктуру (Grafana сама может лечь), сложные PromQL-правила

В уроке используем **Grafana Alerting** как более простой для знакомства.

### 9.2 Настройка Telegram-бота

1. Найдите `@BotFather` в Telegram
2. `/newbot` → получите `BOT_TOKEN`
3. Добавьте бота в чат или напишите ему личное сообщение
4. Получите `chat_id`:

```bash
HTTP=$(curl -s -o /tmp/tg_response.json \
  -w "%{http_code}" \
  "https://api.telegram.org/bot<BOT_TOKEN>/getUpdates")

if [ "$HTTP" != "200" ]; then
  echo "ERROR: Telegram API returned $HTTP"
  cat /tmp/tg_response.json
  exit 1
fi

cat /tmp/tg_response.json | python3 -c "
import json, sys
data = json.load(sys.stdin)
for r in data.get('result', []):
    print('chat_id:', r['message']['chat']['id'])
"
```

### 9.3 Contact Point в Grafana

Grafana 12.x UI: **Alerting → Contact points → + Add contact point**

- Type: Telegram
- Bot API Token: ваш токен
- Chat ID: ваш chat_id
- Нажать **Test** — должно прийти тестовое сообщение

### 9.4 Алерт на ERROR в логах

**Alerting → Alert rules → + New alert rule**

**Query (datasource: Loki):**
```logql
count_over_time(
  {app="calculator"} | structured_metadata_parser | level = "ERROR"
[1m])
```

**Conditions:**
- WHEN: last() OF query IS ABOVE 0
- For: 1m (не срабатывает на единичную ошибку)

**Folder:** выберите или создайте папку

**Contact point:** Telegram (созданный выше)

### 9.5 Алерт на недоступность сервиса (Health Check)

⚠️ **Грабли #11: неправильный запрос для health check**

В оригинальном уроке предлагается:
```promql
http_server_requests_seconds_count{status="200", uri="/actuator/health"}
```

Это **не работает** для детектирования падения сервиса. Почему:
- Если сервис упал, Prometheus не может к нему подключиться
- Новых метрик нет — старые значения просто устаревают
- Условие "count > X" не сработает, потому что данных просто нет

**Правильный запрос — метрика `up` от самого Prometheus:**

```promql
# 1 = сервис доступен, 0 = недоступен
up{service="calculator-service"}

# Алерт: сервис недоступен
absent(up{service="calculator-service"} == 1)
```

**Как настроить в Grafana Alerting:**

Query (datasource: Prometheus):
```promql
up{service="calculator-service"}
```

Condition: `WHEN last() IS BELOW 1`

For: `1m` (подождать 1 минуту прежде чем алертить — избегает ложных срабатываний при рестарте)

**Проверка:** остановите приложение, через 1-2 минуты придёт уведомление в Telegram.

---

## 10. Метрики, которые принято мониторить

### JVM-метрики (автоматически из Micrometer)

```promql
# Heap memory used
jvm_memory_used_bytes{area="heap", service="calculator-service"}

# Non-heap (метаспейс, classloader)
jvm_memory_used_bytes{area="nonheap", service="calculator-service"}

# GC pause time — если высокое, это проблема
rate(jvm_gc_pause_seconds_sum[5m])

# Живые потоки
jvm_threads_live_threads{service="calculator-service"}

# Загрузка классов
jvm_classes_loaded_classes
```

### HTTP-метрики

```promql
# RPS по методу и статусу
rate(http_server_requests_seconds_count{service="calculator-service"}[1m])

# P99 latency по endpoint
histogram_quantile(0.99,
  sum(rate(http_server_requests_seconds_bucket{service="calculator-service"}[5m]))
  by (uri, le)
)

# Error rate (5xx / all requests)
sum(rate(http_server_requests_seconds_count{status=~"5.."}[1m]))
/
sum(rate(http_server_requests_seconds_count[1m]))
```

### Метрики БД (HikariCP — автоматически)

```promql
# Активные соединения
hikaricp_connections_active{service="calculator-service"}

# Ожидание соединения — если высокое, пул исчерпан
hikaricp_connections_pending{service="calculator-service"}

# Время ожидания (P99)
histogram_quantile(0.99,
  rate(hikaricp_connection_acquired_nanos_bucket[5m])
) / 1e9
```

### Dashboard: готовые дашборды из Grafana.com

Не нужно строить с нуля. На https://grafana.com/grafana/dashboards/ есть готовые:
- **JVM Micrometer**: ID `4701`
- **Spring Boot Statistics**: ID `6756`
- **HikariCP**: ID `12900`

Импорт: Grafana → Dashboards → Import → вставить ID → выбрать datasource Prometheus.

---

## 11. Диагностика: что делать когда что-то не работает

### Prometheus не видит сервис

```bash
# 1. Проверить Targets в UI
# http://localhost:9090 → Status → Targets

# 2. Проверить что аннотации на Service стоят
kubectl get svc calculator-service -o yaml | grep -A5 annotations

# 3. Проверить что сервис доступен внутри кластера
kubectl run curl --image=curlimages/curl --rm -it -- \
  curl http://calculator-service:8080/actuator/prometheus | head -5

# 4. Проверить scrape_config в Prometheus
# http://localhost:9090 → Status → Configuration → ищем kubernetes-service-endpoints
```

### Loki не получает логи

```bash
# 1. Проверить статус Loki gateway
kubectl logs -l app.kubernetes.io/name=loki -c loki | tail -20

# 2. Проверить connectivity из приложения
kubectl exec deploy/job4j-devops -- \
  curl -v http://my-loki:3100/loki/api/v1/labels

# 3. Проверить логи самого приложения на ошибки loki4j
kubectl logs deploy/job4j-devops | grep -i loki

# 4. В Grafana Explore: убедиться что datasource настроен верно
# {app="calculator"} — должны появиться логи
```

### Grafana Alert не срабатывает

```bash
# Проверить состояние alert rule в Grafana UI
# Alerting → Alert rules → найти правило → смотреть Status

# Если NoData: данные не приходят → проверить datasource и запрос
# Если Error: ошибка в запросе → выполнить запрос в Explore вручную
# Если Normal: условие не выполняется → проверить пороговые значения
```

### Pod в CrashLoopBackOff

```bash
# Последние логи упавшего пода
kubectl logs <pod-name> --previous

# Events по поду
kubectl describe pod <pod-name>

# Статус всех подов в namespace
kubectl get pods --all-namespaces | grep -v Running
```

### HTTP коды ошибок

| Код | Причина | Что проверить |
|---|---|---|
| 404 | Endpoint не найден | `management.endpoints.web.exposure.include` |
| 401/403 | Auth | Actuator security config |
| 503 | Сервис недоступен | Pod running? Service selector? |
| 500 | Ошибка Loki/Prometheus | Логи самого инструмента |

---

## 12. Продакшн vs учебный стенд: что отличается

| Аспект | Учебный стенд | Продакшн |
|---|---|---|
| Доступ к UI | `kubectl port-forward` | Ingress + TLS + Auth (OAuth/LDAP) |
| Данные Grafana | В памяти (теряются) | PVC + Grafana as Code (GitOps) |
| Prometheus retention | Default 15 дней | Явно настроен, возможно VictoriaMetrics |
| Loki хранилище | MinIO в кластере | S3 (AWS/GCS/Azure) или выделенный MinIO |
| Alerting | Grafana Alerting | PrometheusRule CRD + Alertmanager |
| Масштабирование | SingleBinary | SimpleScalable или Distributed |
| Сбор логов K8s | Ручной port-forward | Grafana Alloy (DaemonSet) |
| Secrets | В values.yaml | Kubernetes Secrets + Vault |

### Grafana Alloy — для сбора логов в K8s

> **Важно:** Grafana Agent достиг **End-of-Life 1 ноября 2025 года** и больше не получает обновления. Вместо него — **Grafana Alloy**.

В продакшне логи из K8s собирает не loki4j, а **Grafana Alloy** — агент, запускаемый как DaemonSet и читающий `/var/log/pods`. Loki4j используется для отправки структурированных лог-событий напрямую из Java-кода (дополнение, не замена).

```bash
# Установка Grafana Alloy (для сбора логов всех подов)
helm install alloy grafana/alloy
```

---

## 13. Чеклист продакшена

### Prometheus

- [ ] Явно задан retention (`--storage.tsdb.retention.time=30d`)
- [ ] PersistentVolume для данных
- [ ] Ресурсные лимиты (`resources.limits.memory`)
- [ ] Prometheus UI доступен только за auth
- [ ] Настроены alerting rules (PrometheusRule CRD или `alerting_rules.yml`)
- [ ] Alertmanager настроен с routes и receivers
- [ ] Мониторинг самого Prometheus (`up{job="prometheus"}`)

### Grafana

- [ ] Persistence включён (PVC)
- [ ] Datasources в provisioning (YAML, не ручной ввод)
- [ ] Дашборды в provisioning (GitOps)
- [ ] Auth настроен (LDAP/OAuth, не только admin/admin)
- [ ] Alerting: contact points настроены и протестированы
- [ ] `management.endpoints.web.exposure.include` — не `*`

### Loki

- [ ] Объектное хранилище (S3/GCS), не MinIO в кластере
- [ ] Лейблы — только низкокардинальные (app, env, namespace)
- [ ] `allow_structured_metadata: true` для динамических данных
- [ ] Retention policy настроен
- [ ] Grafana Alloy (DaemonSet) для сбора логов K8s

### Приложение

- [ ] loki4j **2.0.3** (не 1.x)
- [ ] `logback-spring.xml` (не `logback.xml`)
- [ ] В labels только: app, env — не user_id, request_id
- [ ] Бизнес-метрики добавлены (Counter, Timer)
- [ ] Health endpoint работает: `/actuator/health`
- [ ] Actuator protection: не expose `env`, `heapdump` в prod

---

## 14. Задание

### Базовое (обязательно)

1. **Prometheus + Spring Boot:**
   - Установить Prometheus через Helm (chart 28.14.1)
   - Добавить `spring-boot-starter-actuator` + `micrometer-registry-prometheus`
   - Настроить Service annotations для autodiscovery
   - В UI Prometheus проверить что `calculator-service` отображается в Targets
   - Выполнить запрос `jvm_memory_used_bytes{service="calculator-service"}` и показать график

2. **Grafana:**
   - Установить Grafana через Helm (chart 10.5.15)
   - Подключить Prometheus как datasource
   - Создать Dashboard с тремя панелями:
     - JVM Heap память
     - RPS (`rate(http_server_requests_seconds_count[1m])`)
     - Доступность сервиса (`up{service="calculator-service"}`)
   - Сдать скриншот Dashboard

3. **Loki + Spring Boot:**
   - Установить Loki через Helm (chart 6.55.0)
   - Добавить `loki-logback-appender:2.0.3` в проект
   - Написать `logback-spring.xml` с **корректным синтаксисом 2.x**
   - В Grafana Explore показать логи приложения через LogQL
   - Сдать скриншот

4. **Alerting:**
   - Создать Telegram-бота и настроить Contact Point в Grafana
   - Создать алерт на ERROR в логах (LogQL из Loki)
   - Создать алерт на недоступность сервиса (используя `up{...}`, не `http_server_requests_seconds_count`)
   - Проверить: остановить приложение → через 1-2 мин прийти уведомление
   - Сдать скриншот уведомления из Telegram

### Продвинутое ⭐

5. **⭐ Бизнес-метрики:**
   - Добавить `Counter` для каждой операции (ADD, SUBTRACT, MULTIPLY, DIVIDE)
   - Добавить `Timer` для времени выполнения
   - Создать отдельный Dashboard "Business Metrics"
   - Сделать нагрузку через Postman/curl и показать рост на графиках

6. **⭐ Готовый дашборд:**
   - Импортировать JVM Micrometer dashboard (ID 4701) из Grafana.com
   - Объяснить в комментарии: что означает каждая из 5 главных панелей

7. **⭐ Grafana as Code:**
   - Настроить datasource Prometheus через provisioning YAML (не через UI)
   - Убедиться что после `helm upgrade` datasource остаётся настроенным

8. **⭐ PrometheusRule:**
   - Написать PrometheusRule CRD для alertа на `up == 0`
   - Объяснить в чём отличие PrometheusRule от Grafana Alert Rule

---

## 15. OpenTelemetry: единый стандарт для метрик, логов и трейсов

### Зачем OTel и в чём проблема с текущим подходом

В предыдущих главах мы настроили:
- Prometheus **тянет** метрики через `/actuator/prometheus`
- loki4j **пушит** логи через `/loki/api/v1/push`
- Трейсы — вообще нет

Это работает, но у этого подхода есть принципиальная слабость: **нет корреляции**. Когда пользователь получает ошибку, вы видите лог с `NullPointerException` и видите пик ошибок на графике — но не можете напрямую связать конкретный запрос с конкретной трассой выполнения.

**OpenTelemetry решает это:**

1. Единый `trace_id` пронизывает лог, метрику и трейс одного запроса
2. В Grafana: кликаешь на лог-строку с ошибкой → Explore → видишь трейс → видишь какой именно сервис был медленным или упал
3. Один протокол (OTLP) для всего — приложение не знает, куда идут данные

### Три столпа observability (и почему все три нужны вместе)

```
Metrics (Prometheus)    — ЧТО происходит: error rate = 5%
Logs (Loki)             — ЧТО написано: "NPE at CalcService.divide"
Traces (Tempo)          — КАК это произошло: request → service A → DB → timeout
```

Без трейсов в микросервисах вы видите, что ошибка есть, но не видите, в каком именно месте цепочки вызовов и почему.

### Архитектура с OTel Collector

```
┌──────────────────────────────────────┐
│         Spring Boot App              │
│  OTel SDK / Java Agent               │
│  → метрики, логи, трейсы (OTLP)     │
└──────────────┬───────────────────────┘
               │ OTLP (port 4317 gRPC / 4318 HTTP)
               ▼
┌──────────────────────────────────────┐
│       OpenTelemetry Collector        │
│  receivers: otlp                     │
│  processors: batch, memory_limiter   │
│  exporters: prometheus, loki, tempo  │
└──────┬──────────────────┬────────────┘
       │                  │
       ▼                  ▼
  Prometheus            Loki            Tempo
  (метрики)            (логи)          (трейсы)
       │                  │                │
       └──────────────────┴────────────────┘
                          │
                       Grafana
              (единый интерфейс для всего)
```

Ключевое отличие: приложение отправляет **одним каналом** в Collector, Collector уже знает куда что класть. Добавить новый бекенд = добавить exporter в Collector config, не трогать приложение.

### 15.1 Учебный стенд: grafana/otel-lgtm

Grafana Labs выпустила `grafana/otel-lgtm` — Docker-образ, который содержит **всё сразу**: OTel Collector + Prometheus + Loki + Tempo + Pyroscope + Grafana.

> **Важно:** Это **dev/demo образ**. Grafana Labs явно указывает: "intended for development, demo, and testing environments". В продакшне — отдельные компоненты.

#### Нет ли Helm chart?

**Нет, официального Helm chart не существует и не планируется.** Grafana намеренно не делала его — образ задуман как «одна команда, zero config» для dev. Helm добавил бы templates/values и усложнил то, что должно быть тривиальным.

Для K8s есть `k8s/lgtm.yaml` — plain Deployment + Service.

#### Вариант 1: Docker Compose (локальная разработка)

```yaml
# compose.yaml — добавить сервис observability
services:
  observability:
    image: grafana/otel-lgtm:0.11.16  # фиксируйте версию, не latest
    ports:
      - "3000:3000"    # Grafana UI
      - "4317:4317"    # OTLP gRPC
      - "4318:4318"    # OTLP HTTP
      - "9090:9090"    # Prometheus UI
    volumes:
      - otel-lgtm-data:/data    # persist data between restarts
    environment:
      - GF_AUTH_ANONYMOUS_ENABLED=false
    restart: unless-stopped

volumes:
  otel-lgtm-data:
```

#### Вариант 2: Kubernetes через kubectl apply (Docker Desktop + K8s)

```bash
# Применить официальный манифест напрямую из репозитория
kubectl apply -f https://github.com/grafana/docker-otel-lgtm/raw/main/k8s/lgtm.yaml

# Открыть доступ
kubectl port-forward service/lgtm \
  3000:3000 \   # Grafana
  4317:4317 \   # OTLP gRPC
  4318:4318 \   # OTLP HTTP
  9090:9090     # Prometheus
```

Что создаёт этот манифест: один **Deployment** с контейнером `grafana/otel-lgtm` и один **Service**. Данные хранятся в **emptyDir** — при перезапуске пода теряются. Это осознанное решение для dev-среды.

⚠️ **Грабли #12: хотите Helm — оберните сами**

Если очень нужен Helm (например, чтобы управлять версией и переменными единообразно с остальным стеком), `k8s/lgtm.yaml` тривиально оборачивается в chart:

```bash
helm create lgtm-chart
# В templates/: положить содержимое k8s/lgtm.yaml
# В values.yaml: вынести image.tag и нужные порты
```

Но для учебного стенда `kubectl apply -f` полностью достаточен.

⚠️ **Грабли #13: `otel-lgtm:latest` нестабилен**

Образ часто обновляется, `latest` может сломать конфиг. Фиксируйте тег:

```yaml
image: grafana/otel-lgtm:0.11.16
# Актуальные теги: https://hub.docker.com/r/grafana/otel-lgtm/tags
```

Grafana доступна на `http://localhost:3000` (admin/admin).

### 15.2 Интеграция Spring Boot с OTel: два пути

#### Путь 1: Java Agent (zero-code, рекомендуется для Spring Boot 3.x)

**Не нужно менять код приложения.** Agent делает байткод-инструментацию при старте JVM — автоматически трейсирует HTTP-запросы, JDBC, Spring MVC, Kafka, и 150+ библиотек.

Скачать агент:
```bash
curl -L https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/latest/download/opentelemetry-javaagent.jar \
  -o opentelemetry-javaagent.jar
```

Запуск приложения с агентом:
```bash
java -javaagent:opentelemetry-javaagent.jar \
     -Dotel.service.name=calculator \
     -Dotel.exporter.otlp.endpoint=http://localhost:4318 \
     -Dotel.exporter.otlp.protocol=http/protobuf \
     -Dotel.metrics.exporter=otlp \
     -Dotel.logs.exporter=otlp \
     -Dotel.traces.exporter=otlp \
     -jar build/libs/job4j_devops.jar
```

Или через переменные окружения (удобнее для Docker):
```bash
OTEL_SERVICE_NAME=calculator
OTEL_EXPORTER_OTLP_ENDPOINT=http://observability:4318
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
OTEL_METRICS_EXPORTER=otlp
OTEL_LOGS_EXPORTER=otlp
OTEL_TRACES_EXPORTER=otlp
JAVA_TOOL_OPTIONS=-javaagent:/app/opentelemetry-javaagent.jar
```

**В Dockerfile:**
```dockerfile
FROM eclipse-temurin:21-jre-alpine

# Скачиваем агент на этапе сборки образа
ADD https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/latest/download/opentelemetry-javaagent.jar \
    /app/opentelemetry-javaagent.jar

COPY build/libs/job4j_devops.jar /app/app.jar

# Агент подключается автоматически через JAVA_TOOL_OPTIONS
ENV JAVA_TOOL_OPTIONS="-javaagent:/app/opentelemetry-javaagent.jar"
ENV OTEL_SERVICE_NAME="calculator"
ENV OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf"
# OTEL_EXPORTER_OTLP_ENDPOINT задаётся через compose environment

ENTRYPOINT ["java", "-jar", "/app/app.jar"]
```

**В compose.yaml:**
```yaml
services:
  calculator:
    build: .
    environment:
      OTEL_EXPORTER_OTLP_ENDPOINT: http://observability:4318
      OTEL_METRICS_EXPORTER: otlp
      OTEL_LOGS_EXPORTER: otlp
      OTEL_TRACES_EXPORTER: otlp
    depends_on:
      - observability
```

⚠️ **Грабли #14: конфликт loki4j и OTel logs exporter**

Если вы переходите с loki4j на OTel Agent для логов — уберите loki4j appender из `logback-spring.xml`. Иначе логи будут дублироваться: один раз через loki4j, второй раз через OTel Agent.

**Правило:** При использовании OTel Java Agent — loki4j не нужен. Agent сам перехватывает Logback и отправляет логи через OTLP.

#### Путь 2: Micrometer + OTLP (Spring Boot 3.x, code-based)

Если не хотите агент (например, native image), можно отправлять метрики через OTLP прямо из Micrometer:

`build.gradle.kts`:
```kotlin
implementation("org.springframework.boot:spring-boot-starter-actuator")
implementation("io.micrometer:micrometer-registry-otlp")  // вместо micrometer-registry-prometheus
// Трейсы через Micrometer Tracing:
implementation("io.micrometer:micrometer-tracing-bridge-otel")
implementation("io.opentelemetry:opentelemetry-exporter-otlp")
```

`application.properties`:
```properties
management.otlp.metrics.export.url=http://localhost:4318/v1/metrics
management.otlp.metrics.export.step=10s
management.tracing.sampling.probability=1.0
management.otlp.tracing.endpoint=http://localhost:4318/v1/traces
spring.application.name=calculator
```

> **Когда выбирать какой путь:**  
> Java Agent → стандартный случай Spring Boot 3.x, нет GraalVM native  
> Micrometer OTLP → GraalVM native image, или уже есть другой Java agent  
> Spring Boot 4.x → `spring-boot-starter-opentelemetry` (появился в SB 4.0, ноябрь 2025)

### 15.3 Что видно в Grafana после интеграции

После запуска приложения с OTel Agent и `otel-lgtm`:

**Explore → Loki:** логи с автоматическим `trace_id` в structured metadata
```logql
{service_name="calculator"} | json | level = "ERROR"
```

**Explore → Tempo:** поиск трейсов
```
Service: calculator
Duration: > 100ms
```

**Killer feature — корреляция:**
1. В Loki находите строку с ошибкой
2. Видите `trace_id=abc123` → кликаете → Grafana открывает Tempo
3. Видите полный трейс: какой HTTP-запрос, какой SQL, сколько времени на каждом шаге
4. Если несколько сервисов — видите весь distributed trace через все микросервисы

### 15.4 OTel Collector для продакшна

В продакшне `otel-lgtm` не используют. Нужен отдельный OTel Collector.

**Минимальный `otel-collector-config.yaml`:**

```yaml
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318

processors:
  batch:
    timeout: 1s
    send_batch_size: 1024
  memory_limiter:
    limit_mib: 512
    check_interval: 1s

exporters:
  prometheus:
    endpoint: "0.0.0.0:8889"
  loki:
    endpoint: http://loki:3100/loki/api/v1/push
  otlp/tempo:
    endpoint: http://tempo:4317
    tls:
      insecure: true

service:
  pipelines:
    metrics:
      receivers: [otlp]
      processors: [memory_limiter, batch]
      exporters: [prometheus]
    logs:
      receivers: [otlp]
      processors: [memory_limiter, batch]
      exporters: [loki]
    traces:
      receivers: [otlp]
      processors: [memory_limiter, batch]
      exporters: [otlp/tempo]
```

⚠️ **Грабли #15: OTel Collector без `memory_limiter` = OOM в продакшне**

Без `memory_limiter` Collector накапливает данные в памяти при пиковой нагрузке и умирает с OOM. `memory_limiter` — обязательный processor в продакшне.

### 15.5 OTel vs Prometheus scrape: что выбрать

| Критерий | Prometheus scrape | OTel OTLP |
|---|---|---|
| Зрелость | Proven, 10+ лет | Быстро зреет, CNCF стандарт |
| Трейсы | Нет | Да |
| Корреляция logs/metrics/traces | Нет | Да |
| Сложность настройки | Проще | Collector нужен |
| Кардинальность контроль | В Prometheus | В Collector (processor) |
| Существующая инфраструктура | Если уже есть | Если с нуля |

**Рекомендация 2026:** для новых проектов — OTel. Для существующих с Prometheus — постепенная миграция или гибрид (Micrometer умеет отправлять и в Prometheus scrape, и OTLP одновременно).

### 15.6 Задание: OTel

**Базовое:**
1. Добавить `grafana/otel-lgtm` в compose.yaml
2. Запустить Spring Boot приложение с OTel Java Agent
3. В Grafana Explore → Tempo — найти трейс HTTP-запроса к `/actuator/health`
4. В Grafana Explore → Loki — найти лог с `trace_id` и перейти в Tempo по нему
5. Сдать скриншот: лог + трейс одного запроса

**Продвинутое ⭐:**
6. ⭐ Написать кастомный span через OTel API для метода `calculate()`:
   ```java
   Span span = tracer.spanBuilder("calculator.calculate")
       .setAttribute("operation", op.name())
       .startSpan();
   ```
7. ⭐ Настроить sampling: в dev — 100%, в prod — 10% (`OTEL_TRACES_SAMPLER=parentbased_traceidratio`, `OTEL_TRACES_SAMPLER_ARG=0.1`)
8. ⭐ Написать OTel Collector config с тремя pipeline (metrics/logs/traces) и объяснить зачем `memory_limiter`

---

## 16. Tempo: распределённая трассировка

### Зачем нужны трейсы

У вас есть метрики (error rate = 5%) и логи (`NPE at PaymentService`). Но вы не понимаете:
- Какой именно HTTP-запрос упал?
- Он шёл через 3 сервиса — на каком из них зависание?
- Почему P99 latency = 4 секунды, хотя P50 = 50ms?

**Distributed tracing** отвечает на эти вопросы. Он показывает путь конкретного запроса через все сервисы системы — с временем на каждом шаге.

### Концепции: span и trace

```
Trace (один запрос целиком):
├── [ROOT] HTTP GET /api/orders          0ms → 820ms
│   ├── [SPAN] OrderService.validate     5ms → 12ms
│   ├── [SPAN] DB SELECT orders          15ms → 810ms  ← вот где 800ms
│   └── [SPAN] HTTP GET /api/users       12ms → 20ms
```

- **Span** — атомарная единица работы (один вызов метода, один SQL-запрос, один HTTP-запрос). Содержит: сервис, операция, начало, длительность, атрибуты, статус.
- **Trace** — дерево из spans, связанных `trace_id`. Показывает полный путь запроса.
- **Root span** — верхний span в дереве (обычно входящий HTTP-запрос).

### Версии

- **Grafana Tempo** app: **2.10** (март 2026)
- **Helm chart** `grafana/tempo`: **1.24.4** (single binary)
- Лицензия: **AGPL-3.0** (важно для коммерческого использования)

> ⚠️ **Tempo и Pyroscope распространяются под AGPL-3.0**, не Apache-2.0. Это значит: если вы встраиваете их в коммерческий продукт — нужна лицензия или использование через API. Для внутренней инфраструктуры ограничений нет.

### 16.1 Установка Tempo (K8s без otel-lgtm)

Если используете `otel-lgtm` — Tempo уже внутри, установка не нужна. Для отдельного K8s:

```bash
helm install my-tempo grafana/tempo --version 1.24.4
```

Минимальный `tempo-values.yaml`:
```yaml
tempo:
  storage:
    trace:
      backend: local    # для учебного стенда; prod: s3/gcs/azure
      local:
        path: /var/tempo/traces

  # Принимаем трейсы в OTLP формате (от OTel Collector/Agent)
  receivers:
    otlp:
      protocols:
        grpc:
          endpoint: 0.0.0.0:4317
        http:
          endpoint: 0.0.0.0:4318

persistence:
  enabled: true
  size: 5Gi
```

⚠️ **Грабли #16: порт Tempo изменился в 2.8**

До Tempo 2.8 дефолтный `http_listen_port` был **80**. С 2.8 — **3200**. Если видите в старых инструкциях адрес `http://tempo:80` — он устарел. Актуальный: `http://tempo:3200`.

### 16.2 Добавление Tempo в Grafana

Через UI: Connections → Data Sources → Add → Tempo → URL: `http://my-tempo:3200`

Через provisioning (правильный путь):
```yaml
datasources:
  datasources.yaml:
    apiVersion: 1
    datasources:
      - name: Tempo
        type: tempo
        url: http://my-tempo:3200
        jsonData:
          # Корреляция Tempo ↔ Loki: кликаешь на span → видишь логи
          tracesToLogsV2:
            datasourceUid: loki
            filterByTraceID: true
            filterBySpanID: true
          # Корреляция Tempo ↔ Prometheus
          tracesToMetrics:
            datasourceUid: prometheus
          # Поиск сервисов
          serviceMap:
            datasourceUid: prometheus
```

### 16.3 TraceQL — запросы к трейсам

TraceQL — язык запросов Tempo, вдохновлённый PromQL и LogQL. Доступен в Grafana Explore → Tempo.

```traceql
# Все трейсы сервиса calculator с ошибкой
{ .service.name = "calculator" && status = error }

# Трейсы дольше 1 секунды
{ duration > 1s }

# Конкретный трейс по ID
{ traceID = "abc123def456" }

# Span с SQL-запросом дольше 500ms
{ span.db.system = "postgresql" && duration > 500ms }

# Трейсы где был вызов конкретного метода
{ .service.name = "calculator" && name = "calculator.calculate" }
```

Grafana 12.x: используйте **Traces Drilldown** (`Explore → Drilldown → Traces`) — queryless интерфейс для анализа трейсов без знания TraceQL.

### 16.4 Killer feature: корреляция Loki → Tempo

Это работает **автоматически** если:
1. OTel Java Agent отправляет трейсы в Tempo
2. OTel Agent инжектирует `trace_id` в логи (через MDC)
3. В Grafana datasource Loki настроен `derivedFields`

Настройка в datasource Loki (через provisioning):
```yaml
- name: Loki
  type: loki
  url: http://my-loki:3100
  jsonData:
    derivedFields:
      - name: TraceID
        matcherRegex: "trace_id=(\\w+)"  # regex для извлечения trace_id из лога
        url: "$${__value.raw}"
        datasourceUid: tempo             # uid datasource Tempo
```

Результат: в Grafana Explore → Loki у каждого лога с `trace_id` появляется кнопка **"Tempo"** → кликаете → открывается трейс.

### 16.5 Семплирование (Sampling) — важно для продакшна

OTel Java Agent по умолчанию записывает **100% трейсов**. В продакшне это неприемлемо — огромный объём данных, нагрузка на Tempo.

**Tail-based sampling** (рекомендуется для продакшна):

```yaml
# В OTel Collector config
processors:
  tail_sampling:
    decision_wait: 10s
    policies:
      - name: errors-policy
        type: status_code
        status_code: { status_codes: [ERROR] }  # все ошибки
      - name: slow-policy
        type: latency
        latency: { threshold_ms: 1000 }          # запросы > 1s
      - name: probabilistic-policy
        type: probabilistic
        probabilistic: { sampling_percentage: 5 } # 5% остального
```

**Head-based sampling** (проще, меньше гибкости):
```bash
# В переменных окружения приложения
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=0.1   # 10%
```

Для учебного стенда — 100% нормально. Для продакшна — tail sampling в Collector.

---

## 17. Pyroscope: непрерывное профилирование

### Зачем нужно профилирование и чем оно отличается от метрик

Метрики говорят: CPU usage = 80%. Но не говорят: **какой именно код** потребляет эти 80%.

**Continuous profiling** показывает: `CalcService.divide()` → `BigDecimal.divide()` → 73% CPU-времени. Вот где бутылочное горлышко, вплоть до строки кода.

Это **четвёртый столп observability** (после метрик, логов, трейсов), хотя часто его не включают в базовый стек. Pyroscope — ответ Grafana Labs на этот вопрос.

### Версии

- **Grafana Pyroscope** app: **1.20.3** (8 апреля 2026)
- **Helm chart** `grafana/pyroscope`: **1.20.3**
- Лицензия: сервер **AGPL-3.0**, клиентские SDK — **Apache-2.0**

### 17.1 Как читать flame graph

```
█████████████████████████████████████   CalcService.handleRequest()  (ширина = % CPU)
████████████████████████░░░░░░░░░░░░░   CalcService.divide()
████████████                             BigDecimal.divide()
```

- Ось X = доля CPU-времени (не время выполнения по стене!)
- Ось Y = стек вызовов (снизу — ближе к main, сверху — ближе к листьям)
- **Широкий прямоугольник** = эта функция потребляет много CPU
- **Плоская вершина** (нет детей занимающих ширину) = время уходит именно здесь, не в вызываемых функциях

Смотрите на **широкие плоские вершины** — это ваши горячие точки.

### 17.2 Установка Pyroscope (K8s без otel-lgtm)

Если используете `otel-lgtm` — Pyroscope уже внутри. Для отдельного K8s:

```bash
helm install my-pyroscope grafana/pyroscope --version 1.20.3
```

Минимальный `pyroscope-values.yaml`:
```yaml
pyroscope:
  components:
    querier:
      replicas: 1
    distributor:
      replicas: 1
    ingester:
      replicas: 1

persistence:
  enabled: true
  size: 5Gi
```

### 17.3 Интеграция Java-приложения с Pyroscope

#### Способ 1: OTel Java Agent + JFR (рекомендуется)

Если вы уже используете OTel Java Agent — профилирование через JFR можно включить без дополнительных зависимостей. Agent умеет собирать CPU-профили через Java Flight Recorder.

```bash
java -javaagent:opentelemetry-javaagent.jar \
     -Dotel.service.name=calculator \
     -Dotel.exporter.otlp.endpoint=http://localhost:4318 \
     # JFR profiling (экспериментально в Agent)
     -Dotel.javaagent.experimental.profiling.enabled=true \
     -jar app.jar
```

#### Способ 2: Pyroscope Java SDK (явная интеграция)

`build.gradle.kts`:
```kotlin
implementation("io.pyroscope:agent:0.14.0")
```

В точке входа приложения:
```java
import io.pyroscope.javaagent.PyroscopeAgent;
import io.pyroscope.javaagent.config.Config;
import io.pyroscope.javaagent.EventType;

// В SpringApplication.run() ПЕРЕД стартом
PyroscopeAgent.start(
    new Config.Builder()
        .setApplicationName("calculator")
        .setProfilingEvent(EventType.ITIMER)     // CPU
        .setProfilingAlloc("512k")               // Memory allocation
        .setServerAddress("http://pyroscope:4040")
        .setLabels(Map.of(
            "env", "dev",
            "version", "1.0.0"
        ))
        .build()
);
SpringApplication.run(CalcApplication.class, args);
```

#### Способ 3: Grafana Alloy + eBPF (zero-code для K8s)

Grafana Alloy может собирать профили **без изменений в коде** через eBPF. Работает для Java, Python, Go, Node.js. Требует Linux kernel 5.8+.

```yaml
# alloy-values.yaml
alloy:
  configMap:
    content: |
      pyroscope.write "default" {
        endpoint {
          url = "http://pyroscope:4040"
        }
      }
      
      pyroscope.java "java_pods" {
        targets = discovery.kubernetes.pods.targets
        forward_to = [pyroscope.write.default.receiver]
        profiling_config {
          profile_cpu { enabled = true }
          profile_alloc { enabled = true }
        }
      }
      
      discovery.kubernetes "pods" {
        role = "pod"
        namespaces { names = ["default"] }
        selectors {
          role  = "pod"
          label = "app.kubernetes.io/part-of=job4j"
        }
      }
```

### 17.4 Добавление Pyroscope в Grafana

Через provisioning:
```yaml
- name: Pyroscope
  type: grafana-pyroscope-datasource
  url: http://my-pyroscope:4040
  jsonData:
    minStep: "15s"
```

В Grafana Explore → Profiles: выбираете сервис, тип профиля (CPU/Memory/Goroutines), временной диапазон — видите flame graph.

### 17.5 Корреляция Pyroscope ↔ Tempo: trace profiling

Самое мощное — профили привязаны к конкретным трейсам. Если в Tempo видите медленный трейс, можно открыть профиль именно за этот период и найти горячий код.

В Grafana: открыли медленный трейс в Tempo → кнопка "Profiles" → Pyroscope показывает flame graph за время этого трейса.

Для этого нужно чтобы SDK/Agent инжектировал `profile.id` в трейс. OTel Agent делает это автоматически при использовании Pyroscope SDK вместе с OTel.

---

## 18. Полная картина: 5 столпов observability

После изучения всего курса у вас должна сложиться следующая картина:

```
                    ┌─────────────────────────────────────────────────────┐
                    │                  Spring Boot App                     │
                    │   OTel Java Agent (auto-instrumentation)             │
                    │   + Pyroscope SDK (profiling)                        │
                    └──────────────────────┬──────────────────────────────┘
                                           │ OTLP (4318)
                                           ▼
                    ┌─────────────────────────────────────────────────────┐
                    │            OpenTelemetry Collector                   │
                    │  receivers: otlp                                     │
                    │  processors: batch, memory_limiter, tail_sampling    │
                    │  exporters: prometheus, loki, tempo, pyroscope       │
                    └──────┬───────────┬──────────────┬────────────────────┘
                           │           │              │
            ┌──────────────┘   ┌───────┘      ┌──────┘
            ▼                  ▼              ▼
       Prometheus            Loki          Tempo         Pyroscope
       (метрики)            (логи)       (трейсы)       (профили)
            │                  │              │              │
            └──────────────────┴──────────────┴──────────────┘
                                      │
                                   Grafana
                         Единый интерфейс для всего
                    (Explore / Dashboards / Alerts / Drilldown)
```

| Сигнал | Инструмент | Вопрос | Когда смотреть |
|---|---|---|---|
| **Метрики** | Prometheus | *Что* происходит? Error rate, latency | Дашборды, алерты |
| **Логи** | Loki | *Что написано?* NPE, stack trace | При расследовании алерта |
| **Трейсы** | Tempo | *Как* это произошло? Через какие сервисы? | Медленные/упавшие запросы |
| **Профили** | Pyroscope | *Где* тратится CPU/память? | Оптимизация, capacity planning |
| **Алерты** | Grafana Alerting | *Когда* реагировать? | Проактивно, не реактивно |

### Рабочий процесс расследования инцидента (SRE workflow)

```
1. Grafana Alert: "calculator latency P99 > 2s" (Prometheus → AlertManager)
                    ↓
2. Дашборд: видим пик latency в 14:37, затронуто 20% запросов
                    ↓
3. Loki Explore: {app="calculator"} | level="ERROR" → находим "timeout connecting to DB"
                    ↓
4. Tempo: по trace_id из лога → видим span "DB SELECT" = 1800ms (обычно 50ms)
                    ↓
5. Pyroscope: flame graph за 14:35-14:40 → "ConnectionPool.acquire()" = 60% CPU
                    ↓
6. Вывод: connection pool исчерпан, запросы ждут свободного соединения
   Решение: увеличить hikari.maximum-pool-size или оптимизировать запрос
```

Это и есть цель: не угадывать, а **находить root cause за минуты**.

---

## 19. Задание: Tempo и Pyroscope

### Базовое

1. **Tempo:**
   - Убедиться что `otel-lgtm` запущен и OTel Agent активен
   - В Grafana → Explore → Tempo: найти любой трейс для `calculator`
   - Найти самый медленный span в трейсе
   - Настроить корреляцию Loki → Tempo (derivedFields)
   - Сдать скриншот: трейс в Tempo + переход к нему из лога в Loki

2. **Pyroscope:**
   - В Grafana → Explore → Profiles: открыть CPU flame graph для `calculator`
   - Нагрузить приложение через Postman (10+ запросов к `/api/calc`)
   - Найти на flame graph самую широкую функцию
   - Сдать скриншот flame graph

### Продвинутое ⭐

3. **⭐ TraceQL:**
   - Написать запрос: все трейсы где duration > 200ms
   - Написать запрос: трейсы с ошибкой для сервиса calculator
   - Объяснить разницу между `status = error` и `status = unset`

4. **⭐ Sampling:**
   - Настроить head-based sampling 50% в OTel Agent (`OTEL_TRACES_SAMPLER_ARG=0.5`)
   - Проверить что количество трейсов в Tempo уменьшилось вдвое
   - Объяснить: почему tail-based sampling лучше head-based для продакшна?

5. **⭐ Pyroscope SDK:**
   - Добавить Pyroscope Java SDK в Spring Boot проект
   - Убедиться что flame graph показывает методы вашего кода (не только JDK)
   - Нагрузить метод `calculate()` через loop, найти его на flame graph
