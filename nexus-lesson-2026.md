# Урок: Nexus Repository Community Edition в 2026 году — бинарные артефакты как первый класс

*Написано с позиции tech lead'а, который не просто знает теорию, но прошёл через все грабли на реальном продакшене. Каждый подводный камень здесь — это реальная боль. Читайте внимательно.*

---

## Зачем нужен Nexus, если есть Docker Hub и Maven Central?

**Docker Hub** — публичный реестр с rate limiting на бесплатном плане. Всё что вы туда пушите — публично или стоит денег. В корпоративной среде публиковать внутренние образы в интернет неприемлемо.

**Maven Central** — публичный репозиторий для open-source. Чтобы опубликовать туда — нужна верификация, домен, строгие требования к метаданным. Для внутренних артефактов не подходит.

**Nexus решает другое:**
- Приватное хранилище JAR, WAR, Docker-образов, npm-пакетов, Helm-чартов
- Прокси-кеш для внешних репозиториев — Maven Central лёг, ваш CI продолжает работать
- Контроль версий и политики retention
- Единая точка входа для всех типов артефактов

### Альтернативы в 2026 году

| Инструмент | Форматы | Когда выбирать |
|---|---|---|
| **Nexus Community Edition** | Maven, Docker, npm, PyPI, Helm, Raw, Cargo, Composer | Self-hosted, бесплатно, всеядный |
| **JFrog Artifactory OSS** | Те же + шире | Богаче UI и фичи |
| **Harbor** | Docker, Helm | Только Docker/Helm с security scanning |
| **GitHub/GitLab Packages** | Docker, Maven, npm, PyPI | Если весь процесс уже там |
| **AWS ECR + CodeArtifact** | Docker + Maven/npm/PyPI | Если на AWS |

---

## Архитектура: три типа репозиториев

Это самая важная концепция. Без неё всё остальное не имеет смысла.

```
┌──────────────────────────────────────────────────────────┐
│                    GROUP repository                       │
│           (единая точка чтения для клиентов)             │
│                      maven-public                         │
└─────────────┬───────────────────────┬────────────────────┘
              │                       │
   ┌──────────▼──────┐     ┌──────────▼──────────┐
   │  HOSTED repo    │     │    PROXY repo        │
   │  maven-releases │     │  maven-central-proxy │
   │  maven-snapshots│     │  gradle-plugins-proxy│
   │  docker-hosted  │     │  (кеш внешних        │
   │  (ваши артефак- │     │   репозиториев)      │
   │   ты)           │     │                      │
   └─────────────────┘     └──────────────────────┘
```

- **Hosted** — куда вы пушите свои артефакты
- **Proxy** — кеш для внешних репозиториев
- **Group** — объединяет hosted + proxy в одном URL

**Правило:** разработчики и CI/CD всегда читают из **Group**. Публикуют только в **Hosted**. Это единственная правильная схема.

> ⚠️ **Критический подводный камень:** если не создать `maven-public` (group) репозиторий — Gradle не сможет скачивать зависимости через Nexus даже если все остальные репозитории созданы. Group — это обязательный элемент, не опциональный.

### Как Nexus работает как Maven репозиторий — механизм под капотом

Если вы видите что в `maven-public` "появились" зависимости которые вы не загружали — это не магия, это прокси в действии.

**Жизненный цикл запроса зависимости:**

```
Твой проект                    Nexus                      Интернет
    │                            │                            │
    │── запрос spring-boot ──→   │                            │
    │                            │── есть в кеше? ──→ НЕТ    │
    │                            │── запрос ─────────────────→│
    │                            │←─ скачал ─────────────────│
    │                            │── сохранил в кеш           │
    │←─ отдал артефакт ──────────│                            │
    │                            │                            │
    │── тот же запрос ───────→   │                            │
    │                            │── есть в кеше? ──→ ДА     │
    │←─ отдал из кеша ───────────│                            │
```

Первый запрос любой зависимости — Nexus скачивает из Maven Central и кеширует. Все последующие сборки берут из Nexus без обращения в интернет. Именно поэтому зависимости "появляются" в `maven-public` сами — их туда кладёт прокси при первом запросе.

**Как Group ищет артефакт:**

```
Запрос к maven-public (группа)
    │
    ├── 1. Ищет в maven-releases   → твои release артефакты
    ├── 2. Ищет в maven-snapshots  → твои snapshot артефакты
    └── 3. Ищет в maven-central-proxy → кеш Maven Central
              └── если нет в кеше → запрос в интернет → кеширует → отдаёт
```

Поэтому в `build.gradle.kts` достаточно одного URL — Group сам разберётся откуда брать:

```kotlin
repositories {
    maven {
        url = uri("${env.NEXUS_URL.value}/repository/maven-public/")
        credentials {
            username = env.NEXUS_USERNAME.value
            password = env.NEXUS_PASSWORD.value
        }
    }
}
```

**Куда попадает ваш артефакт при `./gradlew publish`:**

```kotlin
version = "1.0.3"           // → публикуется в maven-releases
version = "1.0.3-SNAPSHOT"  // → публикуется в maven-snapshots
```

После публикации артефакт автоматически доступен через `maven-public` для других проектов:

```
Разработчик А                    Nexus                  Разработчик Б
publishes DevOps-1.0.3 ──→  maven-releases
                                   ↓
                            maven-public  ←── implementation("ru.job4j:DevOps:1.0.3")
```

---

## Установка: Dockerfile с автоматической инициализацией

Вместо ручной настройки через UI или отдельных init-контейнеров — один Dockerfile который при старте автоматически меняет пароль, создаёт репозитории и пользователей.

> **Почему не просто `sonatype/nexus3` образ?** Nexus не поддерживает передачу пароля через env переменную как PostgreSQL (`POSTGRES_PASSWORD`). Нужен кастомный entrypoint.

> **Почему не отдельные init-контейнеры?** При использовании `--no-deps` в Makefile или `curlimages/curl` контейнеров — `depends_on: condition: service_healthy` игнорируется, и init стартует раньше чем Nexus готов принимать запросы. Curl падает с кодом 7 (connection refused). Всё в одном контейнере — надёжнее.

### Структура проекта

```
nexus-server/
├── Dockerfile
├── entrypoint.sh        # запускает Nexus + все скрипты последовательно
├── setup-repos.sh       # создаёт Maven репозитории
├── setup-user.sh        # создаёт пользователя с правами
└── setup-docker-repo.sh # создаёт Docker репозиторий
```

### `nexus-server/Dockerfile`

```dockerfile
FROM sonatype/nexus3:3.91.0

USER root

# С версии 3.91.0 образ базируется на Alpine Linux (раньше был UBI/CentOS)
# Alpine не имеет bash — используем только sh во всех скриптах
# python3 нужен для читаемого JSON вывода при отладке
RUN microdnf install -y curl python3 2>/dev/null || \
    apk add --no-cache curl python3 2>/dev/null || \
    true

COPY entrypoint.sh /entrypoint.sh
COPY setup-repos.sh /setup-repos.sh
COPY setup-user.sh /setup-user.sh
COPY setup-docker-repo.sh /setup-docker-repo.sh

RUN chmod +x /entrypoint.sh /setup-repos.sh /setup-user.sh /setup-docker-repo.sh

USER nexus

ENTRYPOINT ["/entrypoint.sh"]
```

### `nexus-server/entrypoint.sh`

```sh
#!/bin/sh
set -e

# Запускаем Nexus в фоне — контейнер живёт пока жив этот процесс
/opt/sonatype/nexus/bin/nexus run &
NEXUS_PID=$!

echo "Ждём готовности Nexus..."
until curl -sf "http://localhost:8081/service/rest/v1/status" >/dev/null 2>&1; do
  sleep 5
done
echo "Nexus готов"

# Меняем временный пароль только при первом старте
# Nexus сам удаляет admin.password после успешной смены
if [ -f /nexus-data/admin.password ]; then
  TEMP_PASS=$(cat /nexus-data/admin.password)
  curl -sf \
    -u "admin:${TEMP_PASS}" \
    -X PUT "http://localhost:8081/service/rest/v1/security/users/admin/change-password" \
    -H "Content-Type: text/plain" \
    -d "${NEXUS_ADMIN_PASSWORD}"
  echo "Пароль admin изменён"
fi

# Передаём переменные в каждый скрипт явно — не полагаемся на наследование env
NEXUS_URL="http://localhost:8081" \
NEXUS_ADMIN_USER="admin" \
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASSWORD}" \
  sh /setup-repos.sh

NEXUS_URL="http://localhost:8081" \
NEXUS_ADMIN_USER="admin" \
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASSWORD}" \
NEXUS_PUBLISH_USER="${NEXUS_USERNAME}" \
NEXUS_PUBLISH_PASSWORD="${NEXUS_PASSWORD}" \
  sh /setup-user.sh

NEXUS_URL="http://localhost:8081" \
NEXUS_ADMIN_USER="admin" \
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASSWORD}" \
  sh /setup-docker-repo.sh

# Возвращаем управление Nexus процессу
wait $NEXUS_PID
```

---

## Скрипты инициализации

> ⚠️ **Грабли про curl -sf:** Паттерн `curl -sf ... || echo "уже существует"` — антипаттерн. `-f` заставляет curl завершаться с ошибкой при любом HTTP 4xx/5xx, и `||` проглатывает реальную причину. Всегда сохраняйте HTTP код отдельно и проверяйте его явно.

### `nexus-server/setup-repos.sh`

```sh
#!/bin/sh
# Используем sh — не bash. Alpine не имеет bash.
set -e

NEXUS_URL="${NEXUS_URL:-http://localhost:8081}"
NEXUS_ADMIN_USER="${NEXUS_ADMIN_USER:-admin}"
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASS:-changeme}"

create_repo() {
  endpoint=$1
  payload=$2
  name=$3
  echo "→ Создаём ${name}..."
  HTTP=$(curl -s -o /tmp/r.json -w "%{http_code}" \
    -u "${NEXUS_ADMIN_USER}:${NEXUS_ADMIN_PASS}" \
    -H "Content-Type: application/json" \
    -X POST "${NEXUS_URL}/service/rest/v1/repositories/${endpoint}" \
    -d "${payload}")
  case "$HTTP" in
    200|201|204) echo "  ✓ создан (HTTP ${HTTP})" ;;
    409)         echo "  ~ уже существует" ;;
    *)           echo "  ✗ ошибка HTTP ${HTTP}: $(cat /tmp/r.json)"; exit 1 ;;
  esac
}

create_repo "maven/hosted" \
  '{"name":"maven-releases","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW_ONCE"},"maven":{"versionPolicy":"RELEASE","layoutPolicy":"STRICT"}}' \
  "maven-releases"

create_repo "maven/hosted" \
  '{"name":"maven-snapshots","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW"},"maven":{"versionPolicy":"SNAPSHOT","layoutPolicy":"STRICT"}}' \
  "maven-snapshots"

create_repo "maven/proxy" \
  '{"name":"maven-central-proxy","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true},"proxy":{"remoteUrl":"https://repo1.maven.org/maven2/","contentMaxAge":1440,"metadataMaxAge":1440},"negativeCache":{"enabled":true,"timeToLive":1440},"httpClient":{"blocked":false,"autoBlock":true},"maven":{"versionPolicy":"RELEASE","layoutPolicy":"PERMISSIVE"}}' \
  "maven-central-proxy"

# Обязателен если плагины Gradle качаются через Nexus (pluginManagement в settings.gradle.kts)
create_repo "maven/proxy" \
  '{"name":"gradle-plugins-proxy","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true},"proxy":{"remoteUrl":"https://plugins.gradle.org/m2/","contentMaxAge":1440,"metadataMaxAge":1440},"negativeCache":{"enabled":true,"timeToLive":1440},"httpClient":{"blocked":false,"autoBlock":true},"maven":{"versionPolicy":"RELEASE","layoutPolicy":"PERMISSIVE"}}' \
  "gradle-plugins-proxy"

# ОБЯЗАТЕЛЕН — без group репозитория Gradle не сможет читать зависимости через Nexus
# Порядок memberNames важен: сначала hosted (свои артефакты), потом proxy (кеш)
create_repo "maven/group" \
  '{"name":"maven-public","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true},"group":{"memberNames":["maven-releases","maven-snapshots","maven-central-proxy","gradle-plugins-proxy"]}}' \
  "maven-public"

echo "✓ Все Maven репозитории настроены"
```

### `nexus-server/setup-user.sh`

> ⚠️ **Грабли про привилегии:** Строки вида `nexus:repository-view:maven2:maven-releases:add` — это формат отображения в UI, не ID для REST API. При передаче в `privileges` массив роли Nexus вернёт 400 и роль не создастся, но curl с `-sf || echo` скроет ошибку.

> ⚠️ **Грабли про встроенные роли:** Роли `nx-deploy`, `nx-publisher` и подобные не существуют в Nexus по умолчанию. Попытка назначить несуществующую роль вернёт 400.

> **Правильный подход:** создать привилегию через `/security/privileges/repository-view` endpoint, затем создать роль ссылаясь на имя этой привилегии.

```sh
#!/bin/sh
set -e

NEXUS_URL="${NEXUS_URL:-http://localhost:8081}"
NEXUS_ADMIN_USER="${NEXUS_ADMIN_USER:-admin}"
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASS:-changeme}"
PUBLISH_USER="${NEXUS_PUBLISH_USER:-publisher}"
PUBLISH_PASS="${NEXUS_PUBLISH_PASSWORD}"

if [ -z "$PUBLISH_PASS" ]; then
  echo "✗ NEXUS_PUBLISH_PASSWORD не задан"
  exit 1
fi

do_request() {
  method=$1
  endpoint=$2
  payload=$3
  label=$4
  echo "→ ${label}..."
  HTTP=$(curl -s -o /tmp/r.json -w "%{http_code}" \
    -u "${NEXUS_ADMIN_USER}:${NEXUS_ADMIN_PASS}" \
    -H "Content-Type: application/json" \
    -X "${method}" "${NEXUS_URL}${endpoint}" \
    ${payload:+-d "$payload"})
  echo "  HTTP ${HTTP}: $(cat /tmp/r.json)"
  case "$HTTP" in
    200|201|204) echo "  ✓ успех" ;;
    409)         echo "  ~ уже существует" ;;
    *)           echo "  ✗ ошибка"; exit 1 ;;
  esac
}

# Шаг 1: создаём привилегию через REST API
# format=maven2, repository=* — доступ ко всем maven2 репозиториям
do_request POST "/service/rest/v1/security/privileges/repository-view" \
  '{"name":"maven-publish-privilege","description":"Publish to maven","actions":["ADD","EDIT","READ","BROWSE"],"format":"maven2","repository":"*"}' \
  "Создаём maven привилегию"

# Шаг 2: создаём роль, ссылаясь на ИМЯ привилегии (не на её colon-формат из UI)
do_request POST "/service/rest/v1/security/roles" \
  '{"id":"maven-publisher","name":"Maven Publisher","description":"Publish artifacts","privileges":["maven-publish-privilege"],"roles":[]}' \
  "Создаём роль maven-publisher"

# Шаг 3: создаём пользователя
do_request POST "/service/rest/v1/security/users" \
  "{\"userId\":\"${PUBLISH_USER}\",\"firstName\":\"DevOps\",\"lastName\":\"Publisher\",\"emailAddress\":\"devops@internal\",\"password\":\"${PUBLISH_PASS}\",\"status\":\"active\",\"roles\":[\"maven-publisher\"]}" \
  "Создаём пользователя ${PUBLISH_USER}"

# Шаг 4: всегда обновляем роли через PUT
# Это идемпотентность — если пользователь уже существовал с неправильными ролями,
# PUT исправит ситуацию. POST в шаге 3 вернёт 409 и это нормально.
do_request PUT "/service/rest/v1/security/users/${PUBLISH_USER}" \
  "{\"userId\":\"${PUBLISH_USER}\",\"firstName\":\"DevOps\",\"lastName\":\"Publisher\",\"emailAddress\":\"devops@internal\",\"status\":\"active\",\"roles\":[\"maven-publisher\"]}" \
  "Обновляем роли пользователя"

echo "✓ Пользователь настроен"
```

### `nexus-server/setup-docker-repo.sh`

```sh
#!/bin/sh
set -e

NEXUS_URL="${NEXUS_URL:-http://localhost:8081}"
NEXUS_ADMIN_USER="${NEXUS_ADMIN_USER:-admin}"
NEXUS_ADMIN_PASS="${NEXUS_ADMIN_PASS:-changeme}"

do_request() {
  method=$1; endpoint=$2; payload=$3; label=$4
  echo "→ ${label}..."
  HTTP=$(curl -s -o /tmp/r.json -w "%{http_code}" \
    -u "${NEXUS_ADMIN_USER}:${NEXUS_ADMIN_PASS}" \
    -H "Content-Type: application/json" \
    -X "${method}" "${NEXUS_URL}${endpoint}" \
    ${payload:+-d "$payload"})
  echo "  HTTP ${HTTP}: $(cat /tmp/r.json)"
  case "$HTTP" in
    200|201|204) echo "  ✓ успех" ;;
    409)         echo "  ~ уже существует" ;;
    *)           echo "  ✗ ошибка"; exit 1 ;;
  esac
}

do_request POST "/service/rest/v1/repositories/docker/hosted" \
  '{"name":"docker-hosted","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW"},"docker":{"v1Enabled":false,"forceBasicAuth":true,"httpPort":8082}}' \
  "Создаём docker-hosted репозиторий"

do_request POST "/service/rest/v1/security/privileges/repository-view" \
  '{"name":"docker-publish-privilege","description":"Publish to docker","actions":["ADD","EDIT","READ","BROWSE"],"format":"docker","repository":"*"}' \
  "Создаём docker привилегию"

# Обновляем существующую роль — добавляем docker привилегию к maven
do_request PUT "/service/rest/v1/security/roles/maven-publisher" \
  '{"id":"maven-publisher","name":"Maven Publisher","description":"Publish artifacts","privileges":["maven-publish-privilege","docker-publish-privilege"],"roles":[]}' \
  "Обновляем роль — добавляем docker доступ"

echo "✓ Docker репозиторий настроен"
```

---

## Docker Compose

```yaml
services:
  nexus:
    build: ./nexus-server
    container_name: nexus
    restart: unless-stopped
    expose:
      - "8081"
      - "8082"
    volumes:
      - nexus-data:/nexus-data
    environment:
      # Без явного heap Nexus захочет ~2.7GB и упадёт на маленькой VM
      # -Djava.util.prefs.userRoot убирает повторяющиеся WARN в логах
      - INSTALL4J_ADD_VM_PARAMS=-Xms512m -Xmx512m -XX:MaxDirectMemorySize=512m -Djava.util.prefs.userRoot=/nexus-data/javaprefs
      - NEXUS_ADMIN_PASSWORD=${NEXUS_ADMIN_PASSWORD}
      - NEXUS_USERNAME=${NEXUS_USERNAME}
      - NEXUS_PASSWORD=${NEXUS_PASSWORD}
    networks:
      - nexus-net
      - proxy
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8081/service/rest/v1/status"]
      interval: 30s
      timeout: 10s
      retries: 15
      start_period: 120s

networks:
  proxy:
    external: true
  nexus-net:  # изолированная сеть только для nexus и его init контейнеров

volumes:
  nexus-data:
    driver: local
```

**`.env`:**
```bash
NEXUS_ADMIN_PASSWORD=strong-admin-password
NEXUS_USERNAME=publisher
NEXUS_PASSWORD=strong-publisher-password
```

---

## Gradle: интеграция с Nexus

### `settings.gradle.kts`

> ⚠️ **Грабли:** `buildscript {}` выполняется до `plugins {}` — dotenv плагин там недоступен. `pluginManagement {}` в `settings.gradle.kts` — правильное место.

> ⚠️ **Грабли:** `import` не работает внутри `pluginManagement {}` в Kotlin DSL. Пишите `java.util.Properties()` полностью.

> ⚠️ **Грабли:** функции объявленные снаружи `pluginManagement {}` недоступны внутри — разные скоупы. Объявляйте всё внутри блока.

```kotlin
pluginManagement {
    val envFile = rootDir.resolve("env/.env.example")
    val envProps = java.util.Properties().apply {
        if (envFile.exists()) load(envFile.inputStream())
    }
    // Приоритет: реальная env var (CI/CD) → .env файл (локалка)
    fun env(key: String): String = System.getenv(key) ?: envProps.getProperty(key) ?: ""

    repositories {
        maven {
            url = uri("${env("NEXUS_URL")}/repository/maven-public/")
            isAllowInsecureProtocol = true
            credentials {
                username = env("NEXUS_USERNAME")
                password = env("NEXUS_PASSWORD")
            }
        }
        gradlePluginPortal()
        mavenCentral()
    }
}

rootProject.name = "DevOps"
```

### `build.gradle.kts`

> ⚠️ **Грабли:** плагин `org.liquibase.gradle` требует `buildscript { dependencies { classpath("org.liquibase:liquibase-core") } }`. Без этого он не найдёт класс `liquibase.Scope`. Это требование самого плагина, не обходится.

> ⚠️ **Грабли:** `writePolicy: ALLOW_ONCE` в maven-releases запрещает перезапись существующей версии. Попытка опубликовать `1.0.0` повторно вернёт 400 Bad Request. Решение: удалить артефакт через UI или увеличить версию.

```kotlin
// Нужен только для liquibase classpath — используем mavenCentral напрямую
buildscript {
    repositories { mavenCentral() }
    dependencies {
        classpath("org.liquibase:liquibase-core:4.30.0")
    }
}

plugins {
    // ...
    id("co.uzzu.dotenv.gradle") version "4.0.0"
    id("maven-publish")
}

repositories {
    maven {
        url = uri("${env.NEXUS_URL.value}/repository/maven-public/")
        isAllowInsecureProtocol = true
        credentials {
            username = env.NEXUS_USERNAME.value
            password = env.NEXUS_PASSWORD.value
        }
    }
    mavenCentral()
}

publishing {
    publications {
        create<MavenPublication>("mavenJava") {
            from(components["java"])
            pom {
                name.set("job4j DevOps")
                description.set("job4j DevOps training project")
            }
        }
    }
    repositories {
        maven {
            val isSnapshot = version.toString().endsWith("-SNAPSHOT")
            url = if (isSnapshot) {
                uri("${env.NEXUS_URL.value}/repository/maven-snapshots/")
            } else {
                uri("${env.NEXUS_URL.value}/repository/maven-releases/")
            }
            isAllowInsecureProtocol = true
            credentials {
                username = env.NEXUS_USERNAME.value
                password = env.NEXUS_PASSWORD.value
            }
        }
    }
}
```

---

## Docker Registry через Traefik

> ⚠️ **Грабли:** Docker-клиент не умеет работать с path-prefix. Нужен отдельный поддомен для Docker registry.

> ⚠️ **Грабли:** `insecure-registries` в daemon.json нужен только при HTTP. Если Nexus за Traefik с Let's Encrypt — Docker уже доверяет сертификату, daemon.json трогать не нужно.

### DNS

Добавьте A-запись у вашего DNS провайдера:
```
docker.nexus.example.com → IP вашего сервера
```

### Traefik `dynamic/services.yml`

```yaml
http:
  routers:
    nexus-docker:
      rule: "Host(`docker.nexus.example.com`)"
      entryPoints:
        - websecure
      service: nexus-docker
      # tls не нужен — если в traefik.yml настроен глобальный certResolver для websecure

  services:
    nexus-docker:
      loadBalancer:
        servers:
          - url: "http://nexus:8082"
```

### Работа с Docker registry

```bash
# Логинимся
docker login docker.nexus.example.com

# Пушим
docker build -t my-app:1.0.0 .
docker tag my-app:1.0.0 docker.nexus.example.com/my-app:1.0.0
docker push docker.nexus.example.com/my-app:1.0.0

# Проверяем наличие в Nexus
curl -u "publisher:YOUR_PASS" \
  "https://nexus.example.com/service/rest/v1/search?repository=docker-hosted" \
  | python3 -m json.tool | grep name

# Пуллим — финальная проверка
docker rmi docker.nexus.example.com/my-app:1.0.0
docker pull docker.nexus.example.com/my-app:1.0.0
```

---

## Jenkins: публикация через CI/CD

### `casc.yaml` — добавляем Nexus credentials

```yaml
credentials:
  system:
    domainCredentials:
      - credentials:
          - usernamePassword:
              id: "nexus-creds"
              username: "${NEXUS_USERNAME}"
              password: "${NEXUS_PASSWORD}"
              description: "Nexus Registry"
              scope: GLOBAL
```

### `docker-compose.yml` Jenkins — передаём переменные

```yaml
  jenkins:
    environment:
      - NEXUS_USERNAME=${NEXUS_USERNAME}
      - NEXUS_PASSWORD=${NEXUS_PASSWORD}
```

### `Jenkinsfile` — Docker Build & Push в Nexus

```groovy
stage('Docker Build & Push') {
    steps {
        withCredentials([usernamePassword(
            credentialsId: 'nexus-creds',
            usernameVariable: 'NEXUS_USER',
            passwordVariable: 'NEXUS_PASS'
        )]) {
            script {
                def NEXUS_REGISTRY = "docker.nexus.example.com"
                def IMAGE = "${NEXUS_REGISTRY}/job4j_devops"

                sh """
                    docker build -f config/jenkins/Dockerfile \
                        -t ${IMAGE}:${BUILD_NUMBER} .
                """

                sh """
                    echo "${NEXUS_PASS}" | docker login ${NEXUS_REGISTRY} \
                        -u "${NEXUS_USER}" --password-stdin

                    docker tag ${IMAGE}:${BUILD_NUMBER} ${IMAGE}:latest
                    docker push ${IMAGE}:${BUILD_NUMBER}
                    docker push ${IMAGE}:latest

                    docker logout ${NEXUS_REGISTRY}
                """

                sh """
                    docker images "${IMAGE}" --format "{{.Repository}}:{{.Tag}}" | \
                    grep -v ":latest" | \
                    grep -v ":${BUILD_NUMBER}" | \
                    xargs -r docker rmi || true
                """
            }
        }
    }
}
```

---

## Диагностика: что делать когда что-то не работает

### 403 Forbidden при публикации

Права не настроены. Диагностика:

```bash
# Проверяем что у пользователя правильная роль
curl -sf -u "admin:ADMIN_PASS" \
  "https://nexus.example.com/service/rest/v1/security/users?userId=publisher" \
  | python3 -m json.tool
# roles должен содержать "maven-publisher"

# Проверяем что роль содержит правильные привилегии
curl -sf -u "admin:ADMIN_PASS" \
  "https://nexus.example.com/service/rest/v1/security/roles/maven-publisher" \
  | python3 -m json.tool
# privileges должен содержать "maven-publish-privilege"

# Тест прав через прямой PUT
curl -u "publisher:PUB_PASS" \
  -X PUT -H "Content-Type: text/plain" --data "test" \
  "https://nexus.example.com/repository/maven-releases/test/test.txt" \
  -w "\nHTTP: %{http_code}\n"
# 201 = права есть, 403 = нет
```

### 400 Bad Request при публикации

Артефакт уже существует (writePolicy: ALLOW_ONCE). Решения:
- Удалить через UI: Browse → maven-releases → найти → Delete
- Увеличить версию в `build.gradle.kts`

### 401 Unauthorized

Неверные credentials. Проверяем:
```bash
# С -v видим реальный HTTP код
curl -v -u "publisher:YOUR_PASS" \
  "https://nexus.example.com/service/rest/v1/status" 2>&1 | grep "< HTTP"
```

### Пустой ответ `[]` от API

Пользователь или ресурс не найден. Уточните имя:
```bash
# Список всех пользователей
curl -sf -u "admin:PASS" \
  "https://nexus.example.com/service/rest/v1/security/users" \
  | python3 -m json.tool | grep userId
```

### WARN про java.util.prefs

```
WARN - Could not lock User prefs. Unix error code 2.
```

Не ошибка — убирается добавлением в INSTALL4J_ADD_VM_PARAMS:
```
-Djava.util.prefs.userRoot=/nexus-data/javaprefs
```

### Exit code 7 у init скриптов

Curl не может подключиться к Nexus (connection refused). Nexus ещё не готов. Причина: init контейнер запустился до того как Nexus стал healthy. Решение: не использовать `--no-deps` в docker compose командах.

---

## Чеклист для продакшена

- [ ] Nexus запущен через Docker с кастомным Dockerfile
- [ ] Данные на именованном Docker volume
- [ ] HTTPS через Traefik с Let's Encrypt
- [ ] Пароль admin из secrets, не хардкод
- [ ] Отдельный пользователь-publisher с минимальными правами (не admin)
- [ ] Anonymous access отключён
- [ ] Созданы все репозитории: releases, snapshots, central-proxy, plugins-proxy, group, docker-hosted
- [ ] Секреты в Jenkins credentials / GitHub Secrets
- [ ] Docker registry за отдельным поддоменом
- [ ] Cleanup Policies для snapshots (30 дней) и Docker тегов (90 дней)
- [ ] Compact Blob Store Task в расписании (еженедельно)
- [ ] Мониторинг дискового пространства (alert при > 80%)
- [ ] Регулярный бэкап nexus-data volume

---

## Задание

1. Создайте репозиторий `job4j_nexus` на GitHub.
2. Создайте структуру `nexus-server/` с Dockerfile и всеми скриптами.
3. Поднимите Nexus: `docker compose up -d --build`.
4. Убедитесь что все репозитории созданы: Browse → Repositories (должно быть 5 репозиториев).
5. Настройте `build.gradle.kts` и `settings.gradle.kts` для публикации через dotenv.
6. Выполните `./gradlew publish` и приложите скриншот артефакта в Nexus UI (Browse → maven-releases).
7. ⭐ Настройте Docker registry, запушьте образ `hello-world`, приложите вывод `docker push`.
8. ⭐⭐ Настройте Jenkins pipeline для автоматической публикации Docker образа в Nexus при пуше в main. Приложите лог успешной сборки.
