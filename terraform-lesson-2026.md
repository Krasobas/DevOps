# Урок: Terraform и OpenTofu в 2026 году — инфраструктура как код

*Написано с позиции tech lead'а, который видел команды, управляющие 200 серверами через SSH вручную, и команды, где вся инфраструктура воспроизводится с нуля за 10 минут одной командой. Разница — именно в том, что мы разберём сегодня.*

---

## Terraform vs OpenTofu: разбираемся раз и навсегда

В 2023 году HashiCorp изменила лицензию Terraform с открытой MPL 2.0 на **BSL 1.1 (Business Source License)**. Это означает: вы не можете использовать Terraform для создания продукта, конкурирующего с HashiCorp, без их разрешения. Для большинства компаний это не проблема — они используют Terraform для собственной инфраструктуры, а не перепродают его.

Сообщество отреагировало форком: появился **OpenTofu** — проект под эгидой Linux Foundation с лицензией MPL 2.0, истинно открытой.

### Что выбрать в 2026 году?

| Критерий | Terraform | OpenTofu |
|---|---|---|
| Лицензия | BSL 1.1 (не OSI-approved) | MPL 2.0 (полностью открытая) |
| Совместимость CLI | Референсная реализация | Drop-in замена, 100% совместим |
| Registry провайдеров | registry.terraform.io | registry.opentofu.org + совместим с terraform registry |
| Скорость развития | HashiCorp / IBM | OpenTofu Foundation |
| Enterprise поддержка | Terraform Cloud / Enterprise | Spacelift, env0, Scalr |
| Кто использует | Большинство legacy проектов | Новые OSS проекты, EU-компании с юридическими ограничениями |

> **Практический совет tech lead'а:** Если вы начинаете новый проект в 2026 году — берите **OpenTofu**. Синтаксис HCL идентичен, миграция с Terraform — это буквально замена одной строки в CI/CD. Если у вас уже работает Terraform и нет юридических ограничений — не меняйте ради изменений.

> **Лайфхак:** В командах используют `tfenv` для Terraform и `tofuenv` для OpenTofu — менеджеры версий, аналог `nvm` для Node.js. Это позволяет держать разные версии для разных проектов без конфликтов.

---

## Зачем нужен Terraform, если есть Ansible?

Важнейший вопрос, который задают все новички. Ответ прост:

- **Terraform** — создаёт и управляет **инфраструктурой**: виртуальные машины, сети, базы данных, DNS, IAM-роли. Думайте о нём как о "заказе железа".
- **Ansible** — конфигурирует **то, что уже создано**: устанавливает пакеты, настраивает сервисы, деплоит приложения. Думайте о нём как о "настройке железа".

```
Terraform apply        →  VM создана, IP получен
         ↓
Ansible playbook       →  На VM установлен Java, nginx, приложение
```

Они решают разные задачи и прекрасно дополняют друг друга. Типичный продакшен-пайплайн:

```
git push → CI/CD:
  1. terraform plan   (показываем diff инфраструктуры на ревью)
  2. terraform apply  (создаём/обновляем ресурсы)
  3. terraform output (получаем IP новых серверов)
  4. ansible-playbook (конфигурируем серверы)
  5. smoke tests      (проверяем что всё работает)
```

---

## Установка: tfenv — единственный правильный способ

Не устанавливайте Terraform/OpenTofu напрямую через apt или brew. Через месяц выйдет новая версия, и вы окажетесь в ситуации "хочу обновить один проект, но боюсь сломать другой".

### tfenv (для Terraform)

```bash
# Устанавливаем tfenv
git clone https://github.com/tfutils/tfenv.git ~/.tfenv

# Добавляем в PATH
echo 'export PATH="$HOME/.tfenv/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc

# Смотрим доступные версии
tfenv list-remote

# Устанавливаем последнюю стабильную
tfenv install latest
tfenv use latest

# Фиксируем версию для проекта (создаёт файл .terraform-version)
echo "1.9.8" > .terraform-version
# Теперь при входе в директорию tfenv автоматически переключится на эту версию

terraform version
```

### tofuenv (для OpenTofu)

```bash
# Устанавливаем tofuenv
git clone https://github.com/tofuutils/tofuenv.git ~/.tofuenv
echo 'export PATH="$HOME/.tofuenv/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc

tofuenv install latest
tofuenv use latest

tofu version
```

> ⚠️ **Подводный камень:** `terraform` и `tofu` — разные бинарники. В CI/CD убедитесь, что используете правильный. Если переходите с Terraform на OpenTofu, обновите все скрипты и пайплайны, заменив `terraform` на `tofu`.

---

## Структура проекта: сразу по-взрослому

В туториалах часто показывают один файл `main.tf` с тремя ресурсами. В реальности у вас будет 50+ ресурсов, и без правильной структуры это станет адом.

```bash
mkdir job4j_terraform && cd job4j_terraform
```

### Правильная структура для учебного проекта (с заделом на рост)

```
job4j_terraform/
├── main.tf            # провайдеры и основные ресурсы
├── variables.tf       # объявления переменных
├── outputs.tf         # выходные значения
├── terraform.tfvars   # значения переменных (не коммитить с секретами!)
├── .terraform.lock.hcl  # lock-файл провайдеров (КОММИТИТЬ ОБЯЗАТЕЛЬНО)
└── .gitignore
```

### `.gitignore` — сразу добавьте это

```gitignore
# State-файлы могут содержать секреты в открытом виде
*.tfstate
*.tfstate.backup

# Директория с провайдерами (скачивается через terraform init)
.terraform/

# Файлы с переменными — часто содержат секреты
terraform.tfvars
*.auto.tfvars

# НЕ игнорировать: lock-файл — он обеспечивает воспроизводимость
# .terraform.lock.hcl  <- этот файл ДОЛЖЕН быть в git
```

> ⚠️ **Критический подводный камень:** `terraform.tfstate` хранит состояние **всех ресурсов**, включая пароли, приватные ключи и другие секреты в **открытом виде**. Если этот файл попадёт в git — считайте, что ваши секреты скомпрометированы. Всегда добавляйте в `.gitignore` до первого коммита.

---

## Практика: работаем с Docker-провайдером локально

Для обучения используем **Docker-провайдер** — он не требует аккаунта в облаке и работает на вашей локальной машине. Результат будет настоящим: реальные контейнеры и сети, управляемые через Terraform.

> **Почему Docker, а не AWS?** AWS/GCP/Azure требуют кредитную карту, создают реальные расходы и риск случайно оставить дорогой ресурс. Docker-провайдер — идеальная песочница для изучения концепций без финансовых рисков.

### `main.tf`

```hcl
# Блок terraform — метаданные о самом конфигурационном файле
terraform {
  # Фиксируем минимальную версию Terraform/OpenTofu
  # Это защищает от запуска на несовместимой версии
  required_version = ">= 1.8.0"

  required_providers {
    # Объявляем провайдер и его версию
    # Провайдер — это плагин, который умеет разговаривать с конкретным API
    # (AWS, GCP, Docker, Kubernetes, GitHub и т.д.)
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
      # ~> 3.0 означает: >= 3.0 и < 4.0 (minor updates разрешены, major — нет)
    }
  }
}

# Инициализация провайдера
# Для Docker-провайдера можно ничего не указывать —
# он подключится к локальному Docker socket автоматически
provider "docker" {}

# РЕСУРС: Docker-сеть
# Синтаксис: resource "<тип_ресурса>" "<локальное_имя>"
# Локальное имя — это как переменная внутри конфига, не имя в Docker
resource "docker_network" "app_network" {
  name = "job4j-network"  # реальное имя сети в Docker

  ipam_config {
    subnet = "172.20.0.0/16"
  }
}

# РЕСУРС: Docker-образ
# Terraform скачает образ и будет следить за его актуальностью
resource "docker_image" "nginx" {
  name = "nginx:1.27"  # всегда фиксируйте тег! "latest" — зло в продакшене

  # keep_locally = true означает: не удалять образ при terraform destroy
  # Полезно если образ большой и вы не хотите его качать заново
  keep_locally = false
}

# РЕСУРС: Docker-контейнер
resource "docker_container" "nginx" {
  # Ссылка на образ через атрибут другого ресурса
  # Это создаёт неявную зависимость: контейнер будет создан ПОСЛЕ образа
  image = docker_image.nginx.image_id
  name  = "job4j-nginx"

  # restart = "always" — контейнер перезапустится при падении и при старте Docker
  restart = "always"

  # Проброс порта: host 8080 → container 80
  ports {
    internal = 80
    external = var.nginx_port  # используем переменную вместо хардкода
  }

  # Подключаем к нашей сети
  networks_advanced {
    name = docker_network.app_network.name  # снова ссылка на другой ресурс
  }

  # Лейблы — полезны для идентификации ресурсов
  labels {
    label = "managed-by"
    value = "terraform"
  }
  labels {
    label = "project"
    value = "job4j"
  }
}
```

### `variables.tf`

```hcl
# Объявление переменных — здесь только СТРУКТУРА, не значения

variable "nginx_port" {
  description = "Внешний порт для nginx контейнера"
  type        = number
  default     = 8080

  # Валидация — Terraform проверит до применения конфига
  validation {
    condition     = var.nginx_port > 1024 && var.nginx_port < 65535
    error_message = "Порт должен быть в диапазоне 1025-65534 (не привилегированный)."
  }
}

variable "environment" {
  description = "Окружение: dev, staging, prod"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Допустимые значения: dev, staging, prod."
  }
}
```

> **Лайфхак:** Блок `validation` в переменных — одна из лучших фич Terraform. Он позволяет поймать ошибку конфигурации **до** того, как Terraform начнёт что-то создавать в инфраструктуре. Используйте его активно — это дешевле, чем откатывать наполовину применённые изменения.

### `outputs.tf`

```hcl
# Outputs — это "возвращаемые значения" вашего Terraform-модуля.
# Они решают две задачи:
# 1. Показывают важную информацию после apply (IP, порты, имена ресурсов)
# 2. Позволяют передавать данные между модулями и во внешние системы (например, в Ansible)

output "container_id" {
  description = "ID запущенного контейнера"
  value       = docker_container.nginx.id
}

output "nginx_url" {
  description = "URL для доступа к nginx"
  value       = "http://localhost:${var.nginx_port}"
}

output "network_name" {
  description = "Имя Docker-сети"
  value       = docker_network.app_network.name
}

# Пример sensitive output — значение скрыто в логах, но доступно программно
# output "db_password" {
#   value     = random_password.db.result
#   sensitive = true
# }
```

### `terraform.tfvars`

```hcl
# Значения переменных для локальной разработки
# Этот файл НЕ коммитим если содержит секреты
# Для разных окружений — разные файлы: dev.tfvars, staging.tfvars

nginx_port  = 8080
environment = "dev"
```

---

## Основной цикл работы: Plan → Apply → Destroy

### `terraform init` — инициализация (всегда первый шаг)

```bash
terraform init
```

Что происходит под капотом:
1. Terraform читает `required_providers` из `main.tf`
2. Скачивает провайдеры в `.terraform/providers/`
3. Создаёт/обновляет `.terraform.lock.hcl` с хешами провайдеров
4. Инициализирует backend для хранения state

```
Initializing the backend...
Initializing provider plugins...
- Finding kreuzwerker/docker versions matching "~> 3.0"...
- Installing kreuzwerker/docker v3.0.2...
- Installed kreuzwerker/docker v3.0.2 (self-signed, key ID ...)

Terraform has been successfully initialized!
```

> ⚠️ **Подводный камень:** Всегда коммитьте `.terraform.lock.hcl`. Этот файл содержит хеши провайдеров и гарантирует, что все участники команды и CI/CD используют **одинаковые версии провайдеров**. Без него разные машины могут скачать разные minor-версии и получить разное поведение.

### `terraform plan` — предпросмотр изменений

```bash
terraform plan
```

Вывод покажет что будет создано (`+`), изменено (`~`) или удалено (`-`):

```
Terraform will perform the following actions:

  # docker_container.nginx will be created
  + resource "docker_container" "nginx" {
      + id      = (known after apply)
      + image   = (known after apply)
      + name    = "job4j-nginx"
      + restart = "always"

      + ports {
          + external = 8080
          + internal = 80
          + ip       = "0.0.0.0"
          + protocol = "tcp"
        }
    }

  # docker_image.nginx will be created
  + resource "docker_image" "nginx" {
      + id   = (known after apply)
      + name = "nginx:1.27"
    }

  # docker_network.app_network will be created
  + resource "docker_network" "app_network" {
      + id   = (known after apply)
      + name = "job4j-network"
    }

Plan: 3 to add, 0 to change, 0 to destroy.
```

> **Лайфхак для продакшена:** В реальных командах `terraform plan` запускается автоматически на каждый Pull Request, а его вывод добавляется в комментарий к PR. Так команда видит **что изменится в инфраструктуре** до мерджа кода. Это как code review, но для инфраструктуры. Инструменты: Atlantis (self-hosted), Spacelift, env0.

```bash
# Сохранить план в файл — для гарантии что apply применит именно то, что планировали
terraform plan -out=tfplan

# Применить сохранённый план (без интерактивного подтверждения)
terraform apply tfplan
```

### `terraform apply` — применяем изменения

```bash
terraform apply
```

Terraform покажет план и попросит подтверждения:

```
Do you want to perform these actions?
  Terraform will perform the actions described above.
  Only 'yes' will be accepted to approve.

  Enter a value: yes

docker_network.app_network: Creating...
docker_network.app_network: Creation complete after 0s [id=abc123]
docker_image.nginx: Pulling from library/nginx
docker_image.nginx: Pull complete [id=sha256:...]
docker_container.nginx: Creating...
docker_container.nginx: Creation complete after 1s [id=def456]

Apply complete! Resources: 3 added, 0 changed, 0 destroyed.

Outputs:
  container_id = "def456..."
  nginx_url    = "http://localhost:8080"
  network_name = "job4j-network"
```

Проверяем что всё работает:

```bash
# Контейнер запущен
docker ps | grep job4j-nginx

# Nginx отвечает
curl http://localhost:8080
```

### Посмотреть текущие outputs

```bash
# Все outputs
terraform output

# Конкретный output (удобно для скриптов)
terraform output nginx_url

# В JSON формате (для передачи в другие инструменты)
terraform output -json
```

### `terraform destroy` — удаляем всё

```bash
terraform destroy
```

> **Важно:** `destroy` удаляет **все** ресурсы, управляемые данным state-файлом. В продакшене это команда, которую выполняют с осторожностью. Для удаления одного ресурса используйте:
> ```bash
> terraform destroy -target=docker_container.nginx
> ```

---

## State: самая важная концепция, которую игнорируют новички

State (`terraform.tfstate`) — это база данных Terraform. В ней хранится:
- Какие ресурсы существуют
- Какие у них атрибуты
- Как они соответствуют реальным ресурсам в инфраструктуре

### Почему локальный state — это проблема в команде

Если state хранится локально:
- Коллега не может запустить `terraform plan` — у него нет актуального state
- Два человека могут применить изменения одновременно → конфликт и повреждение state
- State потеряется если сломается ноутбук

### Remote backend — обязательно для команд

```hcl
# backend.tf
terraform {
  backend "s3" {
    bucket         = "company-tf-state"
    key            = "job4j/dev/terraform.tfstate"
    region         = "eu-central-1"

    # DynamoDB для блокировки: пока один apply работает,
    # второй получит ошибку "state is locked" вместо гонки
    dynamodb_table = "tf-state-lock"
    encrypt        = true  # шифрование state at rest
  }
}
```

> ⚠️ **Подводный камень:** После добавления backend нужно выполнить `terraform init` снова — Terraform спросит, хотите ли перенести локальный state в remote. Соглашайтесь.

> **Альтернативы S3:** Terraform Cloud / OpenTofu Cloud (managed), GitLab-managed Terraform State, Google Cloud Storage, Azure Blob Storage. Принцип один — state должен быть доступен всем и защищён от одновременного изменения.

---

## Работа с несколькими окружениями

В реальных проектах одна и та же конфигурация применяется к нескольким окружениям. Правильный подход:

```bash
job4j_terraform/
├── environments/
│   ├── dev/
│   │   ├── main.tf         # вызывает модули с dev-параметрами
│   │   └── terraform.tfvars
│   └── prod/
│       ├── main.tf         # те же модули, другие параметры
│       └── terraform.tfvars
└── modules/
    └── app/                # переиспользуемый модуль
        ├── main.tf
        ├── variables.tf
        └── outputs.tf
```

Или через **Terraform Workspaces** (для простых случаев):

```bash
# Создать workspace для staging
terraform workspace new staging

# Переключиться
terraform workspace select staging

# В конфиге используем имя workspace
resource "docker_container" "nginx" {
  name = "nginx-${terraform.workspace}"  # nginx-staging, nginx-prod
}
```

> **Лайфхак:** Workspaces удобны для простых проектов, но у них есть ограничение — они всегда в одном state backend. Для изоляции окружений (разные AWS-аккаунты, разные проекты GCP) лучше использовать отдельные директории с отдельными state-файлами.

---

## Интеграция с Ansible: передаём данные

Вот где связка Terraform + Ansible становится по-настоящему мощной:

```bash
# После terraform apply получаем IP созданных серверов
SERVER_IP=$(terraform output -raw server_ip)

# Передаём в Ansible через inventory или переменную
ansible-playbook playbooks/setup.yml \
  -i "${SERVER_IP}," \
  -e "ansible_host=${SERVER_IP}"
```

Или генерируем Ansible inventory из Terraform template:

```hcl
# В outputs.tf
output "ansible_inventory" {
  value = templatefile("templates/inventory.yml.tpl", {
    server_ip = docker_container.nginx.network_data[0].ip_address
    env       = var.environment
  })
}
```

---

## Чеклист: Terraform в продакшене

Перед тем как называть вашу Terraform конфигурацию "готовой к продакшену", проверьте:

- [ ] Remote state backend настроен (S3, GCS, Terraform Cloud)
- [ ] State locking включён (DynamoDB для S3)
- [ ] State файл зашифрован at rest
- [ ] `.terraform.lock.hcl` закоммичен
- [ ] `*.tfstate` и `*.tfvars` в `.gitignore`
- [ ] Все секреты — через Vault или переменные окружения, не в коде
- [ ] Версии провайдеров зафиксированы (`~>` а не `>=`)
- [ ] `terraform plan` запускается на каждый PR
- [ ] Теги/лейблы на всех ресурсах (кто создал, для чего, какое окружение)
- [ ] `terraform fmt` и `terraform validate` в pre-commit хуках

---

## Задание

1. Создайте репозиторий `job4j_terraform` на GitHub.
2. Создайте структуру: `main.tf`, `variables.tf`, `outputs.tf`, `.gitignore`.
3. Настройте Docker-провайдер и опишите ресурсы: сеть и nginx-контейнер.
4. Выполните полный цикл:
   ```bash
   terraform init
   terraform plan
   terraform apply
   ```
5. Проверьте что контейнер запущен:
   ```bash
   docker ps
   curl http://localhost:8080
   ```
6. Выполните `terraform output` и пришлите вывод текстом.
7. Выполните `terraform destroy`.
8. ⭐ **Дополнительно:** Добавьте второй контейнер (например, `postgres:16`) и свяжите оба в одну сеть через Terraform.

---

## Что изучить дальше: карта роста

1. **Modules** — переиспользуемые блоки конфигурации. Terraform Registry содержит тысячи готовых модулей для AWS, GCP, Azure.

2. **Data Sources** — запросить существующие ресурсы, которые не созданы через Terraform (`data "aws_ami" "latest_ubuntu" {}`).

3. **Remote backends** — S3, GCS, Terraform Cloud. Обязательно для команд.

4. **Atlantis / Spacelift** — GitOps для Terraform: автоматический `plan` на PR, `apply` после мерджа.

5. **Terragrunt** — обёртка над Terraform для управления сложными multi-environment, multi-account конфигурациями без дублирования кода.

6. **`terraform test`** — встроенный фреймворк тестирования (появился в Terraform 1.6 / OpenTofu 1.6). Да, инфраструктурный код тоже нужно тестировать.

7. **Drift detection** — обнаружение расхождений между state и реальным состоянием инфраструктуры. `terraform plan` покажет drift, но в продакшене нужен автоматический мониторинг.
