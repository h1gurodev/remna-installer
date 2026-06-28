# Remnawave All-in-One Installer

Интерактивный «комбайн» для **[Remnawave](https://remna.st)** — ставит и обслуживает все
компоненты из одного меню, в одну команду. Никаких аргументов: запускаешь — и выбираешь
пункты в меню.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/h1gurodev/remna-installer/refs/heads/main/install.sh)
```

## Возможности

```
  Установка:
    1) Панель Remnawave            — backend + PostgreSQL + Valkey + Caddy (авто Let's Encrypt)
    2) Страница подписок           — @remnawave/subscription-page рядом с панелью
    3) Нода (remnanode)            — по compose-конфигу из панели

  Управление:
    4) Статус компонентов
    5) Логи (любого компонента)
    6) Обновить (pull + up -d)
    7) Перезапустить
    8) Бэкап базы данных (pg_dump → .sql.gz)
    9) Удалить компонент
```

Меню запоминает домен/почту между запусками, само ставит Docker, на слабых VPS добавляет
swap, проверяет DNS и дожидается выпуска сертификата — по завершении установки панель
сразу открывается по домену.

## Что и как ставится

### 1. Панель
- Качает официальные `docker-compose-prod.yml` и `.env.sample` Remnawave.
- Генерирует все секреты (JWT ×2, пароль PostgreSQL, metrics, webhook).
- Прописывает домены (`PANEL_DOMAIN`, `FRONT_END_DOMAIN`, `SUB_PUBLIC_DOMAIN`).
- Поднимает **Caddy** как reverse-proxy с автоматическим **Let's Encrypt**.
- Каталог: `/opt/remnawave`. При переустановке существующий пароль БД сохраняется
  (БД не ломается), старый `.env` уходит в бэкап.

После установки откройте `https://<домен>` и создайте первого администратора.

### 2. Страница подписок (Subscription Page)
- Ставится рядом с панелью в `/opt/remnawave/subscription-page`, в общей docker-сети.
- Спрашивает домен подписок и **API-токен** панели.
- Автоматически добавляет домен подписок в Caddy и обновляет `SUB_PUBLIC_DOMAIN`.

> Где взять токен: панель → **Settings → API Tokens** → создать токен → вставить в установщик.
> Для доступа к HTML-странице подписки в браузере включите в панели соответствующую
> настройку выдачи веб-страницы (SRR). Сами подписки (Clash/v2ray/…) отдаются сразу.

### 3. Нода (remnanode)
- В панели: **Nodes → Add node**, скопируйте сгенерированный `docker-compose`.
- Установщик попросит вставить его (в нём — ключ именно этой ноды), сохранит в
  `/opt/remnanode` и запустит.
- Не забудьте открыть порт ноды в фаерволе **только для IP панели**.

## Требования

- **ОС:** Debian / Ubuntu (проверено на Ubuntu 24.04).
- **Права:** root (`sudo -i`).
- **Домен:** валидная A-запись на IP сервера (для панели и для страницы подписок — каждому свой).
- **Порты:** 80 и 443 открыты и свободны (нужны Caddy для выпуска сертификата).
- **Ресурсы:** работает даже на 1 vCPU / 1 GB RAM — скрипт сам добавит swap.

## Управление вручную

```bash
cd /opt/remnawave              # или /opt/remnawave/subscription-page, /opt/remnanode
docker compose ps              # статус
docker compose logs -f         # логи
docker compose restart         # перезапуск
docker compose down            # остановить
```

- Конфиг панели с секретами: `/opt/remnawave/.env` — храните в секрете, не коммитьте.
- Бэкапы БД (пункт 8): `/opt/remnawave/backups/`.

## Обновление

Через меню — пункт **6) Обновить**, либо вручную:

```bash
cd /opt/remnawave && docker compose pull && docker compose up -d
```

## Удаление

Через меню — пункт **9) Удалить компонент** (спросит, удалять ли тома и каталог),
либо вручную:

```bash
cd /opt/remnawave && docker compose down -v   # -v удалит и БД!
rm -rf /opt/remnawave
```

## Лицензия

MIT
