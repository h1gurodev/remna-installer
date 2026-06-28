#!/usr/bin/env bash
#
# ██████╗ ███████╗███╗   ███╗███╗   ██╗ █████╗ ██╗    ██╗ █████╗ ██╗   ██╗███████╗
# ██╔══██╗██╔════╝████╗ ████║████╗  ██║██╔══██╗██║    ██║██╔══██╗██║   ██║██╔════╝
# ██████╔╝█████╗  ██╔████╔██║██╔██╗ ██║███████║██║ █╗ ██║███████║██║   ██║█████╗
# ██╔══██╗██╔══╝  ██║╚██╔╝██║██║╚██╗██║██╔══██║██║███╗██║██╔══██║╚██╗ ██╔╝██╔══╝
# ██║  ██║███████╗██║ ╚═╝ ██║██║ ╚████║██║  ██║╚███╔███╔╝██║  ██║ ╚████╔╝ ███████╗
# ╚═╝  ╚═╝╚══════╝╚═╝     ╚═╝╚═╝  ╚═══╝╚═╝  ╚═╝ ╚══╝╚══╝ ╚═╝  ╚═╝  ╚═══╝  ╚══════╝
#
#   Remnawave All-in-One Installer  —  панель, страница подписок, ноды и не только
#
#   Запуск одной командой:
#     bash <(curl -fsSL https://raw.githubusercontent.com/USER/REPO/main/install.sh)
#
#   Полностью интерактивный: ничего не передаётся в аргументах, всё через меню.
# ----------------------------------------------------------------------------

set -uo pipefail

# ============================== оформление =================================
RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
BLUE=$'\033[0;36m'; MAGENTA=$'\033[0;35m'; BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'

info()  { echo "${BLUE}[*]${NC} $*"; }
ok()    { echo "${GREEN}[✓]${NC} $*"; }
warn()  { echo "${YELLOW}[!]${NC} $*"; }
err()   { echo "${RED}[✗]${NC} $*" >&2; }
die()   { err "$*"; exit 1; }

# Всегда читаем ввод с терминала — работает и через "curl | bash"
TTY=/dev/tty
ask() {
    local prompt="$1" def="${2:-}" ans=""
    if [ -n "$def" ]; then printf "%s ${DIM}[%s]${NC}: " "$prompt" "$def" > "$TTY"
    else printf "%s: " "$prompt" > "$TTY"; fi
    read -r ans < "$TTY" || true
    echo "${ans:-$def}"
}
ask_secret() {
    local prompt="$1" ans=""
    printf "%s: " "$prompt" > "$TTY"
    read -rs ans < "$TTY" || true
    echo > "$TTY"
    echo "$ans"
}
confirm() {
    local c; c="$(ask "$1" "${2:-y}")"
    case "$c" in y|Y|yes|Yes|да|Да|д) return 0 ;; *) return 1 ;; esac
}
pause() { printf "\n${DIM}Нажми Enter, чтобы вернуться в меню...${NC}" > "$TTY"; read -r _ < "$TTY" || true; }

# ============================== константы ==================================
PANEL_DIR="/opt/remnawave"
SUB_DIR="/opt/remnawave/subscription-page"
NODE_DIR="/opt/remnanode"
STATE_FILE="/opt/remnawave/.installer.conf"

COMPOSE_PROD_URL="https://raw.githubusercontent.com/remnawave/backend/refs/heads/main/docker-compose-prod.yml"
ENV_SAMPLE_URL="https://raw.githubusercontent.com/remnawave/backend/refs/heads/main/.env.sample"

# состояние
PANEL_DOMAIN=""; ACME_EMAIL=""; SUB_DOMAIN=""

# ============================== общие проверки =============================
require_root() { [ "$(id -u)" -eq 0 ] || die "Запусти от root: sudo -i, затем повтори."; }

check_os() {
    [ -f /etc/os-release ] || die "Не Linux или нет /etc/os-release."
    . /etc/os-release
    case "${ID:-}${ID_LIKE:-}" in
        *debian*|*ubuntu*) ;;
        *) warn "Скрипт рассчитан на Debian/Ubuntu (текущая: ${PRETTY_NAME:-?}). Продолжаю на свой риск." ;;
    esac
}

valid_domain() { [[ "$1" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]]; }

ask_domain() { # ask_domain "подсказка" -> echo домен (с валидацией)
    local prompt="$1" d=""
    while :; do
        d="$(ask "$prompt")"; d="${d// /}"
        [ -z "$d" ] && { warn "Домен обязателен."; continue; }
        valid_domain "$d" && { echo "$d"; return; }
        warn "«$d» не похоже на домен, попробуй ещё раз."
    done
}

load_state() { [ -f "$STATE_FILE" ] && . "$STATE_FILE" || true; }
save_state() {
    mkdir -p "$(dirname "$STATE_FILE")"
    cat > "$STATE_FILE" <<EOF
PANEL_DOMAIN="${PANEL_DOMAIN}"
ACME_EMAIL="${ACME_EMAIL}"
SUB_DOMAIN="${SUB_DOMAIN}"
EOF
}

getenv() { # getenv файл КЛЮЧ -> значение (без кавычек)
    [ -f "$1" ] || { echo ""; return; }
    sed -n "s/^$2=//p" "$1" | head -1 | sed 's/^"//; s/"$//'
}
valid_secret() { # валидно, если непусто и не плейсхолдер
    case "${1:-}" in ""|change_me|admin|postgres|change_me_*) return 1 ;; *) [ ${#1} -ge 8 ] ;; esac
}

has_docker() { command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }
panel_installed() { [ -f "$PANEL_DIR/.env" ] && [ -f "$PANEL_DIR/docker-compose.yml" ]; }
subpage_installed() { [ -f "$SUB_DIR/docker-compose.yml" ]; }
node_installed() { [ -f "$NODE_DIR/docker-compose.yml" ]; }

# ============================== подготовка системы =========================
ensure_swap() {
    local swapfile="/remnawave.swap" mem_kb swap_kb
    mem_kb="$(awk '/MemTotal/{print $2}' /proc/meminfo)"
    swap_kb="$(awk '/SwapTotal/{print $2}' /proc/meminfo)"
    [ "${mem_kb:-0}" -ge 1572864 ] || [ "${swap_kb:-0}" -ge 1048576 ] && return 0
    swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$swapfile" && return 0
    info "Мало RAM ($((mem_kb/1024)) MB) — создаю swap-файл 2G."
    rm -f "$swapfile" 2>/dev/null || true
    if fallocate -l 2G "$swapfile" 2>/dev/null || dd if=/dev/zero of="$swapfile" bs=1M count=2048 status=none 2>/dev/null; then
        chmod 600 "$swapfile"; mkswap "$swapfile" >/dev/null 2>&1
        if swapon "$swapfile" 2>/dev/null; then
            grep -q "$swapfile" /etc/fstab 2>/dev/null || echo "$swapfile none swap sw 0 0" >> /etc/fstab
            ok "Swap 2G подключён."
        else warn "Не удалось включить swap, продолжаю."; fi
    else warn "Не удалось создать swap, продолжаю."; fi
}

install_deps() {
    info "Ставлю зависимости..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y -qq >/dev/null 2>&1
    apt-get install -y -qq curl ca-certificates openssl jq >/dev/null 2>&1
    ok "Зависимости готовы."
}

install_docker() {
    if has_docker; then ok "Docker уже установлен ($(docker --version | awk '{print $3}' | tr -d ','))."; return; fi
    info "Ставлю Docker (get.docker.com)..."
    curl -fsSL https://get.docker.com | sh >/dev/null 2>&1
    systemctl enable --now docker >/dev/null 2>&1 || true
    has_docker || die "Docker не установился."
    ok "Docker установлен ($(docker --version | awk '{print $3}' | tr -d ','))."
}

ensure_network() {
    docker network inspect remnawave-network >/dev/null 2>&1 || \
        docker network create remnawave-network >/dev/null 2>&1 || true
}

prepare_system() { ensure_swap; install_deps; install_docker; }

check_dns() { # check_dns домен
    local d="$1" sip dip
    sip="$(curl -fsS --max-time 10 https://api.ipify.org 2>/dev/null || true)"
    dip="$(getent ahostsv4 "$d" 2>/dev/null | awk '{print $1; exit}')"
    if [ -z "$dip" ]; then warn "Домен $d пока не резолвится — Let's Encrypt не выдаст сертификат, пока нет A-записи."
    elif [ -n "$sip" ] && [ "$sip" != "$dip" ]; then warn "$d → $dip, а IP сервера $sip. Если это не CDN — поправь A-запись."
    else ok "DNS для $d в порядке ($dip)."; fi
}

# ============================== Caddy ======================================
render_caddyfile() {
    load_state
    {
        echo "{"
        echo "    email ${ACME_EMAIL}"
        echo "}"
        echo
        echo "https://${PANEL_DOMAIN} {"
        echo "    reverse_proxy * http://remnawave:3000"
        echo "}"
        if [ -n "${SUB_DOMAIN:-}" ]; then
            echo
            echo "https://${SUB_DOMAIN} {"
            echo "    reverse_proxy * http://remnawave-subscription-page:3010"
            echo "}"
        fi
        echo
        echo ":443 {"
        echo "    tls internal"
        echo "    respond 204"
        echo "}"
    } > "$PANEL_DIR/Caddyfile"
}

write_caddy_override() {
    cat > "$PANEL_DIR/docker-compose.override.yml" <<'EOF'
services:
  caddy:
    image: caddy:2.9
    container_name: caddy
    hostname: caddy
    restart: always
    ports:
      - '0.0.0.0:80:80'
      - '0.0.0.0:443:443'
    networks:
      - remnawave-network
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile
      - caddy-ssl-data:/data
      - caddy-config:/config
    logging:
      driver: json-file
      options:
        max-size: 50m
        max-file: 3

volumes:
  caddy-ssl-data:
    name: caddy-ssl-data
    driver: local
  caddy-config:
    name: caddy-config
    driver: local
EOF
}

reload_caddy() {
    ( cd "$PANEL_DIR" && \
      docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1 \
      || docker compose restart caddy >/dev/null 2>&1 ) && ok "Caddy перезагружен." \
      || warn "Не удалось перезагрузить Caddy."
}

wait_https() { # wait_https домен
    local d="$1" i code=000
    info "Жду сертификат Let's Encrypt и ответ по https://$d (до ~2 мин)..."
    for i in $(seq 1 24); do
        code="$(curl -k -s -o /dev/null -w '%{http_code}' --max-time 10 "https://$d/" 2>/dev/null || echo 000)"
        if [ "$code" != "000" ] && curl -s -o /dev/null --max-time 10 "https://$d/" 2>/dev/null; then
            ok "https://$d отвечает (HTTP $code), сертификат валиден."; return 0
        fi
        sleep 5
    done
    warn "Пока не подтвердил валидный сертификат для $d (код: $code). Если A-запись свежая — подожди пару минут."
}

# ============================== УСТАНОВКА ПАНЕЛИ ===========================
install_panel() {
    echo
    info "${BOLD}Установка панели Remnawave${NC}"
    if panel_installed && ! confirm "Панель уже установлена в $PANEL_DIR. Переустановить (БД сохранится)?" "n"; then
        return
    fi
    load_state
    PANEL_DOMAIN="$(ask_domain "Домен панели (A-запись на этот сервер)")"
    ACME_EMAIL="$(ask "E-mail для Let's Encrypt" "${ACME_EMAIL:-admin@${PANEL_DOMAIN#*.}}")"
    echo; info "Домен: ${BOLD}$PANEL_DOMAIN${NC} | E-mail: ${BOLD}$ACME_EMAIL${NC}"
    confirm "Начинаем?" "y" || return

    check_dns "$PANEL_DOMAIN"
    prepare_system

    info "Готовлю $PANEL_DIR..."
    mkdir -p "$PANEL_DIR"; cd "$PANEL_DIR" || die "нет доступа к $PANEL_DIR"

    # Сохраняем прежние секреты, чтобы переустановка не сломала существующую БД
    local old_jwt_auth="" old_jwt_api="" old_metrics="" old_webhook="" old_pg=""
    if [ -f .env ]; then
        cp .env ".env.bak.$(date +%s 2>/dev/null || echo old)"; warn "Старый .env сохранён в бэкап."
        old_jwt_auth="$(getenv .env JWT_AUTH_SECRET)";        old_jwt_api="$(getenv .env JWT_API_TOKENS_SECRET)"
        old_metrics="$(getenv .env METRICS_PASS)";            old_webhook="$(getenv .env WEBHOOK_SECRET_HEADER)"
        old_pg="$(getenv .env POSTGRES_PASSWORD)"
    fi

    curl -fsSL -o docker-compose.yml "$COMPOSE_PROD_URL" || die "не скачался docker-compose"
    curl -fsSL -o .env "$ENV_SAMPLE_URL" || die "не скачался .env"

    info "Генерирую секреты..."
    local jwt_auth jwt_api metrics_pass webhook_secret pg_pass
    # переиспользуем прежние значения, если они валидны, иначе генерируем новые
    valid_secret "$old_jwt_auth" && jwt_auth="$old_jwt_auth"       || jwt_auth="$(openssl rand -hex 64)"
    valid_secret "$old_jwt_api"  && jwt_api="$old_jwt_api"         || jwt_api="$(openssl rand -hex 64)"
    valid_secret "$old_metrics"  && metrics_pass="$old_metrics"   || metrics_pass="$(openssl rand -hex 32)"
    valid_secret "$old_webhook"  && webhook_secret="$old_webhook" || webhook_secret="$(openssl rand -hex 32)"
    valid_secret "$old_pg"       && pg_pass="$old_pg"             || pg_pass="$(openssl rand -hex 24)"
    [ -n "$old_pg" ] && valid_secret "$old_pg" && info "Использую существующий пароль БД (переустановка)."
    sed -i "s|^JWT_AUTH_SECRET=.*|JWT_AUTH_SECRET=${jwt_auth}|" .env
    sed -i "s|^JWT_API_TOKENS_SECRET=.*|JWT_API_TOKENS_SECRET=${jwt_api}|" .env
    sed -i "s|^METRICS_PASS=.*|METRICS_PASS=${metrics_pass}|" .env
    sed -i "s|^WEBHOOK_SECRET_HEADER=.*|WEBHOOK_SECRET_HEADER=${webhook_secret}|" .env
    sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${pg_pass}|" .env
    sed -i "s|^\(DATABASE_URL=\"postgresql://postgres:\)[^@]*\(@.*\)|\1${pg_pass}\2|" .env
    sed -i "s|^PANEL_DOMAIN=.*|PANEL_DOMAIN=${PANEL_DOMAIN}|" .env
    sed -i "s|^FRONT_END_DOMAIN=.*|FRONT_END_DOMAIN=${PANEL_DOMAIN}|" .env
    if [ -n "${SUB_DOMAIN:-}" ]; then
        sed -i "s|^SUB_PUBLIC_DOMAIN=.*|SUB_PUBLIC_DOMAIN=${SUB_DOMAIN}|" .env
    else
        sed -i "s|^SUB_PUBLIC_DOMAIN=.*|SUB_PUBLIC_DOMAIN=${PANEL_DOMAIN}/api/sub|" .env
    fi
    save_state
    ok "Секреты и домены записаны."

    info "Настраиваю Caddy..."
    write_caddy_override; render_caddyfile
    ok "Caddy готов."

    info "Запускаю контейнеры (первый старт качает образы)..."
    docker compose pull -q 2>/dev/null || true
    docker compose up -d || die "не удалось запустить стек"

    info "Жду готовности backend..."
    local i ok_flag=0
    for i in $(seq 1 60); do
        if docker compose exec -T remnawave curl -fsS "http://localhost:3001/health" >/dev/null 2>&1 \
           || curl -fsS "http://127.0.0.1:3001/health" >/dev/null 2>&1; then ok_flag=1; break; fi
        sleep 5
    done
    [ "$ok_flag" = 1 ] && ok "Backend здоров." || warn "Backend не ответил health-check — смотри: docker compose logs remnawave"

    wait_https "$PANEL_DOMAIN"

    cat > "$TTY" <<EOF

${GREEN}${BOLD}── Панель установлена ──${NC}
  URL:       ${BOLD}https://${PANEL_DOMAIN}${NC}
  Действие:  открой ссылку и создай первого администратора
  Каталог:   ${PANEL_DIR}   (секреты в .env)
  Postgres:  ${pg_pass}
  Metrics:   admin / ${metrics_pass}
EOF
    pause
}

# ============================== СТРАНИЦА ПОДПИСОК ==========================
install_subpage() {
    echo
    info "${BOLD}Установка страницы подписок (Subscription Page)${NC}"
    if ! panel_installed; then
        warn "На этом сервере не найдена панель ($PANEL_DIR)."
        warn "Этот пункт ставит страницу подписок рядом с панелью (bundled). Для отдельного сервера ставь вручную."
        pause; return
    fi
    if subpage_installed && ! confirm "Страница подписок уже стоит. Переустановить?" "n"; then return; fi
    load_state

    local sub_domain api_token
    sub_domain="$(ask_domain "Домен страницы подписок (например sub.${PANEL_DOMAIN#*.})")"
    echo
    info "Нужен API-токен панели: зайди в панель → ${BOLD}Settings → API Tokens${NC} → создай токен и вставь сюда."
    while :; do
        api_token="$(ask_secret "Вставь REMNAWAVE_API_TOKEN")"
        [ -n "$api_token" ] && break
        warn "Токен обязателен."
    done

    check_dns "$sub_domain"
    ensure_network

    info "Создаю $SUB_DIR..."
    mkdir -p "$SUB_DIR"; cd "$SUB_DIR" || die "нет доступа к $SUB_DIR"
    cat > docker-compose.yml <<'EOF'
services:
  remnawave-subscription-page:
    image: remnawave/subscription-page:latest
    container_name: remnawave-subscription-page
    hostname: remnawave-subscription-page
    restart: always
    env_file:
      - .env
    ports:
      - '127.0.0.1:3010:3010'
    networks:
      - remnawave-network
    logging:
      driver: json-file
      options:
        max-size: 50m
        max-file: 3

networks:
  remnawave-network:
    name: remnawave-network
    external: true
EOF
    cat > .env <<EOF
APP_PORT=3010
REMNAWAVE_PANEL_URL=http://remnawave:3000
REMNAWAVE_API_TOKEN=${api_token}
CUSTOM_SUB_PREFIX=
TRUST_PROXY=1
MARZBAN_LEGACY_LINK_ENABLED=false
EOF
    ok "Конфиг страницы подписок создан."

    # обновляем домен подписок в панели
    SUB_DOMAIN="$sub_domain"; save_state
    sed -i "s|^SUB_PUBLIC_DOMAIN=.*|SUB_PUBLIC_DOMAIN=${SUB_DOMAIN}|" "$PANEL_DIR/.env"
    info "Обновляю SUB_PUBLIC_DOMAIN в панели и перезапускаю backend..."
    ( cd "$PANEL_DIR" && docker compose up -d remnawave >/dev/null 2>&1 ) || true

    info "Запускаю страницу подписок..."
    docker compose pull -q 2>/dev/null || true
    docker compose up -d || die "не удалось запустить страницу подписок"

    info "Добавляю маршрут в Caddy..."
    render_caddyfile; reload_caddy

    wait_https "$SUB_DOMAIN"
    cat > "$TTY" <<EOF

${GREEN}${BOLD}── Страница подписок установлена ──${NC}
  URL:      ${BOLD}https://${SUB_DOMAIN}${NC}
  Каталог:  ${SUB_DIR}
  Ссылки подписок теперь отдаются с этого домена.
EOF
    pause
}

# ============================== НОДА =======================================
install_node() {
    echo
    info "${BOLD}Установка ноды Remnawave (remnanode)${NC}"
    echo  "В панели: ${BOLD}Nodes → Add node${NC} — заполни и скопируй сгенерированный docker-compose." > "$TTY"
    echo  "Здесь его нужно вставить целиком (он содержит ключ/сертификат именно этой ноды)." > "$TTY"
    if node_installed && ! confirm "Нода уже настроена в $NODE_DIR. Перезаписать?" "n"; then return; fi

    prepare_system
    mkdir -p "$NODE_DIR"; cd "$NODE_DIR" || die "нет доступа к $NODE_DIR"

    echo > "$TTY"
    info "Вставь docker-compose из панели. Закончи ввод строкой ${BOLD}EOF${NC} на отдельной строке:"
    local line content=""
    while IFS= read -r line < "$TTY"; do
        [ "$line" = "EOF" ] && break
        content+="$line"$'\n'
    done
    if ! echo "$content" | grep -q "remnanode\|remnawave/node"; then
        warn "В тексте нет сервиса ноды (remnanode / remnawave/node). Отмена."
        pause; return
    fi
    printf '%s' "$content" > docker-compose.yml
    ok "docker-compose.yml сохранён."

    info "Запускаю ноду..."
    docker compose pull -q 2>/dev/null || true
    docker compose up -d || die "не удалось запустить ноду"
    ok "Нода запущена. Проверь статус в панели (должна стать online)."
    echo  "${DIM}Логи: cd $NODE_DIR && docker compose logs -f${NC}" > "$TTY"
    warn "Не забудь открыть порт ноды в фаерволе ТОЛЬКО для IP панели."
    pause
}

# ============================== СЕРВИС =====================================
pick_component() { # echo выбранный каталог (или пусто)
    local opts=() dirs=()
    panel_installed   && { opts+=("Панель Remnawave"); dirs+=("$PANEL_DIR"); }
    subpage_installed && { opts+=("Страница подписок"); dirs+=("$SUB_DIR"); }
    node_installed    && { opts+=("Нода"); dirs+=("$NODE_DIR"); }
    if [ ${#opts[@]} -eq 0 ]; then warn "Нет установленных компонентов." >&2; echo ""; return; fi
    local i; for i in "${!opts[@]}"; do echo "  $((i+1))) ${opts[$i]}" > "$TTY"; done
    local n; n="$(ask "Выбери компонент")"
    [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le ${#dirs[@]} ] && echo "${dirs[$((n-1))]}" || echo ""
}

show_status() {
    echo
    for d in "$PANEL_DIR" "$SUB_DIR" "$NODE_DIR"; do
        if [ -f "$d/docker-compose.yml" ]; then
            echo "${BOLD}${MAGENTA}$d${NC}" > "$TTY"
            ( cd "$d" && docker compose ps --format 'table {{.Name}}\t{{.Status}}' 2>/dev/null ) > "$TTY"
            echo > "$TTY"
        fi
    done
    panel_installed || subpage_installed || node_installed || warn "Ничего не установлено."
    load_state
    [ -n "${PANEL_DOMAIN:-}" ] && echo "Панель:  https://${PANEL_DOMAIN}" > "$TTY"
    [ -n "${SUB_DOMAIN:-}" ]   && echo "Подписки: https://${SUB_DOMAIN}" > "$TTY"
    pause
}

show_logs() {
    echo; local d; d="$(pick_component)"; [ -z "$d" ] && { pause; return; }
    info "Логи ($d). Выход — Ctrl+C."
    ( cd "$d" && docker compose logs -f --tail=100 ) < "$TTY" || true
    pause
}

do_update() {
    echo; local d; d="$(pick_component)"; [ -z "$d" ] && { pause; return; }
    info "Обновляю $d..."
    ( cd "$d" && docker compose pull && docker compose up -d ) && ok "Обновлено." || warn "Ошибка обновления."
    pause
}

do_restart() {
    echo; local d; d="$(pick_component)"; [ -z "$d" ] && { pause; return; }
    ( cd "$d" && docker compose restart ) && ok "Перезапущено." || warn "Ошибка."
    pause
}

do_backup() {
    echo
    panel_installed || { warn "Панель не установлена — нечего бэкапить."; pause; return; }
    local dir="$PANEL_DIR/backups" ts file
    ts="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)"
    mkdir -p "$dir"; file="$dir/remnawave-db-${ts}.sql.gz"
    info "Делаю дамп базы данных..."
    if ( cd "$PANEL_DIR" && docker compose exec -T remnawave-db sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' ) | gzip > "$file" 2>/dev/null; then
        ok "Бэкап: $file ($(du -h "$file" | cut -f1))"
    else
        warn "Не удалось снять бэкап."; rm -f "$file"
    fi
    pause
}

do_remove() {
    echo; local d; d="$(pick_component)"; [ -z "$d" ] && { pause; return; }
    local wipe=""
    warn "Удаление компонента: $d"
    if confirm "Удалить вместе с данными/томами (для панели — это сотрёт БД!)?" "n"; then wipe="-v"; fi
    confirm "Точно остановить и удалить $d?" "n" || { info "Отменено."; pause; return; }
    ( cd "$d" && docker compose down $wipe ) && ok "Контейнеры остановлены."
    if confirm "Удалить и каталог $d с файлами конфигурации?" "n"; then
        rm -rf "$d"; ok "Каталог удалён."
        [ "$d" = "$SUB_DIR" ] && { load_state; SUB_DOMAIN=""; save_state; render_caddyfile 2>/dev/null; reload_caddy 2>/dev/null; }
    fi
    pause
}

# ============================== МЕНЮ =======================================
banner() {
cat > "$TTY" <<EOF

${MAGENTA}${BOLD}╔══════════════════════════════════════════════════════════╗
║            REMNAWAVE  ALL-IN-ONE  INSTALLER              ║
╚══════════════════════════════════════════════════════════╝${NC}
EOF
}

status_line() {
    load_state
    local p s n
    p="$(panel_installed   && echo "${GREEN}✓${NC}" || echo "${DIM}—${NC}")"
    s="$(subpage_installed && echo "${GREEN}✓${NC}" || echo "${DIM}—${NC}")"
    n="$(node_installed    && echo "${GREEN}✓${NC}" || echo "${DIM}—${NC}")"
    echo "  Установлено:  Панель $p   Подписки $s   Нода $n" > "$TTY"
    [ -n "${PANEL_DOMAIN:-}" ] && echo "  ${DIM}$PANEL_DOMAIN${NC}" > "$TTY"
}

menu() {
    while :; do
        banner
        status_line
        cat > "$TTY" <<EOF

  ${BOLD}Установка:${NC}
    1) Панель Remnawave
    2) Страница подписок (Subscription Page)
    3) Нода (remnanode)

  ${BOLD}Управление:${NC}
    4) Статус компонентов
    5) Логи
    6) Обновить
    7) Перезапустить
    8) Бэкап базы данных
    9) Удалить компонент

    0) Выход
EOF
        local c; c="$(ask "Выбор")"
        case "$c" in
            1) install_panel ;;
            2) install_subpage ;;
            3) install_node ;;
            4) show_status ;;
            5) show_logs ;;
            6) do_update ;;
            7) do_restart ;;
            8) do_backup ;;
            9) do_remove ;;
            0|q|Q) echo; ok "Пока!"; exit 0 ;;
            *) warn "Нет такого пункта." ; sleep 1 ;;
        esac
    done
}

main() {
    require_root
    check_os
    [ -e "$TTY" ] || die "Нет доступа к терминалу (/dev/tty). Запусти: bash <(curl -fsSL <url>)"
    menu
}

main "$@"
