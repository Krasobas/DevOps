# CI/CD инфраструктура: Traefik + Jenkins + GitHub + Telegram

## Обзор архитектуры

Мы строим production-ready CI/CD систему из следующих компонентов:

- **Traefik** — reverse proxy, автоматически получает SSL сертификаты от Let's Encrypt
- **Jenkins** — CI/CD сервер, запускает сборки по push в GitHub
- **Jenkins Agent** — отдельный контейнер где реально выполняются сборки
- **Docker Hub** — хранилище образов нашего приложения
- **Telegram** — уведомления о результатах сборки

Вся конфигурация хранится в git и разворачивается одной командой `make up`.

---

## Структура проекта

```
main/
├── compose.yaml
├── Makefile
├── .env                          # секреты, не коммитить
├── .gitignore
├── traefik-server/
│   ├── traefik.yml               # статическая конфигурация Traefik
│   ├── acme.json                 # SSL сертификаты (генерируется)
│   ├── .htpasswd                 # пароль дашборда (генерируется)
│   └── dynamic/
│       └── services.yml          # роуты и middleware (генерируется из шаблона)
└── jenkins-server/
    ├── Dockerfile                # образ Jenkins с плагинами
    ├── casc.yaml                 # Jenkins Configuration as Code
    ├── ssh-keys/
    │   ├── jenkins_agent_key     # приватный ключ (не коммитить)
    │   ├── jenkins_agent_key.pub # публичный ключ
    │   └── known_hosts           # доверенные хосты
    └── agent/
        └── Dockerfile            # образ агента
```

---

## .env файл

Все секреты хранятся в `.env`. Этот файл **никогда не коммитится** в git.

```env
# Домен
DOMAIN=krasobas.com

# Traefik dashboard
TRAEFIK_USER=admin
TRAEFIK_PWD=ваш_пароль

# Jenkins
JENKINS_DOMAIN=jenkins.krasobas.com

# Docker Hub
DOCKERHUB_USER=ваш_логин
DOCKERHUB_PWD=ваш_пароль

# GitHub webhook
GITHUB_WEBHOOK_SECRET=генерируется_командой_openssl_rand_hex_32

# Telegram
TELEGRAM_BOT_NAME=имя_бота_без_@
TELEGRAM_BOT_TOKEN=токен_от_botfather
```

Сгенерировать `GITHUB_WEBHOOK_SECRET`:
```bash
openssl rand -hex 32
```

---

## Makefile

Makefile автоматизирует всю рутину. Ключевые принципы:

- `include .env` + `export` — все переменные из .env доступны Make и дочерним процессам
- Все install-цели идемпотентны — повторный запуск не сломает ничего
- `up: install` — установка всегда запускается перед стартом

```makefile
include .env
export

DOCKER_GID := $(shell getent group docker | cut -d: -f3)
JENKINS_SSH_PUBKEY := $(shell cat jenkins-server/ssh-keys/jenkins_agent_key.pub 2>/dev/null)

export DOCKER_GID
export JENKINS_SSH_PUBKEY

.PHONY: up down start stop restart build install help
.DEFAULT_GOAL := help

up: install ## Build and start all services
	docker compose up -d --build

down: ## Stop and remove containers
	docker compose down

start: ## Start stopped containers
	docker compose start

stop: ## Stop running containers
	docker compose stop

restart: ## Restart all services
	docker compose restart

build: ## Rebuild images without starting
	docker compose build

install: create_networks install_traefik install_jenkins ## Full initial setup

create_networks: ## Create external Docker networks
	@docker network inspect proxy >/dev/null 2>&1 \
		&& echo "✓ Network proxy already exists" \
		|| (docker network create proxy && echo "✓ Network proxy created")

install_traefik: ## Setup Traefik config files
	@htpasswd -nbB $(TRAEFIK_USER) $(TRAEFIK_PWD) > traefik-server/.htpasswd
	@sed -e "s|DOMAIN|$(DOMAIN)|g" \
	     traefik-server/dynamic/services.yml > traefik-server/dynamic/services.yml.tmp
	@mv traefik-server/dynamic/services.yml.tmp traefik-server/dynamic/services.yml
	@[ -f ./traefik-server/acme.json ] \
		&& echo "✓ acme.json already exists" \
		|| (touch ./traefik-server/acme.json && echo "✓ acme.json created")
	@chmod 600 ./traefik-server/acme.json

install_jenkins: ## Generate SSH keys for Jenkins agent
	@mkdir -p jenkins-server/ssh-keys
	@[ -f jenkins-server/ssh-keys/jenkins_agent_key ] \
		&& echo "✓ SSH keys already exist" \
		|| (ssh-keygen -t ed25519 -C "jenkins-agent" \
			-f jenkins-server/ssh-keys/jenkins_agent_key -N "" \
			&& echo "✓ SSH keys generated")
	@ssh-keyscan github.com > jenkins-server/ssh-keys/known_hosts 2>/dev/null
	@echo "✓ known_hosts updated"

nuke: ## ⚠ Remove everything including volumes
	@read -p "Type 'yes' to confirm: " c && [ "$$c" = "yes" ]
	docker compose down -v
	@docker network rm proxy 2>/dev/null || true

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

debug:
	@echo "DOCKER_GID=$(DOCKER_GID)"
	@echo "JENKINS_SSH_PUBKEY=$(JENKINS_SSH_PUBKEY)"
```

---

## Traefik

### Принцип работы

Traefik — это reverse proxy который:
1. Слушает порты 80 и 443
2. Перенаправляет HTTP → HTTPS автоматически
3. Получает SSL сертификаты от Let's Encrypt через HTTP-01 challenge
4. Проксирует запросы к Jenkins по домену

Мы используем **file provider** вместо Docker provider — это безопаснее, не требует доступа к Docker socket.

### traefik.yml (статическая конфигурация)

```yaml
api:
  dashboard: true

ping: {}  # эндпоинт для healthcheck: GET /ping → 200 OK

log:
  level: WARN

accessLog:
  filePath: /var/log/traefik/access.log
  bufferingSize: 100

entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true  # 301, браузер запомнит навсегда
  websecure:
    address: ":443"
    http:
      tls:
        certResolver: letsencrypt  # все роуты автоматически получают SSL

certificatesResolvers:
  letsencrypt:
    acme:
      email: your@email.com
      storage: /acme.json
      httpChallenge:
        entryPoint: web  # Let's Encrypt стучится на порт 80

providers:
  file:
    directory: /etc/traefik/dynamic
    watch: true  # подхватывает изменения без рестарта
```

### dynamic/services.yml (шаблон)

Роуты и middleware хранятся в отдельном файле. Используем `sed` в Makefile для подстановки домена.

Шаблон `services.yml` (в нём используются плейсхолдеры без `${}` — иначе sed сломается):

```yaml
http:
  routers:
    dashboard:
      rule: "Host(`traefik.DOMAIN`)"
      entrypoints:
        - websecure
      service: api@internal
      middlewares:
        - dashboard-auth
        - security-headers

    jenkins:
      rule: "Host(`jenkins.DOMAIN`)"
      entrypoints:
        - websecure
      service: jenkins
      middlewares:
        - security-headers

  services:
    jenkins:
      loadBalancer:
        servers:
          - url: "http://jenkins:8080"

  middlewares:
    dashboard-auth:
      basicAuth:
        usersFile: "/etc/traefik/.htpasswd"  # читаем из файла, не inline

    security-headers:
      headers:
        browserXssFilter: true
        contentTypeNosniff: true
        frameDeny: true
        stsIncludeSubdomains: true
        stsSeconds: 31536000
        referrerPolicy: "strict-origin-when-cross-origin"
```

Пароль для дашборда генерируем через `htpasswd` и кладём в файл `.htpasswd` — это правильный способ, без проблем с экранированием `$` в хэше bcrypt.

---

## compose.yaml

```yaml
services:
  traefik:
    image: traefik:v3.3
    container_name: traefik
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./traefik-server/traefik.yml:/traefik.yml:ro
      - ./traefik-server/acme.json:/acme.json
      - ./traefik-server/.htpasswd:/etc/traefik/.htpasswd:ro
      - ./traefik-server/dynamic:/etc/traefik/dynamic:ro
      - traefik_logs:/var/log/traefik
    networks:
      - proxy
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:8080/ping"]
      interval: 10s
      timeout: 5s
      retries: 3
      start_period: 10s

  jenkins:
    build: ./jenkins-server
    container_name: jenkins
    restart: unless-stopped
    depends_on:
      traefik:
        condition: service_healthy  # ждём пока Traefik готов
    expose:
      - "8080"  # expose видно только внутри Docker сети, в отличие от ports
    volumes:
      - jenkins_home:/var/jenkins_home
      - /var/run/docker.sock:/var/run/docker.sock
      - ./jenkins-server/ssh-keys:/var/jenkins_home/.ssh
      - ./jenkins-server/casc.yaml:/var/jenkins_home/casc.yaml
    group_add:
      - ${DOCKER_GID}  # доступ к Docker socket
    environment:
      - JENKINS_OPTS=--httpPort=8080
      - CASC_JENKINS_CONFIG=/var/jenkins_home/casc.yaml
      - JENKINS_DOMAIN=${JENKINS_DOMAIN}
      - DOCKERHUB_USER=${DOCKERHUB_USER}
      - DOCKERHUB_PWD=${DOCKERHUB_PWD}
      - GITHUB_WEBHOOK_SECRET=${GITHUB_WEBHOOK_SECRET}
      - TELEGRAM_BOT_NAME=${TELEGRAM_BOT_NAME}
      - TELEGRAM_BOT_TOKEN=${TELEGRAM_BOT_TOKEN}
    networks:
      - jenkins-net
      - proxy
    healthcheck:
      test: ["CMD-SHELL", "curl -sf http://localhost:8080/login > /dev/null || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 10
      start_period: 180s  # Jenkins долго стартует при первом запуске (устанавливает плагины)

  agent1:
    build:
      context: ./jenkins-server/agent
      args:
        DOCKER_GID: ${DOCKER_GID}
    container_name: agent1
    restart: unless-stopped
    depends_on:
      jenkins:
        condition: service_started  # агент подключается сам, не нужно ждать healthy
    environment:
      - JENKINS_AGENT_SSH_PUBKEY=${JENKINS_SSH_PUBKEY}
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - agent1_gradle_cache:/home/jenkins/.gradle
    networks:
      - jenkins-net

networks:
  proxy:
    external: true  # создаём вручную через make create_networks
  jenkins-net:

volumes:
  traefik_logs:
  jenkins_home:
  agent1_gradle_cache:
```

---

## Jenkins Dockerfile

```dockerfile
FROM jenkins/jenkins:lts-jdk21
USER root

# Устанавливаем Docker CLI чтобы Jenkins мог собирать образы
RUN apt-get update && \
    apt-get install -y ca-certificates curl && \
    install -m 0755 -d /etc/apt/keyrings && \
    curl -fsSL https://download.docker.com/linux/debian/gpg \
      -o /etc/apt/keyrings/docker.asc && \
    echo "deb [arch=$(dpkg --print-architecture) \
      signed-by=/etc/apt/keyrings/docker.asc] \
      https://download.docker.com/linux/debian bookworm stable" | \
      tee /etc/apt/sources.list.d/docker.list > /dev/null && \
    apt-get update && \
    apt-get install -y docker-ce-cli docker-compose-plugin && \
    rm -rf /var/lib/apt/lists/*

USER jenkins

# Устанавливаем все плагины при сборке образа — не при старте
RUN jenkins-plugin-cli --plugins \
    configuration-as-code \
    credentials \
    plain-credentials \
    credentials-binding \
    ssh-credentials \
    git \
    workflow-aggregator \
    docker-workflow \
    telegram-notifications \
    ssh-slaves
```

---

## Jenkins Agent Dockerfile

```dockerfile
FROM jenkins/ssh-agent:jdk21

USER root

# Docker CLI для запуска контейнеров в пайплайне
RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl && \
    install -m 0755 -d /etc/apt/keyrings && \
    curl -fsSL https://download.docker.com/linux/debian/gpg \
      -o /etc/apt/keyrings/docker.asc && \
    echo "deb [arch=$(dpkg --print-architecture) \
      signed-by=/etc/apt/keyrings/docker.asc] \
      https://download.docker.com/linux/debian bookworm stable" \
      > /etc/apt/sources.list.d/docker.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      docker-ce-cli \
      docker-buildx-plugin && \
    rm -rf /var/lib/apt/lists/*

# Gradle cache
RUN mkdir -p /home/jenkins/.gradle && \
    chown -R jenkins:jenkins /home/jenkins/.gradle

# Добавляем jenkins в группу docker на хосте
ARG DOCKER_GID
RUN groupadd -g ${DOCKER_GID} dockerhost 2>/dev/null; \
    usermod -aG $(getent group ${DOCKER_GID} | cut -d: -f1) jenkins

# GitHub known_hosts — без этого git clone провалится с ошибкой host key verification
# Добавляем при сборке образа чтобы не делать каждый раз вручную
RUN mkdir -p /home/jenkins/.ssh && \
    ssh-keyscan github.com >> /home/jenkins/.ssh/known_hosts && \
    chown -R jenkins:jenkins /home/jenkins/.ssh
```

---

## Jenkins Configuration as Code (casc.yaml)

JCasC позволяет настраивать Jenkins декларативно — без ручных кликов в UI. Конфиг применяется автоматически при старте.

```yaml
jenkins:
  nodes:
    - permanent:
        name: "agent1"
        labelString: "agent1"  # этот лейбл указывается в Jenkinsfile: agent { label 'agent1' }
        remoteFS: "/home/jenkins"
        numExecutors: 2  # сколько параллельных сборок может выполнять агент
        launcher:
          ssh:
            host: "agent1"  # имя контейнера в Docker сети
            port: 22
            credentialsId: "jenkins-agent-ssh-key"
            sshHostKeyVerificationStrategy:
              nonVerifyingKeyVerificationStrategy: {}
              # nonVerifying безопасен для внутренних Docker контейнеров —
              # трафик не выходит в интернет, MITM атака невозможна

unclassified:
  location:
    url: "https://${JENKINS_DOMAIN}/"  # переменная берётся из environment в compose.yaml

  telegramBotGlobalConfiguration:
    botName: "${TELEGRAM_BOT_NAME}"
    botToken: "${TELEGRAM_BOT_TOKEN}"

credentials:
  system:
    domainCredentials:
      - credentials:

          # Docker Hub — для push образов
          - usernamePassword:
              id: "dockerhub-creds"
              username: "${DOCKERHUB_USER}"
              password: "${DOCKERHUB_PWD}"
              description: "Docker Hub"
              scope: GLOBAL

          # GitHub webhook secret — Jenkins верифицирует подпись запроса
          - string:
              id: "github-webhook-secret"
              secret: "${GITHUB_WEBHOOK_SECRET}"
              description: "GitHub Webhook Secret"
              scope: GLOBAL

          # SSH ключ для клонирования репозитория с GitHub
          - basicSSHUserPrivateKey:
              id: "github-ssh-key"
              username: "git"
              description: "GitHub SSH Key"
              scope: GLOBAL
              privateKeySource:
                directEntry:
                  # readFile читает файл внутри контейнера — ключ монтируется через volume
                  # это лучше чем хранить ключ в переменной окружения
                  privateKey: "${readFile:/var/jenkins_home/.ssh/jenkins_agent_key}"

          # SSH ключ для подключения мастера к агенту
          - basicSSHUserPrivateKey:
              id: "jenkins-agent-ssh-key"
              username: "jenkins"
              description: "Jenkins Agent SSH Key"
              scope: GLOBAL
              privateKeySource:
                directEntry:
                  privateKey: "${readFile:/var/jenkins_home/.ssh/jenkins_agent_key}"
```

---

## Настройка GitHub Webhook

1. Заходи в репозиторий → **Settings → Webhooks → Add webhook**
2. Заполни:
   - Payload URL: `https://jenkins.твой_домен.com/github-webhook/` (слэш в конце обязателен)
   - Content type: `application/json`
   - Secret: значение `GITHUB_WEBHOOK_SECRET` из `.env`
   - Events: `Just the push event`

---

## Настройка пайплайна в Jenkins

1. **New Item → Pipeline**
2. **General** → GitHub project URL: `https://github.com/user/repo`
3. **Build Triggers** → ✅ `GitHub hook trigger for GITScm polling`
4. **Pipeline**:
   - Definition: `Pipeline script from SCM`
   - SCM: `Git`
   - Repository URL: `git@github.com:user/repo.git`
   - Credentials: `github-ssh-key`
   - Branch: `*/main`
   - Script Path: `Jenkinsfile`

---

## Telegram бот

### Создание бота

1. Найди `@BotFather` в Telegram
2. `/newbot` → введи имя → введи username (должен заканчиваться на `bot`)
3. Получи токен вида `123456789:ABCdef...`

### Получение chat_id

1. Напиши боту любое сообщение
2. Открой: `https://api.telegram.org/bot<ТОКЕН>/getUpdates`
3. В ответе найди `"chat":{"id":123456789}` — это chat_id

### Подписка на уведомления

После того как Jenkins запущен, напиши боту команды:
- `/start`
- `/sub`

Теперь `telegramSend(message: "текст")` в Jenkinsfile будет слать сообщения в этот чат.

---

## Jenkinsfile

```groovy
pipeline {
    agent { label 'agent1' }

    stages {
        stage('Prepare') {
            steps {
                sh 'chmod +x ./gradlew'
            }
        }
        stage('Check') {
            steps {
                sh './gradlew check'
            }
        }
        stage('Build') {
            steps {
                sh './gradlew build'
            }
        }
        stage('Docker Build') {
            steps {
                sh 'docker build -t myapp:${BUILD_NUMBER} .'
            }
        }
        stage('Docker Push') {
            steps {
                withCredentials([usernamePassword(
                    credentialsId: 'dockerhub-creds',
                    usernameVariable: 'DOCKER_USER',
                    passwordVariable: 'DOCKER_PASS'
                )]) {
                    sh '''
                        echo $DOCKER_PASS | docker login -u $DOCKER_USER --password-stdin
                        docker tag myapp:${BUILD_NUMBER} $DOCKER_USER/myapp:${BUILD_NUMBER}
                        docker tag myapp:${BUILD_NUMBER} $DOCKER_USER/myapp:latest
                        docker push $DOCKER_USER/myapp:${BUILD_NUMBER}
                        docker push $DOCKER_USER/myapp:latest
                        docker logout
                    '''
                }
            }
        }
    }

    post {
        always {
            // telegramSend должен быть внутри node иначе упадёт с ошибкой
            // "Required context class hudson.FilePath is missing"
            node('agent1') {
                script {
                    def msg = "Build #${currentBuild.number}\n" +
                              "Status: ${currentBuild.currentResult}\n" +
                              "Duration: ${currentBuild.durationString}"
                    telegramSend(message: msg)
                }
            }
        }
        success {
            // Удаляем старые образы после успешного пуша
            sh 'docker image prune -f --filter "until=24h" || true'
        }
    }
}
```

---

## .gitignore

```gitignore
# Секреты
*.pem
*.key
id_rsa*
id_ed25519*
.env

# Генерируемые файлы Traefik
traefik-server/acme.json
traefik-server/.htpasswd
traefik-server/dynamic/services.yml

# SSH ключи Jenkins (публичный коммитить можно, приватный — нельзя)
jenkins-server/ssh-keys/jenkins_agent_key
jenkins-server/ssh-keys/known_hosts

# Логи
*.log
```

---

## Первый запуск

```bash
# 1. Клонируй репозиторий
git clone git@github.com:user/infra.git
cd infra/main

# 2. Создай .env с твоими значениями
cp .env.example .env
vim .env

# 3. Запусти — make сам создаст сети, ключи, сертификаты и стартует всё
make up

# 4. Проверь статус
docker compose ps

# 5. Логи если что-то не так
docker logs traefik --tail=50
docker logs jenkins --tail=50
docker logs agent1 --tail=20
```

---

## Диагностика

```bash
# Статус всех контейнеров
docker compose ps

# Traefik получил сертификаты?
cat traefik-server/acme.json | python3 -m json.tool | grep domain

# Jenkins применил casc?
docker logs jenkins | grep -i "casc\|error"

# Агент подключился?
docker logs jenkins | grep -i "agent1\|ssh"

# Переменные дошли до Jenkins?
docker exec jenkins env | grep -E "DOCKER|TELEGRAM|GITHUB"

# Перечитать конфиг JCasC без рестарта
# Manage Jenkins → Configuration as Code → Reload existing configuration
```
