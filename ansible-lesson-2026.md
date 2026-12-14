# job4j_ansible

> Учебный репозиторий для изучения Ansible в контексте реальных продакшен-практик.

## О проекте

Этот репозиторий демонстрирует базовые паттерны работы с Ansible: управление конфигурациями, установка зависимостей, валидация окружения. Структура проекта намеренно приближена к тому, что вы увидите в реальных командах — без магии, только понятные конвенции.

## Стек

- **Ansible** 2.20+ (core)
- **Python** 3.12+ (требование ansible-core 2.20)
- **Target OS**: Debian 12 (Bookworm) / Ubuntu 22.04+
- **SSH**: OpenSSH (для remote-хостов)

## Структура

```
job4j_ansible/
├── inventory/
│   ├── local.yml          # локальное окружение (разработка)
│   └── staging.yml        # staging (шаблон)
├── playbooks/
│   └── setup.yml          # основной playbook
├── roles/                 # для будущих ролей
├── ansible.cfg            # конфиг проекта
└── README.md
```

## Быстрый старт

```bash
# Проверить доступность хостов
ansible -i inventory/local.yml all -m ping

# Запустить основной playbook
ansible-playbook -i inventory/local.yml playbooks/setup.yml

# Запустить с подробным выводом (отладка)
ansible-playbook -i inventory/local.yml playbooks/setup.yml -v
```

## Валидация окружения (ad hoc)

```bash
ansible -i inventory/local.yml all -m command -a "java -version"
ansible -i inventory/local.yml all -m command -a "docker --version"
```

## Требования

- Ansible Core 2.20+: `pip install ansible-core`
- На control node должен быть Python 3.12+ (требование ansible-core 2.20)
- SSH-доступ к целевым хостам (для remote)

---

---

# Урок: Ansible в 2026 году — управление конфигурациями

*Написано с позиции tech lead'а, который видел, как Ansible-плейбуки превращаются из "быстрого скрипта" в непроходимые джунгли из 3000 строк YAML. Разберём инструмент так, чтобы вы сразу строили правильно.*

---

## Зачем вообще нужен Ansible в эпоху Kubernetes и Terraform?

Прежде чем ставить инструмент — ответьте себе на вопрос: зачем? В 2026 году у нас есть:
- **Terraform / OpenTofu** — для provisioning инфраструктуры (создать VM, сеть, базу)
- **Kubernetes** — для оркестрации контейнеров
- **Docker / Podman** — для упаковки приложений
- **Ansible** — для конфигурирования того, что уже существует

Ansible занимает нишу **configuration management** и **orchestration**. Его реальная сила — когда вам нужно:
1. Настроить 50 серверов одинаково (nginx, сертификаты, пользователи, sysctl)
2. Задеплоить приложение на bare metal или VM без контейнеров
3. Провалидировать состояние инфраструктуры
4. Автоматизировать рутину, которая не попала в Terraform

> **Лайфхак от практики:** Terraform создаёт ресурс, Ansible его конфигурирует. Они не конкуренты — они партнёры. В зрелых командах пайплайн выглядит так: `Terraform apply` → `Ansible playbook`. Не пытайтесь делать всё одним инструментом.

---

## Установка Ansible в 2026 году: как делать правильно

### Что изменилось по сравнению с "просто apt install"

В 2026 году экосистема Ansible разделена на два пакета:
- `ansible-core` — минимальное ядро без лишних коллекций (рекомендуется для продакшена)
- `ansible` — "батарейки включены", тянет за собой огромное количество коллекций

> ⚠️ **Подводный камень:** Установка через `apt-get install ansible` в Debian/Ubuntu даёт вам **устаревшую версию** из репозитория дистрибутива. Пакет в apt почти всегда отстаёт от upstream на несколько минорных версий. В продакшене это критично — баги уже пофикшены в свежей версии, а вы сидите на старой.

### Правильный способ — через pip в виртуальном окружении

```bash
# Обновляем систему
sudo apt update && sudo apt upgrade -y

# ansible-core 2.20 требует Python >= 3.12
# На Debian 12 по умолчанию Python 3.11 — доставляем 3.12 явно
sudo apt install -y python3.12 python3.12-venv python3-pip

# Создаём виртуальное окружение именно на Python 3.12
python3.12 -m venv ~/.ansible-venv

# Активируем
source ~/.ansible-venv/bin/activate

# Устанавливаем актуальный ansible-core (2.20.x на апрель 2026)
pip install ansible-core

# Проверяем версию — должно быть 2.20+
ansible --version
```

> **Почему venv?** Потому что системный Python — священная корова. Засорять его глобальными пакетами — путь к конфликтам зависимостей. Через полгода вы не вспомните, что куда ставили. Виртуальное окружение изолирует Ansible и все его зависимости.

> **Лайфхак:** Добавьте активацию venv в ваш `~/.bashrc` или `~/.zshrc`:
> ```bash
> # Ansible venv
> alias ansible-activate='source ~/.ansible-venv/bin/activate'
> ```

### Если всё же нужен apt (для CI/CD в ephemeral контейнерах)

```bash
# Добавляем официальный PPA Ansible
sudo apt-add-repository ppa:ansible/ansible -y
sudo apt update
sudo apt install ansible -y
```

Для CI это приемлемо — там нам важна скорость сборки, а не долгосрочная поддержка окружения.

---

## Структура проекта: сразу делаем по-человечески

В уроках часто показывают структуру "один файл на всё". В реальности через месяц в таком проекте невозможно ориентироваться. Давайте сразу заложим правильную основу.

### Создаём проект

```bash
mkdir job4j_ansible && cd job4j_ansible
mkdir -p inventory playbooks roles
```

### ansible.cfg — обязательный файл, о котором молчат в туториалах

Создайте `ansible.cfg` в корне проекта:

```ini
[defaults]
# Путь к inventory по умолчанию — не нужно указывать -i каждый раз
inventory = ./inventory/local.yml

# Где хранить временные факты (кэш)
fact_caching = jsonfile
fact_caching_connection = /tmp/ansible_facts
fact_caching_timeout = 86400

# Не проверять host keys (только для dev! в prod — убрать)
host_key_checking = False

# Параллельность — сколько хостов обрабатывать одновременно
forks = 10

# Формат вывода — более читаемый
stdout_callback = yaml

# Отключить сбор cowsay (серьёзно, это реальная опция)
nocows = 1

[privilege_escalation]
# Глобально разрешить sudo
become = True
become_method = sudo
become_user = root
```

> **Подводный камень:** Ansible ищет `ansible.cfg` в нескольких местах в порядке приоритета: текущая директория → `~/.ansible.cfg` → `/etc/ansible/ansible.cfg`. Всегда держите конфиг в корне проекта — так вы точно знаете, какой конфиг применяется. И добавьте его в `.gitignore` **только если** он содержит секреты (обычно не содержит).

---

## Inventory: инвентаризация хостов

Inventory — это карта вашей инфраструктуры. Здесь вы описываете, кем и чем управляете.

### Создайте `inventory/local.yml`

```yaml
---
# Группа для локальной разработки и тестирования
local:
  hosts:
    localhost:
      # Ключевой параметр: говорим Ansible не использовать SSH
      # Всё выполняется напрямую на текущей машине
      ansible_connection: local
      # Явно указываем Python — хорошая практика, избегает угадывания
      ansible_python_interpreter: /usr/bin/python3
```

### Шаблон для `inventory/staging.yml` (для понимания как это выглядит на real-хостах)

```yaml
---
all:
  vars:
    # Глобальные переменные для всех хостов
    ansible_user: deploy
    ansible_ssh_private_key_file: ~/.ssh/id_ed25519
    ansible_python_interpreter: /usr/bin/python3

  children:
    webservers:
      hosts:
        web-01.example.com:
          ansible_host: 10.0.1.10
        web-02.example.com:
          ansible_host: 10.0.1.11
    
    databases:
      hosts:
        db-01.example.com:
          ansible_host: 10.0.2.10
          # Переменная только для этого хоста
          pg_max_connections: 200
```

> **Лайфхак:** В реальных командах inventory генерируется **динамически** — из Terraform state, из AWS/GCP API, из CMDB. Статический YAML-файл — только для разработки и небольших проектов. Как только у вас 20+ серверов, смотрите в сторону `inventory plugins` (aws_ec2, gcp_compute, terraform_state).

> ⚠️ **Подводный камень:** Никогда не храните пароли и SSH-ключи в inventory-файлах в открытом виде. Используйте `ansible-vault` или переменные окружения.

---

## Playbook: описываем желаемое состояние системы

Ключевая концепция Ansible — вы описываете **не команды**, а **желаемое состояние**. Разница принципиальная:

- ❌ "выполни команду `apt install java`"
- ✅ "пакет `default-jdk` должен быть установлен"

Первый подход — скриптинг. Второй — idempotent configuration management.

### Создайте `playbooks/setup.yml`

```yaml
---
# Каждый "play" — это блок задач для группы хостов
- name: "Настройка базового окружения разработки"
  # На каких хостах из inventory запускать
  hosts: local
  # Выполнять задачи от имени root (через sudo)
  become: yes
  become_user: root

  # Переменные плея — лучше хранить здесь или в vars/ файлах
  vars:
    required_packages:
      - default-jdk
      - curl
      - git

  tasks:

    # Хорошая практика: сначала обновляем кеш пакетов
    # update_cache: yes — эквивалент apt update
    # cache_valid_time: 3600 — не обновлять, если обновлялся < часа назад
    - name: "Обновить кеш пакетов APT"
      apt:
        update_cache: yes
        cache_valid_time: 3600

    # Устанавливаем несколько пакетов через loop — DRY принцип
    - name: "Установить базовые пакеты"
      apt:
        name: "{{ item }}"
        state: present   # present = установить, latest = обновить до последней
      loop: "{{ required_packages }}"

    # Валидируем результат — проверяем, что Java действительно работает
    - name: "Проверить версию Java"
      command: java -version
      register: java_version_output  # сохраняем вывод в переменную
      changed_when: false             # эта команда ничего не меняет — помечаем явно

    # Выводим результат в лог — полезно для отладки и аудита
    - name: "Вывести версию Java"
      debug:
        msg: "Установлена Java: {{ java_version_output.stderr }}"
        # java -version пишет в stderr — это не баг, это особенность JVM
```

> ⚠️ **Подводный камень #1: `state: present` vs `state: latest`**
> - `present` — установить, если не установлено. Если уже есть — не трогать. **Идемпотентно и безопасно.**
> - `latest` — всегда обновлять до последней версии. На продакшене это **опасно**: очередной `ansible-playbook` может неожиданно обновить пакет и сломать приложение.
> В продакшене используйте `present` и управляйте версиями явно через CI/CD пайплайны.

> ⚠️ **Подводный камень #2: `changed_when`**
> По умолчанию `command` и `shell` модули всегда помечают задачу как `changed`. Это ломает идемпотентность на уровне отчётности. Если команда ничего не меняет (читает данные, проверяет версию) — добавляйте `changed_when: false`. Ваши коллеги скажут спасибо, когда будут читать отчёты Ansible.

---

## Запускаем playbook

```bash
# Базовый запуск
ansible-playbook -i inventory/local.yml playbooks/setup.yml

# С подробным выводом (уровни: -v, -vv, -vvv, -vvvv)
ansible-playbook -i inventory/local.yml playbooks/setup.yml -v

# Dry run — показать что изменится, ничего не делая
# ВАЖНО: не все модули поддерживают --check корректно
ansible-playbook -i inventory/local.yml playbooks/setup.yml --check

# Запустить только конкретные задачи по тегу (теги нужно добавить в playbook)
ansible-playbook -i inventory/local.yml playbooks/setup.yml --tags java

# Запустить с кастомной переменной
ansible-playbook -i inventory/local.yml playbooks/setup.yml -e "required_packages=['htop']"
```

### Разбираем вывод

```
PLAY [Настройка базового окружения разработки] *****************************

TASK [Gathering Facts] ****************************************************
ok: [localhost]
# ^ Ansible автоматически собирает факты о хосте: ОС, IP, CPU, память и т.д.
# Это данные, которые вы можете использовать в задачах через {{ ansible_facts }}
# Если факты не нужны — отключайте: gather_facts: false (ускоряет запуск)

TASK [Обновить кеш пакетов APT] ******************************************
ok: [localhost]
# ^ "ok" = задача выполнена, изменений нет (idempotent)
# "changed" = задача что-то изменила
# "failed" = ошибка, выполнение остановлено
# "skipped" = задача пропущена (условие when: не выполнено)

TASK [Установить базовые пакеты] *****************************************
ok: [localhost] => (item=default-jdk)
ok: [localhost] => (item=curl)
ok: [localhost] => (item=git)

PLAY RECAP ****************************************************************
localhost : ok=4  changed=0  unreachable=0  failed=0  skipped=0
#                  ^^^^^^^
# changed=0 при повторном запуске — признак правильно написанного playbook
```

---

## Ad hoc команды: быстрая диагностика без playbook

Ad hoc — это как SSH + команда, только сразу на все нужные хосты и с мощью Ansible-модулей.

**Синтаксис:**
```bash
ansible -i <inventory> <паттерн_хостов> -m <модуль> -a "<аргументы>"
```

### Диагностика: проверяем что живёт

```bash
# Пинг всех хостов (проверяет подключение и Python на хосте)
ansible -i inventory/local.yml all -m ping

# Только группа webservers
ansible -i inventory/local.yml webservers -m ping

# Конкретный хост
ansible -i inventory/local.yml localhost -m ping
```

### Сбор информации о системе

```bash
# Посмотреть все факты о хосте — огромный JSON с информацией о системе
ansible -i inventory/local.yml all -m setup

# Только нужные факты (фильтр по паттерну)
ansible -i inventory/local.yml all -m setup -a "filter=ansible_distribution*"

# Сколько памяти на хостах
ansible -i inventory/local.yml all -m setup -a "filter=ansible_memtotal_mb"
```

### Валидация версий (как требует задание)

```bash
# Проверить версию JDK
ansible -i inventory/local.yml all -m command -a "java -version"

# Ожидаемый вывод:
# localhost | CHANGED | rc=0 >>
# openjdk version "21.0.x" 2024-xx-xx   <- в 2026 году уже Java 21 LTS
# OpenJDK Runtime Environment ...

# Проверить версию Docker
ansible -i inventory/local.yml all -m command -a "docker --version"

# Ожидаемый вывод:
# localhost | CHANGED | rc=0 >>
# Docker version 27.x.x, build xxxxxxx
```

> ⚠️ **Подводный камень: `command` vs `shell`**
> - `command` — выполняет команду напрямую, без shell. Безопаснее, но не поддерживает `|`, `>`, `&&`, переменные окружения `$VAR`.
> - `shell` — выполняет через `/bin/sh`. Поддерживает всё выше, но опасен инъекциями если аргументы приходят от пользователя.
> Правило: используйте `command` по умолчанию, `shell` — только когда без него не обойтись. И никогда не используйте `shell` с непроверенными входными данными.

### Управление сервисами

```bash
# Перезапустить nginx на всех webservers (классический use case)
ansible -i inventory/local.yml webservers -m service -a "name=nginx state=restarted" --become

# Проверить статус сервиса
ansible -i inventory/local.yml all -m service -a "name=ssh state=started" --become
```

---

## Безопасность: что нельзя игнорировать в продакшене

### Ansible Vault — шифрование секретов

Никогда не храните пароли, токены, ключи в открытом виде в YAML-файлах.

```bash
# Зашифровать файл с секретами
ansible-vault encrypt vars/secrets.yml

# Просмотреть зашифрованный файл
ansible-vault view vars/secrets.yml

# Запустить playbook с зашифрованными переменными
ansible-playbook playbooks/setup.yml --ask-vault-pass
# или через файл с паролем (для CI/CD)
ansible-playbook playbooks/setup.yml --vault-password-file ~/.vault_pass
```

> **Лайфхак для CI/CD:** Храните vault-пароль в secrets вашего CI (GitHub Actions Secrets, GitLab CI Variables). Передавайте через переменную окружения `ANSIBLE_VAULT_PASSWORD_FILE`. Никогда не коммитьте `.vault_pass` в репозиторий.

---

## Что изучить дальше: карта роста

После освоения основ — следующие шаги, которые реально используются в командах:

1. **Roles** — способ организовать сложные playbooks в переиспользуемые модули. Каждая роль — отдельная папка со своей структурой. Ansible Galaxy — репозиторий готовых ролей.

2. **Handlers** — задачи, которые выполняются только если что-то изменилось. Классический пример: перезапустить nginx только если изменился конфиг.

3. **Templates (Jinja2)** — генерация конфигурационных файлов из шаблонов с переменными. Один шаблон nginx.conf.j2 — конфиги для 50 серверов.

4. **Dynamic Inventory** — получение списка хостов из облачного провайдера, а не из статического файла.

5. **Ansible Tower / AWX** — веб-интерфейс для запуска playbooks, управления доступом, аудита. В enterprise без этого не обойтись.

6. **Molecule** — фреймворк для тестирования Ansible-ролей. Да, конфигурации тоже нужно тестировать.

---

## Задание

1. Создайте репозиторий `job4j_ansible` на GitHub со структурой из этого урока.
2. Создайте `ansible.cfg`, `inventory/local.yml`, `playbooks/setup.yml`.
3. Загрузите изменения в репозиторий.
4. Выполните ad hoc команды для валидации:
   ```bash
   ansible -i inventory/local.yml all -m command -a "java -version"
   ansible -i inventory/local.yml all -m command -a "docker --version"
   ```
5. В ответ пришлите **текстом** вывод этих команд.
6. ⭐ **Дополнительно:** Добавьте в playbook задачу установки Docker через официальный репозиторий (не из apt по умолчанию), используя модуль `apt_key` и `apt_repository`.

> **Почему не из apt?** Docker в стандартных репозиториториях Debian/Ubuntu — устаревшая версия. Официальный способ — добавить репозиторий docker.com. В продакшене всегда используйте официальные источники для критичных пакетов.
